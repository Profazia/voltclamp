#!/system/bin/sh
# shellcheck shell=sh
#
# run_all.sh — the WS6 verification harness the CTO runs at the integration gate
# (CONTRACT §10). ONE command, ONE exit code. Runs, in order:
#   1. shellcheck   — lint EVERY .sh in the repo (hard gate, §10.1)
#   2. json         — parse + CONTRACT §7 shape of all shipped JSON
#   3. injection    — hostile-param suite, every input rejected (§10.4, C1/C5/C7)
#   4. revert       — proven snapshot/revert round-trip (§9.6, §10.5)
#   5. safemode     — bootloop-escape gate (C3)
#
# Each gate is self-contained and SKIPS gracefully when a peer's file isn't
# present yet (reported as SKIP, not FAIL). Exit code is non-zero iff any gate
# FAILED. A trailing coverage report shows exactly which slices ran.
#
# Pure POSIX sh. Usage: sh test/run_all.sh

set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

# gate id -> script
GATES='shellcheck:shellcheck.sh json:json_validate.sh injection:injection_tests.sh revert:revert_test.sh safemode:safemode_test.sh'

FAILED=''
SKIPPED=''
PASSED=''

printf '========================================================\n'
printf ' VoltClamp verification harness (test/run_all.sh)\n'
printf '========================================================\n'

for _entry in $GATES; do
    _name=${_entry%%:*}
    _script="$SCRIPT_DIR/${_entry#*:}"

    printf '\n-------- gate: %s --------\n' "$_name"
    if [ ! -f "$_script" ]; then
        printf '  (missing %s — skipped)\n' "${_entry#*:}"
        SKIPPED="$SKIPPED $_name"
        continue
    fi

    _out=$(sh "$_script" 2>&1)
    _rc=$?
    printf '%s\n' "$_out"

    if [ "$_rc" -ne 0 ]; then
        FAILED="$FAILED $_name"
    elif printf '%s' "$_out" | grep -q 'SKIPPED'; then
        SKIPPED="$SKIPPED $_name"
    else
        PASSED="$PASSED $_name"
    fi
done

printf '\n========================================================\n'
printf ' COVERAGE REPORT\n'
printf '========================================================\n'
printf '  PASSED :%s\n' "${PASSED:-  (none)}"
printf '  SKIPPED:%s   (peer files not present yet — rerun at integration gate)\n' "${SKIPPED:-  (none)}"
printf '  FAILED :%s\n' "${FAILED:-  (none)}"

if [ -n "$FAILED" ]; then
    printf '\nRESULT: FAIL — one or more gates failed:%s\n' "$FAILED"
    exit 1
fi

printf '\nRESULT: PASS — all present gates green.\n'
exit 0
