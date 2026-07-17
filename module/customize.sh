#!/system/bin/sh
# VoltClamp — customize.sh (Magisk / KernelSU install-time)
#
# Runs ONCE at install under the module installer (Magisk provides MODPATH,
# ui_print, set_perm_recursive; KernelSU provides the same shims). Jobs (M14/§5):
#   1. Lock down permissions (bin/ + vendor/ = 0755 root; data dir = 0700 root).
#   2. CAPTURE STOCK DEFAULTS for every managed node into
#      $VC_DATADIR/state/stock-defaults.json BEFORE the module ever writes — the
#      known-good baseline panic-reset / fail-safe / uninstall restore. Runs
#      before any sysfs write (customize performs NONE) and is SKIPPED on upgrade
#      so we never capture our own tuned values as "stock".
#   3. Probe capabilities via `vc caps` so the feature map exists at first boot.
#
# NO risky sysfs writes here — capture is strictly read-only.

# Magisk/KernelSU set MODPATH. Fall back for manual/testing invocation.
MODPATH="${MODPATH:-${0%/*}}"

VC_DATADIR="${VC_DATADIR:-/data/adb/voltclamp}"
VC_SYSFS_ROOT="${VC_SYSFS_ROOT:-/sys}"
STATE_DIR="$VC_DATADIR/state"
STOCK="$STATE_DIR/stock-defaults.json"

# ui_print may not exist outside the installer; provide a fallback.
if ! command -v ui_print >/dev/null 2>&1; then
  ui_print() { echo "$1"; }
fi

umask 077

# ---------------------------------------------------------------------------
# Stock-defaults capture helpers (defined BEFORE use).
# Schema frozen with BE_1:
#   {"version":1,"captured_at":<epoch>,
#    "nodes":[{"id":"<rel-path>","value":"<stock>","domain":"...","kind":"sysfs"}]}
# Only single safe tokens (write_node's value grammar ^[A-Za-z0-9_.:+-]{1,64}$)
# are recorded so panic-reset can always write them back verbatim.
# ---------------------------------------------------------------------------

_vc_valid_token() {
  case "$1" in
    ''|*[!A-Za-z0-9_.:+-]*) return 1 ;;
    *) [ "${#1}" -le 64 ] ;;
  esac
}

# Append one JSON object line to the accumulator file $VC_TMP.
# $1 = relative node path, $2 = domain
_vc_capture_one() {
  _rel=$1
  _dom=$2
  _abs="$VC_SYSFS_ROOT/$_rel"
  [ -f "$_abs" ] || return 0
  _v=$(cat "$_abs" 2>/dev/null) || return 0
  _vc_valid_token "$_v" || return 0
  printf '{"id":"%s","value":"%s","domain":"%s","kind":"sysfs"}\n' "$_rel" "$_v" "$_dom" >> "$VC_TMP"
}

_vc_capture_stock_defaults() {
  VC_TMP=$(mktemp 2>/dev/null || echo "$STATE_DIR/.stock.tmp")
  : > "$VC_TMP"

  # CPU cpufreq — GKI policy layout
  find "$VC_SYSFS_ROOT/devices/system/cpu/cpufreq" -maxdepth 1 -name 'policy[0-9]*' 2>/dev/null \
    | while IFS= read -r _d; do
        _n=${_d##*/}
        _vc_capture_one "devices/system/cpu/cpufreq/$_n/scaling_max_freq" cpu
        _vc_capture_one "devices/system/cpu/cpufreq/$_n/scaling_min_freq" cpu
        _vc_capture_one "devices/system/cpu/cpufreq/$_n/scaling_governor" cpu
      done

  # CPU cpufreq — legacy per-cpu layout + online state (skip cpu0)
  find "$VC_SYSFS_ROOT/devices/system/cpu" -maxdepth 1 -name 'cpu[0-9]*' 2>/dev/null \
    | while IFS= read -r _d; do
        _n=${_d##*/}                 # e.g. cpu3
        _idx=${_n#cpu}
        if [ -d "$_d/cpufreq" ]; then
          _vc_capture_one "devices/system/cpu/$_n/cpufreq/scaling_max_freq" cpu
          _vc_capture_one "devices/system/cpu/$_n/cpufreq/scaling_min_freq" cpu
          _vc_capture_one "devices/system/cpu/$_n/cpufreq/scaling_governor" cpu
        fi
        if [ "$_idx" != 0 ] && [ -f "$_d/online" ]; then
          _vc_capture_one "devices/system/cpu/$_n/online" cpu
        fi
      done

  # GPU — kgsl
  _vc_capture_one "class/kgsl/kgsl-3d0/devfreq/max_freq" gpu
  _vc_capture_one "class/kgsl/kgsl-3d0/devfreq/min_freq" gpu
  _vc_capture_one "class/kgsl/kgsl-3d0/devfreq/governor" gpu
  _vc_capture_one "class/kgsl/kgsl-3d0/max_gpuclk" gpu
  # GPU — devfreq: *.gpu (legacy), *kgsl-3d0 (Qualcomm/Adreno), *.gpu@* (some SoCs)
  for _gpat in '*.gpu' '*kgsl-3d0' '*.gpu@*'; do
    find "$VC_SYSFS_ROOT/class/devfreq" -maxdepth 1 -name "$_gpat" 2>/dev/null \
      | while IFS= read -r _d; do
          _n=${_d##*/}
          _vc_capture_one "class/devfreq/$_n/max_freq" gpu
          _vc_capture_one "class/devfreq/$_n/min_freq" gpu
          _vc_capture_one "class/devfreq/$_n/governor" gpu
        done
  done

  # Charge — every present limit/bypass node across all supplies.
  find "$VC_SYSFS_ROOT/class/power_supply" -maxdepth 1 -mindepth 1 2>/dev/null \
    | while IFS= read -r _sup; do
        _sn=${_sup##*/}
        for _c in charge_control_limit charge_stop_level charge_stop_threshold \
                  input_suspend charging_enabled battery_charging_enabled \
                  op_disable_charge batt_slate_mode; do
          _vc_capture_one "class/power_supply/$_sn/$_c" charge
        done
      done

  # Thermal — zone modes + cooling device states.
  find "$VC_SYSFS_ROOT/class/thermal" -maxdepth 1 -name 'thermal_zone[0-9]*' 2>/dev/null \
    | while IFS= read -r _d; do
        _n=${_d##*/}
        _vc_capture_one "class/thermal/$_n/mode" thermal
      done
  find "$VC_SYSFS_ROOT/class/thermal" -maxdepth 1 -name 'cooling_device[0-9]*' 2>/dev/null \
    | while IFS= read -r _d; do
        _n=${_d##*/}
        _vc_capture_one "class/thermal/$_n/cur_state" thermal
      done

  # Join the one-per-line JSON objects into an array (subshell-safe).
  _nodes=$(awk 'NR>1{printf ","}{printf "%s",$0}' "$VC_TMP" 2>/dev/null)
  _ts=$(date +%s 2>/dev/null || echo 0)
  mkdir -p "$STATE_DIR" 2>/dev/null
  printf '{"version":1,"captured_at":%s,"nodes":[%s]}\n' "$_ts" "$_nodes" > "$STOCK"
  chmod 0600 "$STOCK" 2>/dev/null
  chown 0:0 "$STOCK" 2>/dev/null
  rm -f "$VC_TMP" 2>/dev/null
}

# ===========================================================================
# Main install flow
# ===========================================================================

ui_print "- VoltClamp: preparing module"

# --- 1. data dir + permissions ----------------------------------------------
mkdir -p "$VC_DATADIR" "$STATE_DIR" "$VC_DATADIR/profiles" 2>/dev/null
chmod 0700 "$VC_DATADIR" "$STATE_DIR" "$VC_DATADIR/profiles" 2>/dev/null
chown 0:0 "$VC_DATADIR" "$STATE_DIR" "$VC_DATADIR/profiles" 2>/dev/null

if command -v set_perm_recursive >/dev/null 2>&1; then
  # dirs 0755, files 0755, root:root — covers bin/, bin/lib, bin/domains,
  # bin/vendor (BE_1's jq binaries) and all .sh so vc + daemon are executable.
  set_perm_recursive "$MODPATH/bin" 0 0 0755 0755
else
  chmod -R 0755 "$MODPATH/bin" 2>/dev/null
  chown -R 0:0 "$MODPATH/bin" 2>/dev/null
fi

# --- 2. capture stock defaults (skip on upgrade) ----------------------------
if [ -f "$STOCK" ]; then
  ui_print "- VoltClamp: stock defaults already captured; keeping originals"
else
  ui_print "- VoltClamp: capturing stock defaults (safety baseline)"
  _vc_capture_stock_defaults
fi

# --- 3. capability probe -----------------------------------------------------
if [ -x "$MODPATH/bin/vc" ]; then
  ui_print "- VoltClamp: probing device capabilities"
  VC_MODDIR="$MODPATH" VC_DATADIR="$VC_DATADIR" VC_SYSFS_ROOT="$VC_SYSFS_ROOT" \
    "$MODPATH/bin/vc" caps >/dev/null 2>&1 || \
    ui_print "- VoltClamp: capability probe deferred to first boot"
fi

ui_print "- VoltClamp: install complete"
