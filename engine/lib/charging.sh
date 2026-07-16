#!/system/bin/sh
# shellcheck shell=sh
# =============================================================================
# engine/lib/charging.sh — WS2 Engine A : charging action handlers
# Sourced by engine/dispatch.sh AFTER engine/lib/common.sh (WS1).
# Charging sysfs is VERY fragmented across vendors — every node is probed;
# absent nodes are reported as unsupported (code 44), never assumed.
# Every write goes through write_node (allowlist-guarded, DRYRUN-aware). No eval.
#
# ACTIONS (param key : validator : bounds)
#   charging.status        (none) -> {supported,level,charging,limitSupported,limit,
#                                      fastchargeSupported,fastcharge,+currentMax/voltageMax}
#   charging.set_limit     limit  : validate_int_range(0..100); HARD clamp to [0,limitMax]
#   charging.set_fastcharge enable: validate_bool; EXTREME when enable=1 (require_extreme)
#   charging.reset         (none) : restore stock (remove charge limit, drop fast-charge override,
#                                    re-enable charging)
#
# Units (probed, vendor-dependent): current in uA (constant_charge_current_max /
# input_current_limit), voltage in uV (voltage_max). Reported + labeled in status.
# C6 hard bounds: charge-limit clamped to [0,limitMax]; NO raw current/voltage is ever
# written by these actions (fast-charge is a bounded 0/1 toggle), so no unbounded
# charge-current/voltage write is possible from this module.
# =============================================================================

BATT="/sys/class/power_supply/battery"
FASTCHG="/sys/kernel/fast_charge/force_fast_charge"
_real() { printf '%s' "${SYSFS_ROOT:-}$1"; }   # canonical -> on-disk (for [ -e ] probes)

# Least-privilege: register ONLY the nodes these handlers actually read/write.
allow_node charging \
  "/sys/class/power_supply/battery/capacity" \
  "/sys/class/power_supply/battery/status" \
  "/sys/class/power_supply/battery/charge_control_limit" \
  "/sys/class/power_supply/battery/charge_control_limit_max" \
  "/sys/class/power_supply/battery/charging_enabled" \
  "/sys/class/power_supply/battery/battery_charging_enabled" \
  "/sys/class/power_supply/battery/constant_charge_current_max" \
  "/sys/class/power_supply/battery/voltage_max" \
  "/sys/class/power_supply/battery/allow_hvdcp3" \
  "/sys/kernel/fast_charge/force_fast_charge"

# --- helpers ------------------------------------------------------------------
_vc_esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
_vc_dry() { dryrun && printf 'true' || printf 'false'; }
_wr_flag() { dryrun && printf 'false' || printf 'true'; }
_num_or() { case "$1" in ''|*[!0-9-]*) printf '%s' "$2" ;; *) printf '%s' "$1" ;; esac; }

# the fast-charge node present on this device (empty if none)
_fastchg_node() {
  [ -e "$(_real "$FASTCHG")" ] && { printf '%s' "$FASTCHG"; return 0; }
  [ -e "$(_real "$BATT/allow_hvdcp3")" ] && { printf '%s' "$BATT/allow_hvdcp3"; return 0; }
  return 1
}
_clamp() {
  if [ "$1" -lt "$2" ]; then printf '%s' "$2"
  elif [ "$1" -gt "$3" ]; then printf '%s' "$3"
  else printf '%s' "$1"; fi
}

# write one node with read-back verify; return 0 ok / 44 absent / 45 mismatch / other rc
_try_write() {
  _p=$1; _v=$2
  node_exists "$_p" || return 44
  _old=$(read_node "$_p")
  if dryrun; then log info "DRYRUN charging write $_v -> $_p was=$_old"; return 0; fi
  write_node "$_p" "$_v"; _rc=$?
  [ "$_rc" = 0 ] || return "$_rc"
  _new=$(read_node "$_p")
  if [ "$_new" != "$_v" ]; then write_node "$_p" "$_old" 2>/dev/null || log warn "charging revert failed"; return 45; fi
  return 0
}
_apply_or_reply() {
  _try_write "$1" "$2"; _rc=$?
  [ "$_rc" = 0 ] && return 0
  [ "$_rc" = 44 ] && reply true 44 '{"supported":false,"skipped":true}' null
  reply false "$_rc" '{}' "charging write failed"
}

# =============================================================================
# Handlers
# =============================================================================

act_charging_status() {
  [ -d "$(_real "$BATT")" ] || reply true 44 '{"supported":false,"skipped":true,"reason":"no battery power_supply"}' null
  _level=$(_num_or "$(read_node "$BATT/capacity")" 0)
  _statraw=$(read_node "$BATT/status")
  case "$_statraw" in Charging|Full) _chg=true ;; *) _chg=false ;; esac

  if [ -e "$(_real "$BATT/charge_control_limit")" ]; then
    _limsup=true; _limit=$(_num_or "$(read_node "$BATT/charge_control_limit")" 0)
  else
    _limsup=false; _limit=0
  fi

  _fcnode=$(_fastchg_node)
  if [ -n "$_fcnode" ]; then
    _fcsup=true
    case "$(read_node "$_fcnode")" in 1|true|Y|y) _fc=true ;; *) _fc=false ;; esac
  else
    _fcsup=false; _fc=false
  fi

  _cmax=$(read_node "$BATT/constant_charge_current_max"); _cmax=$(_num_or "$_cmax" -1)
  _vmax=$(read_node "$BATT/voltage_max"); _vmax=$(_num_or "$_vmax" -1)
  [ "$_cmax" = -1 ] && _cmaxj=null || _cmaxj=$_cmax
  [ "$_vmax" = -1 ] && _vmaxj=null || _vmaxj=$_vmax

  reply true 0 "{\"supported\":true,\"level\":$_level,\"charging\":$_chg,\"limitSupported\":$_limsup,\"limit\":$_limit,\"fastchargeSupported\":$_fcsup,\"fastcharge\":$_fc,\"currentMax\":$_cmaxj,\"currentUnit\":\"uA\",\"voltageMax\":$_vmaxj,\"voltageUnit\":\"uV\",\"statusRaw\":\"$(_vc_esc "$_statraw")\"}" null
}

act_charging_set_limit() {
  _limit=$(arg limit)
  validate_int_range "$_limit" 0 100 limit || reply false 42 '{}' "limit out of range (0-100)"
  [ -e "$(_real "$BATT/charge_control_limit")" ] || reply true 44 '{"supported":false,"skipped":true,"reason":"charge_control_limit absent"}' null
  # HARD bound: never exceed the driver's advertised max control level.
  _cap=$(_num_or "$(read_node "$BATT/charge_control_limit_max")" 100)
  _val=$(_clamp "$_limit" 0 "$_cap")
  _apply_or_reply "$BATT/charge_control_limit" "$_val"
  reply true 0 "{\"applied\":$(_wr_flag),\"value\":$_val,\"requested\":$_limit,\"unit\":\"percent\",\"dryrun\":$(_vc_dry),\"verified\":$(_wr_flag)}" null
}

act_charging_set_fastcharge() {
  _enable=$(arg enable)
  validate_bool "$_enable" enable || reply false 42 '{}' "invalid enable flag"
  case "$_enable" in 1|true) _val=1 ;; *) _val=0 ;; esac
  # Forcing fast charge is an EXTREME action (heat/degradation); disabling is safe.
  [ "$_val" = 1 ] && require_extreme
  _fcnode=$(_fastchg_node)
  [ -n "$_fcnode" ] || reply true 44 '{"supported":false,"skipped":true,"reason":"no fast-charge node"}' null
  _apply_or_reply "$_fcnode" "$_val"
  reply true 0 "{\"applied\":$(_wr_flag),\"value\":$([ "$_val" = 1 ] && echo true || echo false),\"dryrun\":$(_vc_dry),\"verified\":$(_wr_flag)}" null
}

act_charging_reset() {
  [ -d "$(_real "$BATT")" ] || reply true 44 '{"supported":false,"skipped":true,"reason":"no battery power_supply"}' null
  _n=0
  _reset_one() { # <path> <value> <label>
    [ -e "$(_real "$1")" ] || return 0
    if _try_write "$1" "$2"; then _n=$((_n + 1)); else log warn "reset: $3"; fi
  }
  # 1) remove charge ceiling -> restore to driver max (unlimited)
  if [ -e "$(_real "$BATT/charge_control_limit")" ]; then
    _cap=$(_num_or "$(read_node "$BATT/charge_control_limit_max")" 100)
    _reset_one "$BATT/charge_control_limit" "$_cap" charge_control_limit
  fi
  # 2) drop forced fast-charge override (0 = let driver decide = stock)
  _fcnode=$(_fastchg_node)
  [ -n "$_fcnode" ] && _reset_one "$_fcnode" 0 fastcharge
  # 3) ensure charging is enabled again
  _reset_one "$BATT/charging_enabled" 1 charging_enabled
  _reset_one "$BATT/battery_charging_enabled" 1 battery_charging_enabled
  reply true 0 "{\"applied\":$(_wr_flag),\"reset\":true,\"nodes\":$_n,\"dryrun\":$(_vc_dry)}" null
}
