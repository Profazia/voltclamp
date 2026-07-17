#!/system/bin/sh
# VoltClamp — service.sh (Magisk/KernelSU boot stage: late_start / post-boot)
#
# This is the boot stage that triggers the persisted-profile apply and starts
# the automation daemon. Per the frozen seam (CONTRACTS §6 + BE_1):
#   * ALL staged-apply / crash-sentinel / boot-fail-counter / auto-disable /
#     panic-marker / profile-parse logic lives INSIDE `vc apply-boot` (BE_1).
#     service.sh must NOT touch those flags or it would erase the crash sentinel
#     before apply-boot can detect a mid-apply reboot on the NEXT boot.
#   * service.sh is a THIN, fail-safe wrapper (Release-It: fail-fast, time-bound,
#     let-it-crash). Its jobs:
#       1. Honour the boot-survivable kill switch FIRST (defense-in-depth).
#       2. Run `vc apply-boot` under an OUTER time bound as a backstop — if it
#          ever hangs, we kill it; the applying-sentinel apply-boot itself set
#          is then detected as a crash on the next boot and turned into a stock
#          restore. This is the correct fail-safe, not a duplicate of it.
#       3. Launch BE_3's `vc-autod` (which self-terminates if disabled).
#
# NEVER do risky sysfs writes directly here — everything goes through `vc`.

MODDIR=${0%/*}

# --- Contract §1 environment (defaults match CONTRACTS.md) ------------------
VC_MODDIR="${VC_MODDIR:-$MODDIR}"
VC_DATADIR="${VC_DATADIR:-/data/adb/voltclamp}"
VC_SYSFS_ROOT="${VC_SYSFS_ROOT:-/sys}"
export VC_MODDIR VC_DATADIR VC_SYSFS_ROOT
# Pass through android-tool / settings overrides only if the caller set them, so
# the fake-sysfs + stubbed-binary test harness is honoured end-to-end.
[ -n "${VC_SETTINGS_BIN:-}" ] && export VC_SETTINGS_BIN
[ -n "${VC_PM_BIN:-}" ]       && export VC_PM_BIN
[ -n "${VC_AM_BIN:-}" ]       && export VC_AM_BIN
[ -n "${VC_DUMPSYS_BIN:-}" ]  && export VC_DUMPSYS_BIN

umask 077

VC_BIN="$VC_MODDIR/bin/vc"
AUTOD_BIN="$VC_MODDIR/bin/vc-autod"
STATE_DIR="$VC_DATADIR/state"
APPLY_TIMEOUT_SECS=45

mkdir -p "$STATE_DIR" 2>/dev/null || true
chmod 0700 "$VC_DATADIR" "$STATE_DIR" 2>/dev/null || true
chown 0:0 "$VC_DATADIR" "$STATE_DIR" 2>/dev/null || true

log_boot() {
  ts=$(date +%s 2>/dev/null || echo 0)
  printf '%s boot service.sh %s\n' "$ts" "$1" >> "$STATE_DIR/boot.log" 2>/dev/null || true
}

# Portable, busybox-safe time bound: run "$@", kill it if it exceeds $1 secs.
# Returns the command's exit status (nonzero if it was killed).
run_bounded() {
  _secs=$1
  shift
  "$@" &
  _cmd_pid=$!
  ( sleep "$_secs"; kill -TERM "$_cmd_pid" 2>/dev/null ) &
  _killer_pid=$!
  wait "$_cmd_pid" 2>/dev/null
  _rc=$?
  kill -TERM "$_killer_pid" 2>/dev/null || true
  wait "$_killer_pid" 2>/dev/null || true
  return "$_rc"
}

launch_daemon() {
  # BE_3's automation daemon. Self-terminates if a disable flag appears; manages
  # its own pidfile at $STATE_DIR/autod.pid. Fire-and-forget.
  if [ -x "$AUTOD_BIN" ]; then
    "$AUTOD_BIN" >/dev/null 2>&1 &
    log_boot "autod-launched"
  else
    log_boot "autod-missing"
  fi
}

# ============================================================================
# 1. BOOT-SURVIVABLE KILL SWITCH — checked FIRST, before any write (§6).
#    If disabled: restore stock (idempotent panic-reset), do NOT apply, do NOT
#    launch the daemon.
# ============================================================================
if [ -f "$VC_MODDIR/disable" ] || [ -f "$VC_DATADIR/DISABLE" ]; then
  log_boot "disable-flag present -> restore stock, no apply, no daemon"
  if [ -x "$VC_BIN" ]; then
    run_bounded "$APPLY_TIMEOUT_SECS" "$VC_BIN" panic-reset >/dev/null 2>&1 || true
  fi
  exit 0
fi

# ============================================================================
# 2. Run apply-boot (BE_1) under an OUTER time bound. apply-boot is internally
#    fail-safe: invalid/missing/panic/crash-sentinel => stock no-op with its own
#    counter/auto-disable handling. We only add the hang backstop.
# ============================================================================
if [ -x "$VC_BIN" ]; then
  log_boot "apply-boot start (backstop timeout ${APPLY_TIMEOUT_SECS}s)"
  run_bounded "$APPLY_TIMEOUT_SECS" "$VC_BIN" apply-boot >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log_boot "apply-boot returned ok"
  else
    # A nonzero here most likely means our backstop KILLED a hung apply-boot.
    # We intentionally do NOT clear apply-boot's applying-sentinel or touch its
    # counter — leaving the sentinel set is exactly what lets the NEXT boot's
    # apply-boot detect the crash and restore stock. That is the fail-safe.
    log_boot "apply-boot returned rc=$rc (possible hang/backstop-kill); sentinel left for next-boot detection"
  fi
else
  log_boot "vc binary missing/not-exec -> no apply (fail-safe stock)"
fi

# ============================================================================
# 3. Refresh the capability cache at boot. The install-time probe in
#    customize.sh can run before /sys is fully populated (or be skipped on an
#    upgrade), which leaves a stale/empty caps.json and makes the WebUI report
#    every feature as unavailable. A late-boot re-probe against the now-settled
#    /sys tree fixes that. Read-only, non-fatal, time-bounded.
# ============================================================================
if [ -x "$VC_BIN" ]; then
  run_bounded "$APPLY_TIMEOUT_SECS" "$VC_BIN" caps >/dev/null 2>&1 || true
  log_boot "caps re-probed"
fi

# ============================================================================
# 4. Launch BE_3's automation daemon (heartbeat that drives watchdog-tick).
# ============================================================================
launch_daemon

exit 0
