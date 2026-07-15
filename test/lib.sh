# shellcheck shell=sh
#
# lib.sh — shared helpers for the WS6 test harness. SOURCED, never executed
# (no shebang, no top-level side effects). Pure POSIX sh.
#
# Provides: repo_root discovery, base64/JSON helpers, a throwaway test-module
# builder, and a tiny assertion framework with pass/fail counters.

# --- discovery ------------------------------------------------------------

# Echo the repo root, given the directory of the sourcing script's test/ dir.
lib_repo_root() {
    CDPATH='' cd -- "$1/.." && pwd
}

# --- encoding / parsing ---------------------------------------------------

b64() {
    printf '%s' "$1" | base64 | tr -d '\n'
}

lib_have_jq() {
    command -v jq >/dev/null 2>&1
}

# Extract the integer "code" field from a single-line JSON envelope.
json_code() {
    _js=$1
    if lib_have_jq; then
        _c=$(printf '%s' "$_js" | jq -r '.code // empty' 2>/dev/null)
        if [ -n "$_c" ] && [ "$_c" != "null" ]; then
            printf '%s' "$_c"
            return 0
        fi
    fi
    # Fallback parser (no jq): first "code": <int>.
    printf '%s' "$_js" | sed -n 's/.*"code"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n1
}

# Extract the boolean "ok" field.
json_ok() {
    _js=$1
    if lib_have_jq; then
        _v=$(printf '%s' "$_js" | jq -r '.ok' 2>/dev/null)
        case "$_v" in true|false) printf '%s' "$_v"; return 0 ;; esac
    fi
    printf '%s' "$_js" | sed -n 's/.*"ok"[[:space:]]*:[[:space:]]*\(true\|false\).*/\1/p' | head -n1
}

# --- throwaway test module ------------------------------------------------

# make_testmod <repo_root> -> echoes path to a fresh, fully self-contained
# module dir wired for a device-free run: engine/ COPIED from the repo (a copy,
# NOT a symlink — engine scripts self-resolve MODDIR via realpath, and a symlink
# would resolve back to the repo and defeat config isolation), config/ a
# writable copy of the fixture config, an empty log/, and module.prop.
make_testmod() {
    _repo=$1
    _m=$(mktemp -d) || return 1
    cp -r "$_repo/engine" "$_m/engine"
    cp -r "$_repo/test/fixtures/config" "$_m/config"
    mkdir -p "$_m/log"
    if [ -f "$_repo/module.prop" ]; then
        cp "$_repo/module.prop" "$_m/module.prop"
    else
        printf 'id=voltclamp\nname=VoltClamp\nversion=test\n' > "$_m/module.prop"
    fi
    printf '%s' "$_m"
}

# --- assertions -----------------------------------------------------------

TESTS_RUN=0
TESTS_FAILED=0

t_pass() {
    TESTS_RUN=$((TESTS_RUN + 1))
    printf '  PASS  %s\n' "$1"
}

t_fail() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf '  FAIL  %s\n' "$1"
}

# t_assert_eq <expected> <actual> <description>
t_assert_eq() {
    if [ "$1" = "$2" ]; then
        t_pass "$3"
    else
        t_fail "$3 (expected [$1], got [$2])"
    fi
}

# Print a summary line and return non-zero if any test failed.
t_summary() {
    printf '\n%s: %d run, %d failed\n' "${1:-RESULT}" "$TESTS_RUN" "$TESTS_FAILED"
    [ "$TESTS_FAILED" -eq 0 ]
}
