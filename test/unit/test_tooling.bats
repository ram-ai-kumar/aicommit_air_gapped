#!/usr/bin/env bats
# Tooling Tests — pinned BATS installer and test runner behavior.

setup() {
    source "$(dirname "$BATS_TEST_FILENAME")/../test_helper.sh"
    setup_test_env
}

teardown() {
    cleanup_test_env
}

write_fake_bats() {
    local fakebin="$1"
    mkdir -p "$fakebin"
    cat > "$fakebin/bats" <<'FAKE_BATS'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
    printf 'Bats 1.14.0\n'
    exit 0
fi
printf '1..3\n'
printf 'ok 1 passing\n'
printf 'not ok 2 failing\n'
printf 'ok 3 passing\n'
exit 1
FAKE_BATS
    chmod +x "$fakebin/bats"
}

@test "install-bats help succeeds without network or installation" {
    run "$ORIGINAL_DIR/scripts/install-bats.sh" --help
    [ "$status" -eq 0 ]
    assert_output_contains "BATS 1.14.0"
    assert_output_contains "eb7f42f8d608ac693d7a4b67474f6714ea68cfc5"
    assert_output_contains "never uses sudo"
}

@test "test tooling shell scripts have valid bash syntax" {
    run bash -n "$ORIGINAL_DIR/scripts/install-bats.sh"
    [ "$status" -eq 0 ]

    run bash -n "$ORIGINAL_DIR/test/run_tests.sh"
    [ "$status" -eq 0 ]
}

@test "test runner help documents modern opt-in BATS flags" {
    run "$ORIGINAL_DIR/test/run_tests.sh" --help
    [ "$status" -eq 0 ]

    local expected
    for expected in --jobs --filter --tags --junit --output-dir --print-output-on-failure; do
        assert_output_contains "$expected"
    done
}

@test "test runner rejects invalid parallel job counts before execution" {
    run "$ORIGINAL_DIR/test/run_tests.sh" --jobs 0 smoke
    [ "$status" -eq 2 ]
    assert_output_contains "--jobs must be a positive integer"
}

@test "test runner counts failed TAP lines in totals and exits nonzero" {
    local fakebin="$TEST_TEMP_DIR/fakebin"
    write_fake_bats "$fakebin"

    run env PATH="$fakebin:$PATH" bash -c 'cd "$1" && ./test/run_tests.sh smoke' _ "$ORIGINAL_DIR"
    [ "$status" -ne 0 ]
    assert_output_contains "Total Tests: 3"
    assert_output_contains "Passed: 2"
    assert_output_contains "Failed: 1"
    assert_output_contains "smoke          : ❌ FAIL"
}

@test "security scan completes with portable shell permission validation" {
    local fakebin="$TEST_TEMP_DIR/fakebin"
    write_fake_bats "$fakebin"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$fakebin/gitleaks"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$fakebin/trivy"
    chmod +x "$fakebin/gitleaks" "$fakebin/trivy"

    run env PATH="$fakebin:$PATH" bash -c 'cd "$1" && ./test/run_tests.sh --security' _ "$ORIGINAL_DIR"
    [ "$status" -eq 0 ]
    assert_output_contains "Shell scripts have appropriate permissions"
}
