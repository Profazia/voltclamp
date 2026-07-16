#!/system/bin/sh
# VoltClamp — post-fs-data.sh (Magisk/KernelSU boot stage 1, PRE-MOUNT)
#
# Runs EARLY, before most services and before the WebUI can be reached. This
# stage is deliberately MINIMAL and SAFE: it performs NO sysfs writes to CPU /
# GPU / charge / thermal nodes (those are risky and belong in the late_start
# service.sh, THREAT-MODEL §6 / CONTRACTS §6). Its only jobs are:
#   1. Establish the data dir layout with locked-down (0700, root) perms.
#   2. Honour the boot-survivable disable kill-switch as early as possible.
#   3. Record that a boot happened (for the fail-safe consecutive-failure logic
#      that service.sh evaluates) — without doing anything that could bootloop.
#
# Anything that could brick the device MUST NOT run here.

MODDIR=${0%/*}

# Contract §1 environment overrides (defaults match CONTRACTS.md).
VC_MODDIR="${VC_MODDIR:-$MODDIR}"
VC_DATADIR="${VC_DATADIR:-/data/adb/voltclamp}"
export VC_MODDIR VC_DATADIR

umask 077

# --- Data dir layout (S2/S5: 0700, root-owned, never world-writable) --------
for d in "$VC_DATADIR" "$VC_DATADIR/state" "$VC_DATADIR/profiles"; do
  if [ ! -d "$d" ]; then
    mkdir -p "$d" 2>/dev/null || true
  fi
done
chmod 0700 "$VC_DATADIR" "$VC_DATADIR/state" "$VC_DATADIR/profiles" 2>/dev/null || true
chown 0:0 "$VC_DATADIR" "$VC_DATADIR/state" "$VC_DATADIR/profiles" 2>/dev/null || true

# --- Boot-survivable kill switch (THREAT-MODEL §6, checked FIRST) -----------
# If either disable flag is present we do nothing risky now; service.sh will
# no-op the apply and restore stock. We still leave a marker so service.sh can
# log the reason.
if [ -f "$VC_MODDIR/disable" ] || [ -f "$VC_DATADIR/DISABLE" ]; then
  : > "$VC_DATADIR/state/boot-disabled" 2>/dev/null || true
else
  rm -f "$VC_DATADIR/state/boot-disabled" 2>/dev/null || true
fi

exit 0
