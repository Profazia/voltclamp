#!/system/bin/sh
# VoltClamp — uninstall.sh (Magisk / KernelSU module removal)
#
# Removing the module MUST NEVER leave the device in a degraded safety state
# (THREAT-MODEL §6/M14): charging disabled, thermal disabled, or CPUs offline.
# Strategy (defense in depth):
#   1. Best-effort `vc panic-reset` — restores captured stock defaults + runs the
#      domain hooks (re-enable thermal, clear bypass/charging, re-online CPUs).
#   2. UNCONDITIONAL raw safe-restore fallback — even if vc/lib/state are gone,
#      force the SAFE direction on every known node: CPUs online, thermal zones
#      enabled, bypass cleared, charging enabled. These directions are safe on
#      any device (we never write a tuned/dangerous value here).
#   3. Remove the module data dir.
#
# No `set -e`: node writes may fail on read-only/absent nodes; that must not
# abort the safety restore.

MODPATH="${MODPATH:-${0%/*}}"
VC_MODDIR="${VC_MODDIR:-$MODPATH}"
VC_DATADIR="${VC_DATADIR:-/data/adb/voltclamp}"
VC_SYSFS_ROOT="${VC_SYSFS_ROOT:-/sys}"
export VC_MODDIR VC_DATADIR VC_SYSFS_ROOT

umask 077

# --- 1. best-effort stock restore via panic-reset ---------------------------
if [ -x "$VC_MODDIR/bin/vc" ]; then
  "$VC_MODDIR/bin/vc" panic-reset >/dev/null 2>&1 &
  _pid=$!
  ( sleep 30; kill -TERM "$_pid" 2>/dev/null ) >/dev/null 2>&1 &
  _kp=$!
  wait "$_pid" 2>/dev/null
  kill -TERM "$_kp" 2>/dev/null
  wait "$_kp" 2>/dev/null
fi

# --- 2. raw safe-restore fallback (only SAFE directions) --------------------
_safe_write() {
  _abs="$VC_SYSFS_ROOT/$1"
  [ -f "$_abs" ] || return 0
  [ -w "$_abs" ] || return 0
  printf '%s' "$2" > "$_abs" 2>/dev/null || true
}

# Bring every CPU online (skip cpu0 — always online / unwritable).
find "$VC_SYSFS_ROOT/devices/system/cpu" -maxdepth 1 -name 'cpu[0-9]*' 2>/dev/null \
  | while IFS= read -r _d; do
      _n=${_d##*/}
      [ "${_n#cpu}" = 0 ] && continue
      _safe_write "devices/system/cpu/$_n/online" 1
    done

# Re-enable every thermal zone (never leave throttling disabled).
find "$VC_SYSFS_ROOT/class/thermal" -maxdepth 1 -name 'thermal_zone[0-9]*' 2>/dev/null \
  | while IFS= read -r _d; do
      _n=${_d##*/}
      _safe_write "class/thermal/$_n/mode" enabled
    done

# Clear any charge bypass / re-enable charging across all supplies.
find "$VC_SYSFS_ROOT/class/power_supply" -maxdepth 1 -mindepth 1 2>/dev/null \
  | while IFS= read -r _sup; do
      _sn=${_sup##*/}
      _safe_write "class/power_supply/$_sn/input_suspend" 0
      _safe_write "class/power_supply/$_sn/batt_slate_mode" 0
      _safe_write "class/power_supply/$_sn/op_disable_charge" 0
      _safe_write "class/power_supply/$_sn/charging_enabled" 1
      _safe_write "class/power_supply/$_sn/battery_charging_enabled" 1
    done

# --- 3. remove module data dir ----------------------------------------------
rm -rf "$VC_DATADIR" 2>/dev/null || true

exit 0
