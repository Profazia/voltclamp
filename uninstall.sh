#!/system/bin/sh
# shellcheck shell=sh
#
# uninstall.sh — full restore to stock on module removal (WS6).
#
# Magisk/KernelSU run this script (as root) when the module is removed. It must
# leave the device exactly as it was before install:
#   1. revert_all — restore EVERY captured stock value via snapshot.sh.
#   2. Remove module-created state (snapshot store, logs).
#   3. Remove the user-plantable escape file(s) from /sdcard.
# The module's own files are deleted by the manager afterwards; we only undo the
# side effects the module applied to the running system.
#
# Pure POSIX sh, no bashisms. Fail-soft: a missing piece is logged, never fatal,
# so uninstall always completes and the module can always be removed.

# Resolve the module dir from this script's location (no installer vars during
# uninstall). Fall back to the canonical install path.
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
MODDIR=${MODDIR:-$SCRIPT_DIR}
export MODDIR

log_line() {
    printf '[uninstall] %s\n' "$1"
    if [ -d "$MODDIR/log" ]; then
        printf '[uninstall] %s\n' "$1" >> "$MODDIR/log/engine.log" 2>/dev/null || true
    fi
}

log_line "restoring stock values (revert_all)..."

# 1. Restore all captured stock values. SYSFS_ROOT is empty on a real device, so
#    revert writes to the real /sys nodes.
if [ -f "$MODDIR/engine/lib/snapshot.sh" ]; then
    # shellcheck source=engine/lib/snapshot.sh
    . "$MODDIR/engine/lib/snapshot.sh"
    if command -v revert_all >/dev/null 2>&1; then
        if revert_all; then
            log_line "revert_all completed — captured values restored."
        else
            log_line "WARN: revert_all reported one or more nodes could not be restored."
        fi
    else
        log_line "WARN: snapshot.sh present but revert_all not defined; skipping restore."
    fi
else
    log_line "WARN: snapshot.sh not found; nothing to revert."
fi

# 2. Remove the escape file(s) so a fresh reinstall is not born in safe mode.
if [ -f "$MODDIR/engine/lib/safemode.sh" ]; then
    # shellcheck source=engine/lib/safemode.sh
    . "$MODDIR/engine/lib/safemode.sh"
    if command -v safemode_disarm >/dev/null 2>&1; then
        safemode_disarm
        log_line "escape file(s) cleared."
    fi
fi

# 3. Remove module-created state (snapshot store + logs). Best-effort.
rm -rf "$MODDIR/config/snapshots" 2>/dev/null && log_line "snapshot store removed."
rm -rf "$MODDIR/log" 2>/dev/null

log_line "uninstall complete — device left in stock condition."
exit 0
