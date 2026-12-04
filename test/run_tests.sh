#!/usr/bin/env bash
# aicommit Test Runner
# Executes all test suites and generates comprehensive reports

set -euo pipefail

case ":$PATH:" in
    *:/opt/homebrew/bin:*) ;;
    *)
        if [ -d /opt/homebrew/bin ]; then
            PATH="$PATH:/opt/homebrew/bin"
        fi
        ;;
esac
case ":$PATH:" in
    *:/usr/local/bin:*) ;;
    *)
        if [ -d /usr/local/bin ]; then
            PATH="$PATH:/usr/local/bin"
        fi
        ;;
esac
export PATH

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Test categories
TEST_CATEGORIES=(
    "smoke"
    "unit"
    "negative"
    "edge"
    "security"
    "exception"
    "regression"
    "compliance"
    "integration"
)

# Results tracking
declare -A TEST_RESULTS
TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

BATS_JOBS="1"
BATS_FILTER=""
BATS_TAGS=()
JOBS_SPECIFIED=false
JUNIT_ENABLED=false
OUTPUT_DIR="tmp/test-results"
OUTPUT_DIR_SET=false
PRINT_OUTPUT_ON_FAILURE=false
CLEAN_ONLY=false
SECURITY_ONLY=false
CATEGORY=""

print_header() {
    echo -e "${BLUE}========================================${NC}"
    echo -e "${BLUE}$1${NC}"
    echo -e "${BLUE}========================================${NC}"
}

print_success() {
    echo -e "${GREEN}✅ $1${NC}"
}

print_error() {
    echo -e "${RED}❌ $1${NC}"
}

print_warning() {
    echo -e "${YELLOW}⚠️ $1${NC}"
}

usage_error() {
    print_error "$1" >&2
    echo "Run '$0 --help' for usage." >&2
    exit 2
}

check_dependencies() {
    print_header "Checking Dependencies"

    local missing=false

    # Check for BATS without installing or mutating the user environment
    if command -v bats &> /dev/null; then
        local bats_version
        bats_version=$(bats --version 2>/dev/null || true)
        [ -n "$bats_version" ] || bats_version="unknown version"
        print_success "BATS is available ($bats_version)"
    else
        print_error "BATS not installed"
        echo "Install pinned BATS with: ./scripts/install-bats.sh"
        echo "Then add its bin directory to PATH, or run: mise install"
        missing=true
    fi

    # Check for git and jq, both required by the test fixtures
    local dependency
    for dependency in git jq; do
        if ! command -v "$dependency" &> /dev/null; then
            print_error "$dependency not installed"
            missing=true
        else
            print_success "$dependency is available"
        fi
    done

    if [ "$missing" = true ]; then
        exit 1
    fi

    echo
}

is_valid_category() {
    local candidate="$1"
    local category
    for category in "${TEST_CATEGORIES[@]}"; do
        [ "$candidate" = "$category" ] && return 0
    done
    return 1
}

test_options_requested() {
    [ "$JOBS_SPECIFIED" = true ] || \
        [ -n "$BATS_FILTER" ] || \
        [ "${#BATS_TAGS[@]}" -gt 0 ] || \
        [ "$JUNIT_ENABLED" = true ] || \
        [ "$OUTPUT_DIR_SET" = true ] || \
        [ "$PRINT_OUTPUT_ON_FAILURE" = true ]
}

parse_arguments() {
    local positional=()

    while [ "$#" -gt 0 ]; do
        case "$1" in
            -h|--help)
                show_usage
                exit 0
                ;;
            -c|--clean)
                CLEAN_ONLY=true
                ;;
            -s|--security)
                SECURITY_ONLY=true
                ;;
            --jobs)
                [ "$#" -ge 2 ] || usage_error "--jobs requires a positive integer"
                BATS_JOBS="$2"
                JOBS_SPECIFIED=true
                shift
                ;;
            --jobs=*)
                BATS_JOBS="${1#*=}"
                JOBS_SPECIFIED=true
                ;;
            --filter)
                [ "$#" -ge 2 ] || usage_error "--filter requires a regular expression"
                [ -n "$2" ] || usage_error "--filter requires a non-empty regular expression"
                BATS_FILTER="$2"
                shift
                ;;
            --filter=*)
                BATS_FILTER="${1#*=}"
                [ -n "$BATS_FILTER" ] || usage_error "--filter requires a non-empty regular expression"
                ;;
            --tags|--filter-tags)
                [ "$#" -ge 2 ] || usage_error "$1 requires a tag list"
                BATS_TAGS+=("$2")
                shift
                ;;
            --tags=*|--filter-tags=*)
                BATS_TAGS+=("${1#*=}")
                ;;
            --junit)
                JUNIT_ENABLED=true
                ;;
            --output-dir)
                [ "$#" -ge 2 ] || usage_error "--output-dir requires a directory"
                OUTPUT_DIR="$2"
                OUTPUT_DIR_SET=true
                shift
                ;;
            --output-dir=*)
                OUTPUT_DIR="${1#*=}"
                OUTPUT_DIR_SET=true
                ;;
            --print-output-on-failure)
                PRINT_OUTPUT_ON_FAILURE=true
                ;;
            --)
                shift
                while [ "$#" -gt 0 ]; do
                    positional+=("$1")
                    shift
                done
                break
                ;;
            -*)
                usage_error "Unknown option: $1"
                ;;
            *)
                positional+=("$1")
                ;;
        esac
        shift
    done

    case "$BATS_JOBS" in
        ''|*[!0-9]*) usage_error "--jobs must be a positive integer" ;;
    esac
    [ "$BATS_JOBS" -ge 1 ] || usage_error "--jobs must be a positive integer"

    if [ "${#BATS_TAGS[@]}" -gt 0 ]; then
        local tag
        for tag in "${BATS_TAGS[@]}"; do
            [ -n "$tag" ] || usage_error "--tags requires a non-empty tag list"
        done
    fi

    [ -n "$OUTPUT_DIR" ] || usage_error "--output-dir must not be empty"
    case "$OUTPUT_DIR" in
        -*) usage_error "--output-dir must not begin with '-'" ;;
    esac

    if [ "$OUTPUT_DIR_SET" = true ] && [ "$JUNIT_ENABLED" = false ]; then
        usage_error "--output-dir requires --junit"
    fi

    if [ "${#positional[@]}" -gt 1 ]; then
        usage_error "Only one test category may be specified"
    fi

    if [ "${#positional[@]}" -eq 1 ]; then
        CATEGORY="${positional[0]}"
        if ! is_valid_category "$CATEGORY"; then
            usage_error "Unknown category: $CATEGORY"
        fi
    fi

    local mode_count=0
    [ "$CLEAN_ONLY" = true ] && mode_count=$((mode_count + 1))
    [ "$SECURITY_ONLY" = true ] && mode_count=$((mode_count + 1))
    [ -n "$CATEGORY" ] && mode_count=$((mode_count + 1))

    if [ "$mode_count" -gt 1 ]; then
        usage_error "Choose only one of --clean, --security, or a test category"
    fi

    if [ "$CLEAN_ONLY" = true ] || [ "$SECURITY_ONLY" = true ]; then
        if test_options_requested; then
            usage_error "BATS execution options require a test category or the default full test run"
        fi
    fi
}

prepare_report_dir() {
    local category="$1"
    local report_dir="$OUTPUT_DIR/$category"

    if [ -L "$OUTPUT_DIR" ] || [ -L "$report_dir" ]; then
        print_error "Refusing symlinked JUnit output path: $report_dir"
        return 1
    fi

    mkdir -p "$report_dir" || return 1
    chmod 700 "$report_dir" 2>/dev/null || true
    printf '%s' "$report_dir"
}

run_test_category() {
    local category="$1"
    # unit stays as a directory; all others are flat files under test/contexts/
    local test_path
    if [ -d "test/$category" ]; then
        test_path="test/$category"
    elif [ -f "test/contexts/${category}.bats" ]; then
        test_path="test/contexts/${category}.bats"
    else
        print_warning "Test category '$category' not found"
        return 1
    fi

    print_header "Running $category Tests"

    local report_dir=""
    if [ "$JUNIT_ENABLED" = true ]; then
        if ! report_dir=$(prepare_report_dir "$category"); then
            print_error "Unable to prepare JUnit report directory for $category"
            return 1
        fi
    fi

    # Run tests and capture results in an owner-private temporary file
    local output_file
    output_file=$(mktemp "${TMPDIR:-/tmp}/aicommit-test-${category}.XXXXXXXX") || return 1

    local bats_args=(--formatter tap)
    if [ "$PRINT_OUTPUT_ON_FAILURE" = true ]; then
        bats_args+=(--print-output-on-failure)
    fi
    if [ "$JOBS_SPECIFIED" = true ]; then
        bats_args+=(--jobs "$BATS_JOBS")
    fi
    if [ -n "$BATS_FILTER" ]; then
        bats_args+=(--filter "$BATS_FILTER")
    fi
    if [ "${#BATS_TAGS[@]}" -gt 0 ]; then
        local tag
        for tag in "${BATS_TAGS[@]}"; do
            bats_args+=(--filter-tags "$tag")
        done
    fi
    if [ "$JUNIT_ENABLED" = true ]; then
        bats_args+=(--report-formatter junit --output "$report_dir")
    fi

    if bats "${bats_args[@]}" "$test_path" > "$output_file" 2>&1; then
        TEST_RESULTS["$category"]="PASS"
        print_success "$category tests passed"
    else
        TEST_RESULTS["$category"]="FAIL"
        print_error "$category tests failed"
        if [ "$PRINT_OUTPUT_ON_FAILURE" = true ]; then
            echo "Detailed $category test output:"
            cat "$output_file"
        fi
    fi

    # Count passed and failed TAP test lines; both contribute to the total
    local category_total category_passed category_failed
    category_passed=$(awk '/^ok[[:space:]]+[0-9]+/ { count++ } END { print count + 0 }' "$output_file")
    category_failed=$(awk '/^not ok[[:space:]]+[0-9]+/ { count++ } END { print count + 0 }' "$output_file")
    category_total=$((category_passed + category_failed))

    TOTAL_TESTS=$((TOTAL_TESTS + category_total))
    PASSED_TESTS=$((PASSED_TESTS + category_passed))
    FAILED_TESTS=$((FAILED_TESTS + category_failed))

    # Show detailed results
    echo "Results: $category_passed/$category_total passed"
    echo

    rm -f "$output_file"
}

generate_report() {
    print_header "Test Summary Report"

    local any_category_failed=false

    echo "Test Categories Results:"
    for category in "${TEST_CATEGORIES[@]}"; do
        local result="${TEST_RESULTS[$category]:-SKIP}"
        local status_icon

        case "$result" in
            "PASS") status_icon="✅" ;;
            "FAIL") status_icon="❌"; any_category_failed=true ;;
            "SKIP") status_icon="⏭️" ;;
            *) status_icon="❓" ;;
        esac

        printf "%-15s: %s %s\n" "$category" "$status_icon" "$result"
    done

    echo
    echo "Overall Statistics:"
    echo "Total Tests: $TOTAL_TESTS"
    echo "Passed: $PASSED_TESTS"
    echo "Failed: $FAILED_TESTS"

    if [ "$FAILED_TESTS" -eq 0 ] && [ "$any_category_failed" = false ]; then
        echo -e "${GREEN}All tests passed! 🎉${NC}"
        return 0
    else
        echo -e "${RED}Some tests failed. Please check the output above.${NC}"
        return 1
    fi
}

run_security_scan() {
    print_header "Running Security Scan"

    local found_issue=false

    # Prefer gitleaks for actual secret detection (scans current files only)
    if command -v gitleaks >/dev/null 2>&1; then
        if gitleaks detect --source . --no-git --no-banner >/dev/null 2>&1; then
            print_success "gitleaks found no hardcoded secrets in current files"
        else
            print_error "gitleaks detected potential secrets in current files"
            gitleaks detect --source . --no-git --no-banner || true
            found_issue=true
        fi
    else
        print_warning "gitleaks not installed; skipping secret scan"
        echo "Install with: brew install gitleaks  (or equivalent)"
    fi

    if command -v trivy >/dev/null 2>&1; then
        if trivy fs --scanners secret --no-progress --quiet . >/dev/null 2>&1; then
            print_success "trivy found no filesystem secrets"
        else
            print_error "trivy detected potential filesystem secrets"
            trivy fs --scanners secret --no-progress . || true
            found_issue=true
        fi
    fi

    # Check for unsafe permissions
    local world_writable_scripts
    world_writable_scripts=$(find . -name "*.sh" -perm -0002 ! -path './test/*' 2>/dev/null)
    if [ -n "$world_writable_scripts" ]; then
        print_warning "World-writable shell scripts found"
        found_issue=true
    else
        print_success "Shell scripts have appropriate permissions"
    fi

    if [ "$found_issue" = true ]; then
        return 1
    fi

    echo
}

cleanup_test_artifacts() {
    print_header "Cleaning Up Test Artifacts"

    # Remove temporary test directories
    find /tmp -name ".aicommit*" -type d -mtime +1 -exec rm -rf {} + 2>/dev/null || true

    # Remove test logs
    find . -name "test-*.log" -mtime +1 -delete 2>/dev/null || true
    find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'aicommit-test-*' -type f -mtime +1 -delete 2>/dev/null || true

    print_success "Test artifacts cleaned up"
}

finish_with_report() {
    if generate_report; then
        cleanup_test_artifacts
        return 0
    fi
    return 1
}

show_usage() {
    echo "Usage: $0 [OPTIONS] [CATEGORY]"
    echo ""
    echo "Options:"
    echo "  -h, --help                    Show this help message"
    echo "  -c, --clean                   Clean up test artifacts only"
    echo "  -s, --security                Run security scan only"
    echo "      --jobs N                  Pass parallel job count to BATS"
    echo "      --filter REGEX            Run only tests matching REGEX"
    echo "      --tags TAGS               Run only tests matching BATS tags; repeatable"
    echo "      --junit                   Write per-category JUnit reports"
    echo "      --output-dir DIR          JUnit report root (requires --junit)"
    echo "      --print-output-on-failure Print detailed output for failed tests"
    echo ""
    echo "Categories:"
    for category in "${TEST_CATEGORIES[@]}"; do
        echo "  $category"
    done
    echo ""
    echo "Examples:"
    echo "  $0                                            # Run all tests"
    echo "  $0 unit                                       # Run only unit tests"
    echo "  $0 security                                   # Run only security tests"
    echo "  $0 --filter 'zsh' unit                        # Run filtered unit tests"
    echo "  $0 --jobs 4 unit                              # Run unit tests in parallel"
    echo "  $0 --junit --output-dir tmp/test-results smoke"
    echo "  $0 --security                                 # Run security scan"
    echo "  $0 --clean                                    # Clean up test artifacts"
    echo ""
    echo "Parallel execution requires GNU parallel or rush to be installed separately."
}

main() {
    parse_arguments "$@"

    if [ "$CLEAN_ONLY" = true ]; then
        cleanup_test_artifacts
        exit 0
    fi

    if [ "$SECURITY_ONLY" = true ]; then
        check_dependencies
        run_security_scan
        exit 0
    fi

    check_dependencies

    if [ -n "$CATEGORY" ]; then
        run_test_category "$CATEGORY"
    else
        run_security_scan

        # Run all test categories
        for category in "${TEST_CATEGORIES[@]}"; do
            run_test_category "$category"
        done
    fi

    if finish_with_report; then
        exit 0
    fi
    exit 1
}

# Run main function with all arguments
main "$@"
