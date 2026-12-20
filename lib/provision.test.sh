#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
provision="$script_dir/provision.sh"

run_provision() {
    FLAKE="$script_dir/.." bash "$provision" "$@"
}

expect_usage_error() {
    local label="$1"
    shift
    local status=0
    run_provision "$@" >/dev/null 2>&1 || status=$?
    if [ "$status" -ne 64 ]; then
        printf 'FAIL (%s): expected exit 64, got %s\n' "$label" "$status" >&2
        exit 1
    fi
    printf 'ok: %s\n' "$label"
}

expect_root_guard() {
    local label="$1"
    shift
    if [ "$(id -u)" -eq 0 ]; then
        printf 'skip (%s): running as root\n' "$label"
        return
    fi
    local err="" status=0
    err="$(run_provision "$@" 2>&1)" || status=$?
    if [ "$status" -ne 1 ] || [[ "$err" != *"run as root"* ]]; then
        printf 'FAIL (%s): expected root guard (exit 1), got exit %s: %s\n' "$label" "$status" "$err" >&2
        exit 1
    fi
    printf 'ok: %s\n' "$label"
}

help_out="$(run_provision --help)"
grep -q -- '--fresh' <<<"$help_out"
grep -q -- '--stage' <<<"$help_out"
printf 'ok: help lists --fresh and --stage\n'

expect_usage_error "install with no args" install
expect_usage_error "install --stage without --fresh" install --stage /tmp /media/usb
expect_usage_error "install --fresh with extra positional" install --fresh amarna extra
expect_usage_error "install --stage missing value" install --fresh --stage

expect_root_guard "install --fresh default host" install --fresh
expect_root_guard "install --fresh --stage=<dir> explicit host" install --fresh --stage=/tmp amarna
expect_root_guard "install backup mode explicit host" install /tmp amarna

printf 'PASS: all provision argument tests passed\n'
