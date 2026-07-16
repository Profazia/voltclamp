# shellcheck shell=sh
# VoltClamp — domains/charge.sh  (M8 / THREAT-MODEL §3.2)
#
# Sourced by `vc` after lib/. FUNCTION DEFINITIONS ONLY — no top-level side
# effects. THE most dangerous domain: a wrong write here can drain a plugged-in
# phone, over-charge, or damage the cell.
#
# Exposes:
#   domain_get_charge                -> bare data fragment + return 0
#   domain_set_charge <key> <value>  -> self-emits json_ok/json_err
#   domain_panic_reset_charge        -> clear bypass, re-enable charging
#   (charge-bypass watchdog enforcement lives in thermal.sh's domain_watchdog_tick
#    via _charge_watchdog_revert, which this file provides.)
#
# INVARIANTS enforced HERE (not the UI, B4):
#   * charge.limit HARD bounds [40,100] — reject outside; then clamp to node max.
#   * Vendor node detection mandatory — never write a foreign vendor's node.
#     Feature disabled if no known node present.
#   * charge.bypass is GUARDED: battery-fault preflight, explicit opt-in each
#     time, watchdog auto-revert, OFF by default, never auto-applied at boot,
#     loud warning surfaced.
#   * POLARITY: bypass maps to DIFFERENT raw values per node — charging_enabled
#     /battery_charging_enabled are INVERTED (0 = charging OFF = bypass ON);
#     input_suspend/op_disable_charge/batt_slate_mode are DIRECT (1 = bypass ON).
#     Getting this backwards silently disables charging — handled explicitly.
#   * NEVER write charge nodes when battery temp is high or health reports a
#     fault (preflight → battery_fault).

# --- tunables (env-overridable; read at call time, no top-level state) ------
_charge_temp_abort_decic() { echo "${VC_CHARGE_TEMP_ABORT_DECIC:-450}"; }  # 45.0 C
_charge_bypass_ttl()       { echo "${VC_BYPASS_TTL:-3600}"; }              # 1h auto-revert
_charge_wd_dir()           { echo "$VC_STATEDIR/watchdog.d"; }

_charge_is_uint() {
  case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}

# List power_supply entries (battery, bms, main, usb, ...). Absolute paths.
# `|| true` so a missing dir (find rc!=0) never aborts vc under `set -e`.
_charge_ps_dirs() {
  find "$VC_SYSFS_ROOT/class/power_supply" -maxdepth 1 -mindepth 1 2>/dev/null || true
}

# Print the first EXISTING node path for a charge sub-feature, else return 1.
# The candidate lists are the ONLY charge nodes we will ever write (B3/S7); they
# mirror BE_1's caps probe + write allowlist.
_charge_node() {
  case "$1" in
    limit)     _cands='charge_control_limit charge_stop_level charge_stop_threshold' ;;
    limit_max) _cands='charge_control_limit_max' ;;
    bypass)    _cands='input_suspend charging_enabled battery_charging_enabled op_disable_charge batt_slate_mode' ;;
    current)   _cands='constant_charge_current_max input_current_limit' ;;
    *) return 1 ;;
  esac
  _psd=$(_charge_ps_dirs)
  for _sup in $_psd; do
    for _c in $_cands; do
      if [ -f "$_sup/$_c" ]; then
        printf '%s\n' "$_sup/$_c"
        return 0
      fi
    done
  done
  return 1
}

# direct: 1 = bypass ON.   inverted: 0 = bypass ON (node reports charging-enabled).
_charge_bypass_polarity() {
  case "$1" in
    charging_enabled|battery_charging_enabled) echo inverted ;;
    *) echo direct ;;
  esac
}

# Map a logical bypass state (1=on/0=off) to the raw value for this node basename.
_charge_bypass_raw() {
  _base=$1; _logical=$2
  if [ "$(_charge_bypass_polarity "$_base")" = inverted ]; then
    [ "$_logical" = 1 ] && echo 0 || echo 1
  else
    [ "$_logical" = 1 ] && echo 1 || echo 0
  fi
}

# Given the raw node value, is bypass currently ACTIVE (charging stopped)?
_charge_bypass_active_from_raw() {
  _base=$1; _raw=$2
  if [ "$(_charge_bypass_polarity "$_base")" = inverted ]; then
    [ "$_raw" = 0 ] && echo 1 || echo 0
  else
    [ "$_raw" = 1 ] && echo 1 || echo 0
  fi
}

# Abort any charge write if the pack is hot or health reports a fault (§3.2).
_charge_preflight() {
  _t=$(read_node battery.temp 2>/dev/null || echo '')
  if _charge_is_uint "$_t" && [ "$_t" -ge "$(_charge_temp_abort_decic)" ]; then
    json_err 75 battery_fault "battery temperature too high for a charge write (${_t} deci-C)"
  fi
  _h=$(read_node battery.health 2>/dev/null || echo '')
  case "$_h" in
    Good|Unknown|Warm|Cool|'') : ;;
    *) json_err 75 battery_fault "battery health fault: $_h" ;;
  esac
}

# ---------------------------------------------------------------------------
# SET
# ---------------------------------------------------------------------------

domain_set_charge() {
  _key=$1
  _val=$2
  case "$_key" in
    charge.limit)  _charge_set_limit "$_val" ;;
    charge.bypass) _charge_set_bypass "$_val" ;;
    *) json_err 22 bad_arg "unknown charge key" ;;
  esac
}

_charge_set_limit() {
  _req=$1
  validate uint "$_req" || json_err 22 bad_arg "charge.limit must be an unsigned integer percent"
  caps_has charge_limit || json_err 95 unsupported "charge limit not supported on this device"
  # HARD bounds — reject outside [40,100] (B4/§3.2), not overridable.
  [ "$_req" -ge 40 ]  || json_err 34 out_of_range "charge limit below 40% is not allowed"
  [ "$_req" -le 100 ] || json_err 34 out_of_range "charge limit above 100% is invalid"

  _charge_preflight

  _node=$(_charge_node limit) || json_err 95 unsupported "no supported charge-limit node present"
  _final=$_req
  # Clamp DOWN to the node's own advertised max, if it exposes one.
  _maxn=$(_charge_node limit_max || echo '')
  if [ -n "$_maxn" ]; then
    _nm=$(read_node "$_maxn" 2>/dev/null || echo '')
    if _charge_is_uint "$_nm" && [ "$_nm" -ge 40 ] && [ "$_req" -gt "$_nm" ]; then
      _final=$_nm
    fi
  fi

  _old=$(read_node "$_node" 2>/dev/null || echo '')
  write_node "$_node" "$_final" || json_err 70 internal "failed to write charge limit"
  log_write "charge.limit" "$_old" "$_final"
  json_ok "$(printf '{"key":"charge.limit","value":%s,"applied":true}' "$_final")"
}

_charge_set_bypass() {
  _val=$1
  validate bool "$_val" || json_err 22 bad_arg "charge.bypass must be 0 or 1"
  caps_has charge_bypass || json_err 95 unsupported "charge bypass not supported on this device"
  _node=$(_charge_node bypass) || json_err 95 unsupported "no supported charge-bypass node present"
  _base=${_node##*/}

  if [ "$_val" = 1 ]; then
    # ENABLING bypass — guarded. Battery-fault preflight FIRST.
    _charge_preflight
    _raw=$(_charge_bypass_raw "$_base" 1)
    _old=$(read_node "$_node" 2>/dev/null || echo '')
    write_node "$_node" "$_raw" || json_err 70 internal "failed to enable charge bypass"
    log_write "charge.bypass" "$_old" "$_raw"
    _charge_arm_bypass_watchdog "$_node" "$_base"
    _ttl=$(_charge_bypass_ttl)
    _dl=$(( $(date +%s 2>/dev/null || echo 0) + _ttl ))
    json_ok "$(printf '{"key":"charge.bypass","value":1,"active":true,"deadlineEpoch":%s,"watchdogSec":%s,"warning":"Charge bypass halts battery charging while plugged in; it auto-reverts on the watchdog and is never re-applied at boot."}' "$_dl" "$_ttl")"
  else
    _raw=$(_charge_bypass_raw "$_base" 0)
    _old=$(read_node "$_node" 2>/dev/null || echo '')
    write_node "$_node" "$_raw" || json_err 70 internal "failed to disable charge bypass"
    log_write "charge.bypass" "$_old" "$_raw"
    _charge_disarm_bypass_watchdog
    json_ok '{"key":"charge.bypass","value":0,"active":false,"applied":true}'
  fi
}

# --- watchdog descriptor (line-based; parsed without eval/jq) ---------------
_charge_arm_bypass_watchdog() {
  _node=$1; _base=$2
  _wd=$(_charge_wd_dir)
  mkdir -p "$_wd" 2>/dev/null || true
  chmod 0700 "$_wd" 2>/dev/null || true
  _now=$(date +%s 2>/dev/null || echo 0)
  _dl=$(( _now + $(_charge_bypass_ttl) ))
  {
    echo "type charge-bypass"
    echo "node $_node"
    echo "basename $_base"
    echo "deadline $_dl"
  } > "$_wd/charge-bypass" 2>/dev/null || true
  chmod 0600 "$_wd/charge-bypass" 2>/dev/null || true
}

_charge_disarm_bypass_watchdog() {
  rm -f "$(_charge_wd_dir)/charge-bypass" 2>/dev/null || true
}

# Force bypass OFF (called by the watchdog tick on deadline, and by panic-reset).
# Re-enables charging via the correct polarity for the live node. Best-effort.
_charge_watchdog_revert() {
  _node=$(_charge_node bypass || echo '')
  [ -n "$_node" ] || { _charge_disarm_bypass_watchdog; return 0; }
  _base=${_node##*/}
  _raw=$(_charge_bypass_raw "$_base" 0)
  _old=$(read_node "$_node" 2>/dev/null || echo '')
  if write_node "$_node" "$_raw"; then
    log_write "charge.bypass" "$_old" "$_raw"
    log_event "watchdog" "charge-bypass auto-reverted (charging re-enabled)"
  fi
  _charge_disarm_bypass_watchdog
  return 0
}

# ---------------------------------------------------------------------------
# GET (bare fragment + return 0)
# ---------------------------------------------------------------------------

domain_get_charge() {
  _has_any=0
  caps_has charge_limit  && _has_any=1
  caps_has charge_bypass && _has_any=1
  caps_has charge_current && _has_any=1
  if [ "$_has_any" -eq 0 ]; then
    printf '%s\n' '{"supported":false}'
    return 0
  fi

  # limit sub-object
  if caps_has charge_limit; then
    _ln=$(_charge_node limit || echo '')
    _pct=$(read_node "$_ln" 2>/dev/null || echo 0)
    _charge_is_uint "$_pct" || _pct=0
    _limit=$(printf '{"supported":true,"percent":%s,"min":40,"max":100}' "$_pct")
  else
    _limit='{"supported":false}'
  fi

  # bypass sub-object
  if caps_has charge_bypass; then
    _bn=$(_charge_node bypass || echo '')
    _bb=${_bn##*/}
    _braw=$(read_node "$_bn" 2>/dev/null || echo '')
    if _charge_is_uint "$_braw"; then
      _active=$(_charge_bypass_active_from_raw "$_bb" "$_braw")
    else
      _active=0
    fi
    [ "$_active" = 1 ] && _abool=true || _abool=false
    _dl=0; _wsec=0
    _wf="$(_charge_wd_dir)/charge-bypass"
    if [ -f "$_wf" ]; then
      _dl=$(_charge_wd_field "$_wf" deadline)
      _charge_is_uint "$_dl" || _dl=0
      _now=$(date +%s 2>/dev/null || echo 0)
      if [ "$_dl" -gt "$_now" ]; then _wsec=$((_dl - _now)); else _wsec=0; fi
    fi
    _bypass=$(printf '{"supported":true,"active":%s,"deadlineEpoch":%s,"watchdogSec":%s,"reason":"off-by-default; explicit opt-in each time; auto-reverts on watchdog; never applied at boot"}' "$_abool" "$_dl" "$_wsec")
  else
    _bypass='{"supported":false}'
  fi

  # current sub-object (read-only informational; not a settable key)
  if caps_has charge_current; then
    _cn=$(_charge_node current || echo '')
    _ua=$(read_node "$_cn" 2>/dev/null || echo 0)
    _charge_is_uint "$_ua" || _ua=0
    _current=$(printf '{"supported":true,"microAmp":%s}' "$_ua")
  else
    _current='{"supported":false}'
  fi

  # battery sub-object (temp is DECI-C per kernel convention; UI divides by 10)
  _bt=$(read_node battery.temp 2>/dev/null || echo 0)
  _bc=$(read_node battery.capacity 2>/dev/null || echo 0)
  _bs=$(read_node battery.status 2>/dev/null || echo '')
  _bh=$(read_node battery.health 2>/dev/null || echo '')
  _charge_is_uint "$_bt" || _bt=0
  _charge_is_uint "$_bc" || _bc=0
  _battery=$(printf '{"tempDeciC":%s,"capacity":%s,"status":%s,"health":%s}' \
    "$_bt" "$_bc" "$(json_str "$_bs")" "$(json_str "$_bh")")

  printf '{"supported":true,"limit":%s,"bypass":%s,"current":%s,"battery":%s}\n' \
    "$_limit" "$_bypass" "$_current" "$_battery"
  return 0
}

# Read a single field value from a line-based watchdog descriptor. Safe parse.
_charge_wd_field() {
  _f=$1; _k=$2
  while IFS=' ' read -r _fk _fv; do
    if [ "$_fk" = "$_k" ]; then
      printf '%s' "$_fv"
      return 0
    fi
  done < "$_f"
  printf '%s' ''
}

# ---------------------------------------------------------------------------
# Panic-reset hook: clear bypass + re-enable charging. Called after the sysfs
# stock pass; belt-and-suspenders so charging is NEVER left disabled.
# ---------------------------------------------------------------------------
domain_panic_reset_charge() {
  _charge_disarm_bypass_watchdog
  _node=$(_charge_node bypass || echo '')
  if [ -n "$_node" ]; then
    _base=${_node##*/}
    _raw=$(_charge_bypass_raw "$_base" 0)
    _old=$(read_node "$_node" 2>/dev/null || echo '')
    if write_node "$_node" "$_raw"; then
      log_write "charge.bypass" "$_old" "$_raw"
    fi
  fi
  return 0
}
