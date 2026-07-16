#!/system/bin/sh
# shellcheck shell=sh
# =============================================================================
# engine/lib/cpu.sh  — WS2 Engine A : CPU action handlers
# Sourced by engine/dispatch.sh AFTER engine/lib/common.sh (WS1).
# Every write goes through write_node (allowlist-guarded, DRYRUN-aware). No eval.
#
# Path model: handlers pass CANONICAL /sys paths to common.sh (read_node/
# write_node/node_exists), which prepend $SYSFS_ROOT internally. Directory
# discovery (globbing) is done on ${SYSFS_ROOT}${canonical} and stripped back to
# canonical before any node call. $SYSFS_ROOT is empty in production (real /sys)
# and points at a fixture tree under test. It is NEVER user-supplied.
#
# Supports BOTH cpufreq layouts:
#   modern  /sys/devices/system/cpu/cpufreq/policyN/...   (preferred)
#   legacy  /sys/devices/system/cpu/cpuN/cpufreq/...
# Core hotplug is always /sys/devices/system/cpu/cpuN/online.
#
# ACTIONS (param key : validator : bounds)
#   cpu.get_governors  (none)   -> {supported,governors[],current,policies[]}
#   cpu.set_governor   governor : validate_token + validate_enum(scaling_available_governors)
#   cpu.get_freqs      (none)   -> {supported,available[],unit:"kHz",curMax,curMin,policies[]}
#   cpu.set_max_freq   freq : validate_int_range(global cpuinfo_min..max kHz); per-policy clamp+snap
#   cpu.set_min_freq   freq : validate_int_range(global cpuinfo_min..max kHz); per-policy clamp+snap
#   cpu.get_cores      (none)   -> {supported,cores[{id,online,canOffline}],onlineCores,totalCores}
#   cpu.set_core       core : validate_int_range(0..maxcore); online : validate_bool
#                             HARD: cpu0 never offlined; keep >=1 online core
#   cpu.status         (none)   -> {supported,governor,maxFreq,minFreq,unit:"kHz",onlineCores,totalCores,policies[]}
#
# C6 per node: probe -> read-current -> clamp/snap -> write -> read-back verify
# -> auto-revert on mismatch (code 45). DRYRUN skips write+verify, reports intent.
# =============================================================================

CPU_ROOT="/sys/devices/system/cpu"
CPUFREQ_ROOT="/sys/devices/system/cpu/cpufreq"

allow_node cpu \
  "/sys/devices/system/cpu/cpufreq/policy*/scaling_governor" \
  "/sys/devices/system/cpu/cpufreq/policy*/scaling_available_governors" \
  "/sys/devices/system/cpu/cpufreq/policy*/scaling_available_frequencies" \
  "/sys/devices/system/cpu/cpufreq/policy*/scaling_max_freq" \
  "/sys/devices/system/cpu/cpufreq/policy*/scaling_min_freq" \
  "/sys/devices/system/cpu/cpufreq/policy*/scaling_cur_freq" \
  "/sys/devices/system/cpu/cpufreq/policy*/cpuinfo_min_freq" \
  "/sys/devices/system/cpu/cpufreq/policy*/cpuinfo_max_freq" \
  "/sys/devices/system/cpu/cpufreq/policy*/related_cpus" \
  "/sys/devices/system/cpu/cpu*/cpufreq/scaling_governor" \
  "/sys/devices/system/cpu/cpu*/cpufreq/scaling_available_governors" \
  "/sys/devices/system/cpu/cpu*/cpufreq/scaling_available_frequencies" \
  "/sys/devices/system/cpu/cpu*/cpufreq/scaling_max_freq" \
  "/sys/devices/system/cpu/cpu*/cpufreq/scaling_min_freq" \
  "/sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq" \
  "/sys/devices/system/cpu/cpu*/cpufreq/cpuinfo_min_freq" \
  "/sys/devices/system/cpu/cpu*/cpufreq/cpuinfo_max_freq" \
  "/sys/devices/system/cpu/cpu*/cpufreq/related_cpus" \
  "/sys/devices/system/cpu/cpu*/online"

# --- tiny JSON helpers --------------------------------------------------------
_vc_esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
_vc_arr() {
  _out=""
  for _t in $1; do
    _e=$(_vc_esc "$_t")
    if [ -z "$_out" ]; then _out="\"$_e\""; else _out="$_out,\"$_e\""; fi
  done
  printf '[%s]' "$_out"
}
_vc_bool() { [ "$1" = 1 ] && printf 'true' || printf 'false'; }
_vc_dry() { dryrun && printf 'true' || printf 'false'; }
_wr_flag() { dryrun && printf 'false' || printf 'true'; }

# --- path helpers -------------------------------------------------------------
_real() { printf '%s' "${SYSFS_ROOT:-}$1"; }         # canonical -> on-disk
_canon() { printf '%s' "${1#"${SYSFS_ROOT:-}"}"; }   # on-disk -> canonical

# --- topology discovery (echoes CANONICAL policy dirs) ------------------------
_cpu_policies() {
  _found=0
  for _d in "$(_real "$CPUFREQ_ROOT")"/policy[0-9]*; do
    [ -d "$_d" ] || continue
    _canon "$_d"; printf '\n'; _found=1
  done
  [ "$_found" = 1 ] && return 0
  for _d in "$(_real "$CPU_ROOT")"/cpu[0-9]*/cpufreq; do
    [ -d "$_d" ] || continue
    _canon "$_d"; printf '\n'
  done
}
_cpu_all() {   # CANONICAL cpuN dirs (present cores)
  for _d in "$(_real "$CPU_ROOT")"/cpu[0-9]*; do
    [ -d "$_d" ] || continue
    _canon "$_d"; printf '\n'
  done
}
_policy_id() {
  case "$1" in
    */policy[0-9]*) printf '%s' "${1##*/policy}" ;;
    */cpufreq) _b=${1%/cpufreq}; printf '%s' "${_b##*/cpu}" ;;
    *) printf '0' ;;
  esac
}
_core_num() { printf '%s' "${1##*/cpu}"; }
_core_online() {
  _on="$CPU_ROOT/cpu$1/online"
  if [ -e "$(_real "$_on")" ]; then read_node "$_on"; else printf '1'; fi
}
_online_count() {
  _c=0
  for _d in $(_cpu_all); do
    [ "$(_core_online "$(_core_num "$_d")")" = 1 ] && _c=$((_c + 1))
  done
  printf '%s' "$_c"
}
_total_cores() { _cpu_all | grep -c . ; }
_max_core() {
  _m=-1
  for _d in $(_cpu_all); do
    _n=$(_core_num "$_d")
    case "$_n" in ''|*[!0-9]*) continue ;; esac
    [ "$_n" -gt "$_m" ] && _m=$_n
  done
  printf '%s' "$_m"
}
_has_policies() { [ -n "$(_cpu_policies | head -n1)" ]; }
_first_policy() { _cpu_policies | head -n1; }

# aggregate cpuinfo bounds (kHz): min of mins, max of maxes
_cpu_bounds() {
  _gmin=""; _gmax=""
  for _p in $(_cpu_policies); do
    _mn=$(read_node "$_p/cpuinfo_min_freq"); _mx=$(read_node "$_p/cpuinfo_max_freq")
    case "$_mn" in ''|*[!0-9]*) _mn="" ;; esac
    case "$_mx" in ''|*[!0-9]*) _mx="" ;; esac
    [ -n "$_mn" ] && { [ -z "$_gmin" ] || [ "$_mn" -lt "$_gmin" ]; } && _gmin=$_mn
    [ -n "$_mx" ] && { [ -z "$_gmax" ] || [ "$_mx" -gt "$_gmax" ]; } && _gmax=$_mx
  done
  printf '%s %s' "${_gmin:-0}" "${_gmax:-0}"
}
# aggregate scaling window: min of scaling_min, max of scaling_max
_cpu_scaling_window() {
  _wmin=""; _wmax=""
  for _p in $(_cpu_policies); do
    _mn=$(read_node "$_p/scaling_min_freq"); _mx=$(read_node "$_p/scaling_max_freq")
    case "$_mn" in ''|*[!0-9]*) _mn="" ;; esac
    case "$_mx" in ''|*[!0-9]*) _mx="" ;; esac
    [ -n "$_mn" ] && { [ -z "$_wmin" ] || [ "$_mn" -lt "$_wmin" ]; } && _wmin=$_mn
    [ -n "$_mx" ] && { [ -z "$_wmax" ] || [ "$_mx" -gt "$_wmax" ]; } && _wmax=$_mx
  done
  printf '%s %s' "${_wmin:-0}" "${_wmax:-0}"
}
_union_freqs() {
  for _p in $(_cpu_policies); do read_node "$_p/scaling_available_frequencies"; printf ' '; done \
    | tr ' ' '\n' | grep -E '^[0-9]+$' | sort -n -u | tr '\n' ' '
}

_clamp() {
  if [ "$1" -lt "$2" ]; then printf '%s' "$2"
  elif [ "$1" -gt "$3" ]; then printf '%s' "$3"
  else printf '%s' "$1"; fi
}
_choose_freq() {   # mode target list...  (snap so read-back matches the kernel)
  _mode=$1; _t=$2; shift 2; _list=$*
  [ -n "$_list" ] || { printf '%s' "$_t"; return; }
  _best=""
  for _f in $_list; do
    case "$_f" in ''|*[!0-9]*) continue ;; esac
    if [ "$_mode" = max ]; then
      if [ "$_f" -le "$_t" ] && { [ -z "$_best" ] || [ "$_f" -gt "$_best" ]; }; then _best=$_f; fi
    else
      if [ "$_f" -ge "$_t" ] && { [ -z "$_best" ] || [ "$_f" -lt "$_best" ]; }; then _best=$_f; fi
    fi
  done
  if [ -z "$_best" ]; then
    for _f in $_list; do
      case "$_f" in ''|*[!0-9]*) continue ;; esac
      if [ -z "$_best" ]; then _best=$_f; continue; fi
      if [ "$_mode" = max ] && [ "$_f" -gt "$_best" ]; then _best=$_f; fi
      if [ "$_mode" = min ] && [ "$_f" -lt "$_best" ]; then _best=$_f; fi
    done
  fi
  [ -n "$_best" ] || _best=$_t
  printf '%s' "$_best"
}

# --- verified-write engine (C6) ----------------------------------------------
_reset_apply() { _APPLIED=0; _MISSING=0; _REVERT=""; _FAILCODE=0; _FAILMSG=""; }
_apply_node() {   # <path> <value> -> 0 ok / 1 fail
  _p=$1; _v=$2
  if ! node_exists "$_p"; then _MISSING=$((_MISSING + 1)); return 0; fi
  _old=$(read_node "$_p")
  if dryrun; then
    log info "DRYRUN cpu write target=$_p value=$_v was=$_old"
    _APPLIED=$((_APPLIED + 1)); return 0
  fi
  write_node "$_p" "$_v"; _rc=$?
  if [ "$_rc" != 0 ]; then
    if [ "$_rc" = 44 ]; then _MISSING=$((_MISSING + 1)); return 0; fi
    _FAILCODE=$_rc; _FAILMSG="write failed"; return 1
  fi
  _new=$(read_node "$_p")
  if [ "$_new" != "$_v" ]; then _FAILCODE=45; _FAILMSG="read-back mismatch"; return 1; fi
  _REVERT="$_p|$_old
$_REVERT"
  _APPLIED=$((_APPLIED + 1)); return 0
}
_revert_all() {
  [ -n "$_REVERT" ] || return 0
  printf '%s\n' "$_REVERT" | while IFS='|' read -r _rp _rv; do
    [ -n "$_rp" ] || continue
    write_node "$_rp" "$_rv" 2>/dev/null || log warn "cpu revert failed for a node"
  done
}

# =============================================================================
# Handlers
# =============================================================================

act_cpu_get_governors() {
  _has_policies || reply true 44 '{"supported":false,"skipped":true,"reason":"no cpufreq policies"}' null
  _fp=$(_first_policy)
  _avail=$(read_node "$_fp/scaling_available_governors")
  _cur=$(read_node "$_fp/scaling_governor")
  _pol="["; _sep=""
  for _p in $(_cpu_policies); do
    _id=$(_policy_id "$_p"); _g=$(read_node "$_p/scaling_governor")
    _pol="$_pol$_sep{\"policy\":$_id,\"governor\":\"$(_vc_esc "$_g")\"}"; _sep=","
  done
  _pol="$_pol]"
  reply true 0 "{\"supported\":true,\"governors\":$(_vc_arr "$_avail"),\"current\":\"$(_vc_esc "$_cur")\",\"policies\":$_pol}" null
}

act_cpu_set_governor() {
  _gov=$(arg governor)
  validate_token "$_gov" governor || reply false 42 '{}' "invalid governor"
  _has_policies || reply true 44 '{"supported":false,"skipped":true,"reason":"no cpufreq policies"}' null
  _avail=$(read_node "$(_first_policy)/scaling_available_governors")
  validate_enum "$_gov" "$_avail" governor || reply false 42 '{}' "governor not available on device"

  _reset_apply
  for _p in $(_cpu_policies); do
    _apply_node "$_p/scaling_governor" "$_gov" || { _revert_all; reply false "$_FAILCODE" '{}' "$_FAILMSG"; }
  done
  reply true 0 "{\"applied\":$(_wr_flag),\"value\":\"$(_vc_esc "$_gov")\",\"dryrun\":$(_vc_dry),\"verified\":$(_wr_flag),\"policies\":$_APPLIED}" null
}

act_cpu_get_freqs() {
  _has_policies || reply true 44 '{"supported":false,"skipped":true,"reason":"no cpufreq policies"}' null
  # shellcheck disable=SC2046
  set -- $(_cpu_scaling_window); _curmin=$1; _curmax=$2
  _pol="["; _sep=""
  for _p in $(_cpu_policies); do
    _id=$(_policy_id "$_p")
    _cpus=$(read_node "$_p/related_cpus")
    _hwmin=$(read_node "$_p/cpuinfo_min_freq"); _hwmax=$(read_node "$_p/cpuinfo_max_freq")
    _smin=$(read_node "$_p/scaling_min_freq"); _smax=$(read_node "$_p/scaling_max_freq")
    _cur=$(read_node "$_p/scaling_cur_freq"); _av=$(read_node "$_p/scaling_available_frequencies")
    _pol="$_pol$_sep{\"policy\":$_id,\"cpus\":$(_vc_arr "$_cpus"),\"hwMin\":${_hwmin:-0},\"hwMax\":${_hwmax:-0},\"scalingMin\":${_smin:-0},\"scalingMax\":${_smax:-0},\"cur\":${_cur:-0},\"available\":$(_vc_arr "$_av")}"
    _sep=","
  done
  _pol="$_pol]"
  reply true 0 "{\"supported\":true,\"available\":$(_vc_arr "$(_union_freqs)"),\"unit\":\"kHz\",\"curMax\":$_curmax,\"curMin\":$_curmin,\"policies\":$_pol}" null
}

_cpu_set_freq() {   # <which> <mode>
  _which=$1; _mode=$2
  _freq=$(arg freq)
  # shellcheck disable=SC2046
  set -- $(_cpu_bounds); _gmin=$1; _gmax=$2
  { [ "$_gmax" -gt 0 ] 2>/dev/null; } || reply true 44 '{"supported":false,"skipped":true,"reason":"no cpufreq policies"}' null
  validate_int_range "$_freq" "$_gmin" "$_gmax" freq || reply false 42 '{}' "freq out of range"

  _reset_apply
  for _p in $(_cpu_policies); do
    _pmin=$(read_node "$_p/cpuinfo_min_freq"); _pmax=$(read_node "$_p/cpuinfo_max_freq")
    case "$_pmin" in ''|*[!0-9]*) _pmin=$_gmin ;; esac
    case "$_pmax" in ''|*[!0-9]*) _pmax=$_gmax ;; esac
    _c=$(_clamp "$_freq" "$_pmin" "$_pmax")
    _av=$(read_node "$_p/scaling_available_frequencies")
    # shellcheck disable=SC2086
    _c=$(_choose_freq "$_mode" "$_c" $_av)
    _apply_node "$_p/$_which" "$_c" || { _revert_all; reply false "$_FAILCODE" '{}' "$_FAILMSG"; }
  done
  reply true 0 "{\"applied\":$(_wr_flag),\"value\":$_freq,\"unit\":\"kHz\",\"dryrun\":$(_vc_dry),\"verified\":$(_wr_flag),\"policies\":$_APPLIED}" null
}
act_cpu_set_max_freq() { _cpu_set_freq scaling_max_freq max; }
act_cpu_set_min_freq() { _cpu_set_freq scaling_min_freq min; }

act_cpu_get_cores() {
  { [ "$(_max_core)" -ge 0 ] 2>/dev/null; } || reply true 44 '{"supported":false,"skipped":true,"reason":"no cpus"}' null
  _out="["; _sep=""
  for _d in $(_cpu_all); do
    _n=$(_core_num "$_d")
    case "$_n" in ''|*[!0-9]*) continue ;; esac
    _on=$(_core_online "$_n")
    if [ -e "$(_real "$CPU_ROOT/cpu$_n/online")" ] && [ "$_n" != 0 ]; then _co=true; else _co=false; fi
    _out="$_out$_sep{\"id\":$_n,\"online\":$([ "$_on" = 1 ] && echo true || echo false),\"canOffline\":$_co}"
    _sep=","
  done
  _out="$_out]"
  reply true 0 "{\"supported\":true,\"cores\":$_out,\"onlineCores\":$(_online_count),\"totalCores\":$(_total_cores)}" null
}

act_cpu_set_core() {
  _core=$(arg core); _online=$(arg online)
  _maxc=$(_max_core)
  { [ "$_maxc" -ge 0 ] 2>/dev/null; } || reply true 44 '{"supported":false,"skipped":true,"reason":"no cpus"}' null
  validate_int_range "$_core" 0 "$_maxc" core || reply false 42 '{}' "core index out of range"
  validate_bool "$_online" online || reply false 42 '{}' "invalid online flag"
  case "$_online" in 1|true) _val=1 ;; *) _val=0 ;; esac

  if [ "$_val" = 0 ]; then
    [ "$_core" = 0 ] && reply false 42 '{}' "cpu0 cannot be offlined"
    [ "$(_online_count)" -le 1 ] && reply false 42 '{}' "refusing to offline the last online core"
  fi

  _node="$CPU_ROOT/cpu$_core/online"
  node_exists "$_node" || reply true 44 "{\"supported\":false,\"skipped\":true,\"reason\":\"core hotplug not controllable\",\"core\":$_core}" null
  _reset_apply
  _apply_node "$_node" "$_val" || reply false "$_FAILCODE" '{}' "$_FAILMSG"
  reply true 0 "{\"applied\":$(_wr_flag),\"value\":$(_vc_bool "$_val"),\"core\":$_core,\"dryrun\":$(_vc_dry),\"verified\":$(_wr_flag)}" null
}

act_cpu_status() {
  _has_policies || reply true 44 '{"supported":false,"skipped":true,"reason":"no cpufreq policies"}' null
  _gov=$(read_node "$(_first_policy)/scaling_governor")
  # shellcheck disable=SC2046
  set -- $(_cpu_scaling_window); _wmin=$1; _wmax=$2
  _pol="["; _sep=""
  for _p in $(_cpu_policies); do
    _id=$(_policy_id "$_p"); _g=$(read_node "$_p/scaling_governor")
    _cur=$(read_node "$_p/scaling_cur_freq")
    _smin=$(read_node "$_p/scaling_min_freq"); _smax=$(read_node "$_p/scaling_max_freq")
    _pol="$_pol$_sep{\"policy\":$_id,\"governor\":\"$(_vc_esc "$_g")\",\"cur\":${_cur:-0},\"scalingMin\":${_smin:-0},\"scalingMax\":${_smax:-0}}"
    _sep=","
  done
  _pol="$_pol]"
  reply true 0 "{\"supported\":true,\"governor\":\"$(_vc_esc "$_gov")\",\"maxFreq\":$_wmax,\"minFreq\":$_wmin,\"unit\":\"kHz\",\"onlineCores\":$(_online_count),\"totalCores\":$(_total_cores),\"policies\":$_pol}" null
}
