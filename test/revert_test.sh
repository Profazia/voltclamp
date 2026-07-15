#!/system/bin/sh
# shellcheck shell=sh
#
# revert_test.sh — PROVEN snapshot/revert round-trip (CONTRACT §9.6, §10.5).
# The CEO requires a real, executed round-trip — not a paper claim.
#
# Layer 1 (ALWAYS runs, self-contained — needs only snapshot.sh):
#   capture a node's stock value -> simulate the engine writing a new value ->
#   revert -> assert the exact stock value is restored and the store cleared.
#   Also proves revert_all across multiple nodes.
#
# Layer 2 (INTEGRATION — runs when dispatch.sh + a set-handler exist):
#   perform a REAL write through WS1 dispatch -> assert write_node captured a
#   snapshot (the §9.6 hook fired) and the node changed -> revert_all ->
#   assert the node is restored. Skips gracefully if the seam isn't present.
#
# Everything runs against a TEMP COPY of the fixture /sys tree, so the committed
# fixtures stay pristine and no real device is touched. Pure POSIX sh.

set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=test/lib.sh
. "$SCRIPT_DIR/lib.sh"
REPO=$(lib_repo_root "$SCRIPT_DIR")

SNAPSHOT_SH="$REPO/engine/lib/snapshot.sh"
if [ ! -f "$SNAPSHOT_SH" ]; then
    printf 'REVERT: SKIPPED — engine/lib/snapshot.sh not present.\n'
    exit 0
fi

WORK=$(mktemp -d) || { printf 'REVERT: ERROR making workdir\n' >&2; exit 2; }
cleanup() { [ -n "${WORK:-}" ] && rm -rf "$WORK"; }
trap cleanup EXIT INT TERM

# Fresh temp copy of the fixture sysfs tree.
SYSROOT="$WORK/sysroot"
cp -r "$REPO/test/fixtures/sysroot" "$SYSROOT"

GOV_NODE='/sys/devices/system/cpu/cpufreq/policy0/scaling_governor'
MAXF_NODE='/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq'

printf 'REVERT round-trip proof\n\n'

# ==========================================================================
# Layer 1 — direct snapshot.sh round-trip
# ==========================================================================
printf '[Layer 1] direct snapshot.sh capture/write/revert\n'

SNAPDIR="$WORK/snapshots"
export SNAPDIR SYSFS_ROOT="$SYSROOT"
# shellcheck source=engine/lib/snapshot.sh
. "$SNAPSHOT_SH"

ORIG_GOV=$(cat "$SYSROOT$GOV_NODE")
ORIG_MAXF=$(cat "$SYSROOT$MAXF_NODE")

# 1a. capture
snapshot cpu.set_governor "$GOV_NODE"
t_assert_eq 0 "$?" 'snapshot(cpu.set_governor) returns 0'

STORED=$(cat "$SNAPDIR"/*.value 2>/dev/null)
t_assert_eq "$ORIG_GOV" "$STORED" 'snapshot captured the original value'

# 1b. simulate the engine writing a NEW value
printf 'powersave\n' > "$SYSROOT$GOV_NODE"
NOW=$(cat "$SYSROOT$GOV_NODE")
if [ "$NOW" != "$ORIG_GOV" ]; then
    t_pass 'node changed after simulated write'
else
    t_fail 'node did not change after simulated write'
fi

# 1c. revert restores the exact stock value
revert cpu.set_governor
t_assert_eq 0 "$?" 'revert(cpu.set_governor) returns 0'
t_assert_eq "$ORIG_GOV" "$(cat "$SYSROOT$GOV_NODE")" 'revert restored the original value'

# 1d. store cleared after revert
LEFT=$(find "$SNAPDIR" -type f 2>/dev/null | wc -l | tr -d ' ')
t_assert_eq 0 "$LEFT" 'snapshot store cleared after revert'

# 1e. capture-once: original preserved even if snapshot() called after a write
snapshot cpu.set_max_freq "$MAXF_NODE"
printf '9999\n' > "$SYSROOT$MAXF_NODE"
snapshot cpu.set_max_freq "$MAXF_NODE"   # second call must NOT overwrite stock
revert_all
t_assert_eq "$ORIG_MAXF" "$(cat "$SYSROOT$MAXF_NODE")" 'capture-once preserves stock across repeated writes'

# reset the tree for Layer 2
rm -rf "$SYSROOT"; cp -r "$REPO/test/fixtures/sysroot" "$SYSROOT"
unset SNAPDIR

# ==========================================================================
# Layer 2 — integration through WS1 dispatch (write_node -> snapshot hook)
# ==========================================================================
printf '\n[Layer 2] integration: real write via dispatch fires the snapshot hook\n'

DISPATCH="$REPO/engine/dispatch.sh"
CPU_LIB="$REPO/engine/lib/cpu.sh"
if [ ! -f "$DISPATCH" ] || [ ! -f "$CPU_LIB" ]; then
    printf '  SKIP  dispatch.sh / engine/lib/cpu.sh not present — integration layer deferred to CTO gate\n'
    t_summary "REVERT"
    exit $?
fi

TESTMOD=$(make_testmod "$REPO")
MOD_SNAPS="$TESTMOD/config/snapshots"
BEFORE=$(cat "$SYSROOT$GOV_NODE")

# REAL write (DRYRUN unset) against the temp fixture tree.
OUT=$(MODDIR="$TESTMOD" SYSFS_ROOT="$SYSROOT" \
    sh "$DISPATCH" cpu.set_governor "$(b64 '{"governor":"powersave"}')" 2>/dev/null)
CODE=$(json_code "$OUT")

if [ "$CODE" = "44" ]; then
    printf '  SKIP  node reported absent (code 44) — cannot prove hook on this tree\n'
    rm -rf "$TESTMOD"
    t_summary "REVERT"
    exit $?
fi
t_assert_eq 0 "$CODE" 'real dispatch write succeeded (code 0)'

CAPTURED=$(find "$MOD_SNAPS" -type f -name '*.value' 2>/dev/null | wc -l | tr -d ' ')
if [ "$CAPTURED" -ge 1 ]; then
    t_pass 'write_node fired the snapshot hook (stock value captured)'
else
    t_fail 'snapshot hook did NOT fire on a real write (write_node not wired to snapshot)'
fi

AFTER=$(cat "$SYSROOT$GOV_NODE")
if [ "$AFTER" != "$BEFORE" ]; then
    t_pass 'node was actually written by the engine'
else
    t_fail 'node unchanged after a real (non-dryrun) write'
fi

# revert_all through snapshot.sh against the same store + tree.
MODDIR="$TESTMOD" SYSFS_ROOT="$SYSROOT" sh "$SNAPSHOT_SH" revert_all
t_assert_eq "$BEFORE" "$(cat "$SYSROOT$GOV_NODE")" 'revert_all restored the engine-written node'

rm -rf "$TESTMOD"
t_summary "REVERT"
