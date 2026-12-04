#!/usr/bin/env bash
set -euo pipefail

BATS_VERSION="1.14.0"
BATS_COMMIT="eb7f42f8d608ac693d7a4b67474f6714ea68cfc5"
BATS_SHA256="845574549f4c9777bf02fcdf307f1bf347d40c66920fb6b47dcc8fdfa065ac39"
BATS_URL="https://codeload.github.com/bats-core/bats-core/tar.gz/${BATS_COMMIT}"
TMP_ROOT=""

usage() {
    cat <<EOF
Usage: $0 [INSTALL_DIR]

Install BATS ${BATS_VERSION} from the immutable bats-core commit:
${BATS_COMMIT}

The archive SHA-256 is verified before extraction:
${BATS_SHA256}

INSTALL_DIR defaults to:
\${XDG_DATA_HOME:-\$HOME/.local/share}/aicommit/bats/${BATS_VERSION}

This installer never uses sudo and never modifies shell profiles.
EOF
}

fail() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    case "${TMP_ROOT:-}" in
        */.aicommit-bats-install.*) rm -rf "$TMP_ROOT" ;;
    esac
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || fail "missing required command: $1"
}

sha256_file() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        return 1
    fi
}

version_matches() {
    local bats_bin="$1"
    local version_output

    [ -x "$bats_bin" ] || return 1
    version_output="$("$bats_bin" --version 2>/dev/null || true)"
    [ "$version_output" = "Bats $BATS_VERSION" ]
}

print_path_instruction() {
    local install_dir="$1"
    local bin_dir

    bin_dir=$(cd "$install_dir/bin" && pwd -P) || return 1
    echo "Add to PATH: export PATH=\"$bin_dir:\$PATH\""
}

main() {
    case "${1:-}" in
        -h|--help)
            usage
            exit 0
            ;;
    esac

    if [ "$#" -gt 1 ]; then
        usage >&2
        exit 2
    fi

    local install_dir
    if [ "$#" -eq 1 ]; then
        install_dir="$1"
    else
        install_dir="${XDG_DATA_HOME:-$HOME/.local/share}/aicommit/bats/$BATS_VERSION"
    fi

    [ -n "$install_dir" ] || fail "install directory must not be empty"
    [ "$install_dir" != "/" ] || fail "refusing to install into /"
    case "$install_dir" in
        -*) fail "install directory must not begin with '-'" ;;
    esac

    require_command curl
    require_command tar
    require_command awk
    require_command find
    require_command mktemp

    if [ -L "$install_dir" ]; then
        fail "refusing symlinked install directory: $install_dir"
    fi

    if [ -e "$install_dir" ]; then
        [ -d "$install_dir" ] || fail "install path exists and is not a directory: $install_dir"
        if version_matches "$install_dir/bin/bats"; then
            printf 'Bats %s is already installed at %s\n' "$BATS_VERSION" "$install_dir"
            print_path_instruction "$install_dir" || fail "unable to resolve installed BATS bin directory"
            exit 0
        fi
        fail "unexpected existing install directory: $install_dir"
    fi

    local parent_dir
    parent_dir=$(dirname "$install_dir")
    mkdir -p "$parent_dir" || fail "unable to create install parent: $parent_dir"

    TMP_ROOT=$(mktemp -d "$parent_dir/.aicommit-bats-install.XXXXXXXX") || fail "unable to create secure temporary directory"
    trap cleanup EXIT
    trap 'exit 1' INT TERM

    local archive="$TMP_ROOT/bats.tar.gz"
    if ! curl --fail --location --silent --show-error --proto '=https' --output "$archive" "$BATS_URL"; then
        fail "unable to download pinned BATS archive"
    fi

    local actual_sha
    if ! actual_sha=$(sha256_file "$archive"); then
        fail "missing SHA-256 utility: install shasum or sha256sum"
    fi
    if [ "$actual_sha" != "$BATS_SHA256" ]; then
        fail "BATS archive checksum mismatch"
    fi

    local archive_root="bats-core-$BATS_COMMIT"
    local extract_dir="$TMP_ROOT/extract"
    local runtime_root="$extract_dir/$archive_root"
    mkdir "$extract_dir" || fail "unable to create extraction directory"

    if ! tar -xzf "$archive" -C "$extract_dir" \
        "$archive_root/bin" \
        "$archive_root/lib" \
        "$archive_root/libexec" \
        "$archive_root/man" \
        "$archive_root/LICENSE.md"; then
        fail "unable to extract pinned BATS archive"
    fi

    [ -f "$runtime_root/bin/bats" ] || fail "extracted archive is missing bin/bats"
    [ -f "$runtime_root/libexec/bats-core/bats" ] || fail "extracted archive is missing libexec/bats-core/bats"
    [ -d "$runtime_root/lib/bats-core" ] || fail "extracted archive is missing lib/bats-core"

    local extracted_symlink
    extracted_symlink=$(find "$runtime_root/bin" "$runtime_root/lib" "$runtime_root/libexec" -type l -print -quit 2>/dev/null)
    [ -z "$extracted_symlink" ] || fail "refusing unexpected symlink in BATS runtime: $extracted_symlink"

    chmod 755 "$runtime_root/bin/"* "$runtime_root/libexec/bats-core/"*
    chmod 644 "$runtime_root/lib/bats-core/"* 2>/dev/null || true

    local extracted_version
    if ! extracted_version=$("$runtime_root/bin/bats" --version 2>/dev/null); then
        fail "extracted BATS executable did not run"
    fi
    if [ "$extracted_version" != "Bats $BATS_VERSION" ]; then
        fail "extracted BATS version mismatch: $extracted_version"
    fi

    mv "$runtime_root" "$install_dir" || fail "unable to move BATS into $install_dir"
    printf 'Installed Bats %s to %s\n' "$BATS_VERSION" "$install_dir"
    print_path_instruction "$install_dir" || fail "unable to resolve installed BATS bin directory"
}

main "$@"
