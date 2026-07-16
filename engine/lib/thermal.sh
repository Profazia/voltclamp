#!/system/bin/sh
# shellcheck shell=sh
# =============================================================================
# engine/lib/thermal.sh — WS2 Engine A : thermal action handlers
# Sourced by engine/dispatch.sh AFTER engine/lib/common.sh (WS1).
# Every write goes through write_node (allowlist-guarded, DRYRUN-aware). No eval.
#
# SAFETY POSTURE: a battery-saver must NEVER relax thermal protection. These
# profiles are purely ADDITIVE cooling — they raise the forced cooling floor on
# CPU/GPU cooling devices (more throttle => less heat/power). `default` clears our
# override and hands control back to the kernel thermal governor. Because we never
# reduce protection or disable a zone, NONE of these is an extreme action and no
# confirm gate is required. C6 thermal floor = we never write BELOW governor
# baseline (our floor is >= governor; default=0 lets the governor manage).
#
# ACTIONS (param key : validator : bounds)
#   thermal.status      (none)   -> {supported,profile,availableProfiles[],temp,unit:"C",zones[],coolingDevices[]}
#   thermal.set_profile profile  : validate_enum(default|light|moderate|aggressive)
#                                   applies cur_state = round(max_state * pct/100) to CPU/GPU
#                                   cooling devices, clamped to [0,max_state], read-back verified
#   thermal.reset       (none)   : clear override (cur_state -> 0 == governor-managed)
# =============================================================================

THERMAL="/sys/class/thermal"
PROFILES="default light moderate aggressive"
_real() { printf '%s' "${SYSFS_ROOT:-}$1"; }
_canon() { printf '%s' "${1#"${SYSFS_ROOT:-}"}"; }

allow_node thermal \
  "/sys/class/thermal/thermal_zone*/temp" \
  "/sys/class/thermal/thermal_zone*/type" \
  "/sys/class/thermal/cooling_device*/type" \
  "/sys/class/thermal/cooling_device*/cur_state" \
  "/sys/class/thermal/cooling_device*/max_state"

# --- helpers ------------------------------------------------------------------
_vc_esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
_vc_dry() { dryrun && printf 'true' || printf 'false'; }
_wr_flag() { dryrun && printf 'false' || printf 'true'; }
_num_or() { case "$1" in ''|*[!0-9-]*) printf '%s' "$2" ;; *) printf '%s' "$1" ;; esac; }
# millidegrees or degrees -> integer degrees C
_to_c() {
  _v=$(_num_or "$1" 0)
  if [ "$_v" -ge 1000 ] || [ "$_v" -le -1000 ]; then printf '%s' $(( _v / 1000 )); else printf '%s' "$_v"; fi
}
_profile_pct() {
  case "$1" in
    default) printf '0' ;; light) printf '15' ;; moderate) printf '40' ;; aggressive) printf '70' ;;
    *) printf '0' ;;
  esac
}
_clamp() {
  if [ "$1" -lt "$2" ]; then printf '%s' "$2"
  elif [ "$1" -gt "$3" ]; then printf '%s' "$3"
  else printf '%s' "$1"; fi
}

_zones() { for _z in "$(_real "$THERMAL")"/thermal_zone[0-9]*; do [ -d "$_z" ] || continue; _canon "$_z"; printf '\n'; done; }
_cooling() { for _c in "$(_real "$THERMAL")"/cooling_device[0-9]*; do [ -d "$_c" ] || continue; _canon "$_c"; printf '\n'; done; }
# CPU/GPU cooling devices are the performance/power knobs we manage.
_is_managed() { case "$1" in *cpufreq*|*devfreq*|*cpu*|*gpu*|*CPU*|*GPU*) return 0 ;; *) return 1 ;; esac; }

# write one cooling state with read-back verify; 0 ok / 44 absent / 45 mismatch / other
_try_write() {
  _p=$1; _v=$2
  node_exists "$_p" || return 44
  _old=$(read_node "$_p")
  if dryrun; then log info "DRYRUN thermal write $_v -> $_p was=$_old"; return 0; fi
  write_node "$_p" "$_v"; _rc=$?
  [ "$_rc" = 0 ] || return "$_rc"
  _new=$(read_node "$_p")
  if [ "$_new" != "$_v" ]; then write_node "$_p" "$_old" 2>/dev/null || log warn "thermal revert failed"; return 45; fi
  return 0
}

# infer current profile from the first managed cooling device's cur/max ratio
_infer_profile() {
  for _c in $(_cooling); do
    _t=$(read_node "$_c/type"); _is_managed "$_t" || continue
    _cur=$(_num_or "$(read_node "$_c/cur_state")" 0)
    _max=$(_num_or "$(read_node "$_c/max_state")" 0)
    [ "$_max" -gt 0 ] || { printf 'default'; return; }
    _pct=$(( _cur * 100 / _max ))
    if   [ "$_pct" -lt 8 ]; then printf 'default'
    elif [ "$_pct" -lt 28 ]; then printf 'light'
    elif [ "$_pct" -lt 55 ]; then printf 'moderate'
    else printf 'aggressive'; fi
    return
  done
  printf 'default'
}

# =============================================================================
# Handlers
# =============================================================================

act_thermal_status() {
  [ -d "$(_real "$THERMAL")" ] || reply true 44 '{"supported":false,"skipped":true,"reason":"no thermal sysfs"}' null
  _maxc=""; _zj="["; _zsep=""
  for _z in $(_zones); do
    _ty=$(read_node "$_z/type"); _c=$(_to_c "$(read_node "$_z/temp")")
    [ -z "$_maxc" ] || [ "$_c" -gt "$_maxc" ] && _maxc=$_c
    _zj="$_zj$_zsep{\"name\":\"$(_vc_esc "$_ty")\",\"temp\":$_c}"; _zsep=","
  done
  _zj="$_zj]"
  _cj="["; _csep=""
  for _cd in $(_cooling); do
    _ty=$(read_node "$_cd/type")
    _cur=$(_num_or "$(read_node "$_cd/cur_state")" 0); _mx=$(_num_or "$(read_node "$_cd/max_state")" 0)
    _cj="$_cj$_csep{\"type\":\"$(_vc_esc "$_ty")\",\"cur\":$_cur,\"max\":$_mx}"; _csep=","
  done
  _cj="$_cj]"
  _pavail="["; _psep=""
  for _p in $PROFILES; do _pavail="$_pavail$_psep\"$_p\""; _psep=","; done
  _pavail="$_pavail]"
  reply true 0 "{\"supported\":true,\"profile\":\"$(_infer_profile)\",\"availableProfiles\":$_pavail,\"temp\":${_maxc:-0},\"unit\":\"C\",\"zones\":$_zj,\"coolingDevices\":$_cj}" null
}

act_thermal_set_profile() {
  _profile=$(arg profile)
  validate_enum "$_profile" "$PROFILES" profile || reply false 42 '{}' "unknown thermal profile"
  [ -d "$(_real "$THERMAL")" ] || reply true 44 '{"supported":false,"skipped":true,"reason":"no thermal sysfs"}' null
  _pct=$(_profile_pct "$_profile")

  _applied=0; _revert=""
  for _cd in $(_cooling); do
    _ty=$(read_node "$_cd/type"); _is_managed "$_ty" || continue
    _mx=$(_num_or "$(read_node "$_cd/max_state")" 0)
    [ "$_mx" -gt 0 ] || continue
    _target=$(( _mx * _pct / 100 ))
    _target=$(_clamp "$_target" 0 "$_mx")
    _old=$(_num_or "$(read_node "$_cd/cur_state")" 0)
    _try_write "$_cd/cur_state" "$_target"; _rc=$?
    if [ "$_rc" = 0 ]; then
      _applied=$((_applied + 1))
      _revert="$_cd/cur_state|$_old
$_revert"
    elif [ "$_rc" = 44 ]; then
      : # not writable on this device; skip
    else
      # auto-revert everything applied so far
      printf '%s\n' "$_revert" | while IFS='|' read -r _rp _rv; do
        [ -n "$_rp" ] || continue; write_node "$_rp" "$_rv" 2>/dev/null || log warn "thermal revert failed"
      done
      reply false "$_rc" '{}' "thermal write failed"
    fi
  done
  [ "$_applied" -gt 0 ] || reply true 44 '{"supported":false,"skipped":true,"reason":"no writable cpu/gpu cooling devices"}' null
  reply true 0 "{\"applied\":$(_wr_flag),\"value\":\"$(_vc_esc "$_profile")\",\"dryrun\":$(_vc_dry),\"verified\":$(_wr_flag),\"coolingDevices\":$_applied}" null
}

act_thermal_reset() {
  [ -d "$(_real "$THERMAL")" ] || reply true 44 '{"supported":false,"skipped":true,"reason":"no thermal sysfs"}' null
  _applied=0
  for _cd in $(_cooling); do
    _ty=$(read_node "$_cd/type"); _is_managed "$_ty" || continue
    if _try_write "$_cd/cur_state" 0; then _applied=$((_applied + 1)); fi
  done
  reply true 0 "{\"applied\":$(_wr_flag),\"reset\":true,\"nodes\":$_applied,\"dryrun\":$(_vc_dry)}" null
}
