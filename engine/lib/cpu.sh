#!/system/bin/sh
# shellcheck shell=sh
# =============================================================================
# engine/lib/cpu.sh  — WS2 Engine A : CPU action handlers
# Sourced by engine/dispatch.sh AFTER engine/lib/common.sh (WS1).
# Every write goes through common.sh::write_node (allowlist-guarded, DRYRUN-aware).
# No eval, no sh -c, no unquoted expansion into a path/command.
#
# Path model: handlers build CANONICAL /sys paths. $VC_SYS is empty in
# production (=> real /sys, which matches WS1's allowlist) and points at a
# fixture root only under the local test harness. It is never user-supplied.
#
# ACTIONS (params: key : validator : bounds)
#   cpu.get_governors  (none)                     -> list available + current governors per policy
#   cpu.set_governor   governor : validate_enum(scaling_available_governors, live-probed)
#   cpu.get_freqs      (none)                     -> per-policy min/max/cur + available freqs (kHz)
#   cpu.set_max_freq   freq : validate_int_range(global cpuinfo_min..cpuinfo_max, kHz)
#                                                    per-policy clamp to that policy's cpuinfo bounds
#   cpu.set_min_freq   freq : validate_int_range(global cpuinfo_min..cpuinfo_max, kHz)
#   cpu.get_cores      (none)                     -> present cores + online state
#   cpu.set_core       core   : validate_int_range(0..maxcore)
#                      online : validate_bool     HARD: cpu0 never offlined; keep >=1 core online
#   cpu.status         (none)                     -> summary (governor + freqs + online count)
#
# C6 write sequence per node: probe -> read-current -> clamp/snap -> write ->
# read-back verify -> auto-revert on mismatch (code 45). DRYRUN skips write+verify
# and reports the intended target/value.
# =============================================================================

VC_SYS="${VC_SYS:-}"
CPU_ROOT="${VC_SYS}/sys/devices/system/cpu"

# --- tiny JSON helpers (file-local; each domain lib is sourced standalone) ---
_vc_esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
_vc_arr() {
  _out=""
  for _t in $1; do
    _e=$(_vc_esc "$_t")
    if [ -z "$_out" ]; then _out="\"$_e\""; else _out="$_out,\"$_e\""; fi
  done
  printf '[%s]' "$_out"
}

# --- topology discovery -------------------------------------------------------
# Online CPUs expose a cpufreq/ dir; offline ones do not.
_cpu_policies() {
  for _d in "$CPU_ROOT"/cpu[0-9]*; do
    [ -d "$_d/cpufreq" ] || continue
    printf '%s\n' "$_d"
  done
}
# Every PRESENT cpu dir (persists even when core is offline).
_cpu_all() {
  for _d in "$CPU_ROOT"/cpu[0-9]*; do
    [ -d "$_d" ] || continue
    printf '%s\n' "$_d"
  done
}
_core_num() { printf '%s' "${1##*/cpu}"; }

_core_online() {
  _on="$CPU_ROOT/cpu$1/online"
  if node_exists "$_on"; then read_node "$_on"; else printf '1'; fi
}
_online_count() {
  _c=0
  for _d in $(_cpu_all); do
    [ "$(_core_online "$(_core_num "$_d")")" = 1 ] && _c=$((_c + 1))
  done
  printf '%s' "$_c"
}
_max_core() {
  _m=-1
  for _d in $(_cpu_all); do
    _n=$(_core_num "$_d")
    case "$_n" in ''|*[!0-9]*) continue ;; esac
    [ "$_n" -gt "$_m" ] && _m=$_n
  done
  printf '%s' "$_m"
}

# global freq bounds across all online policies (kHz)
_cpu_bounds() {
  _gmin=""; _gmax=""
  for _p in $(_cpu_policies); do
    _mn=$(read_node "$_p/cpufreq/cpuinfo_min_freq")
    _mx=$(read_node "$_p/cpufreq/cpuinfo_max_freq")
    case "$_mn" in ''|*[!0-9]*) _mn="" ;; esac
    case "$_mx" in ''|*[!0-9]*) _mx="" ;; esac
    [ -n "$_mn" ] && { [ -z "$_gmin" ] || [ "$_mn" -lt "$_gmin" ]; } && _gmin=$_mn
    [ -n "$_mx" ] && { [ -z "$_gmax" ] || [ "$_mx" -gt "$_gmax" ]; } && _gmax=$_mx
  done
  printf '%s %s' "${_gmin:-0}" "${_gmax:-0}"
}

_clamp() {
  if [ "$1" -lt "$2" ]; then printf '%s' "$2"
  elif [ "$1" -gt "$3" ]; then printf '%s' "$3"
  else printf '%s' "$1"; fi
}

# snap a target freq to an available step so read-back matches the kernel.
#   mode=max -> highest available <= target ; mode=min -> lowest available >= target
_choose_freq() {
  _mode=$1; _t=$2; shift 2
  _list=$*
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
# Uses file-local accumulators _APPLIED / _MISSING / _REVERT / _FAILCODE / _FAILMSG.
_reset_apply() { _APPLIED=0; _MISSING=0; _REVERT=""; _FAILCODE=0; _FAILMSG=""; }

_apply_node() { # <path> <value> -> 0 ok / 1 fail (sets _FAILCODE/_FAILMSG)
  _p=$1; _v=$2
  if ! node_exists "$_p"; then _MISSING=$((_MISSING + 1)); return 0; fi
  _old=$(read_node "$_p")
  if dryrun; then
    log info "DRYRUN cpu write target=$_p value=$_v (was=$_old)"
    _APPLIED=$((_APPLIED + 1)); return 0
  fi
  if ! write_node "$_p" "$_v"; then _FAILCODE=45; _FAILMSG="write failed"; return 1; fi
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
  _first=""
  for _p in $(_cpu_policies); do _first=$_p; break; done
  [ -n "$_first" ] || reply true 44 '{"skipped":true,"reason":"no cpufreq policies"}' null
  _avail=$(read_node "$_first/cpufreq/scaling_available_governors")
  _pol="["; _sep=""
  for _p in $(_cpu_policies); do
    _n=$(_core_num "$_p")
    _g=$(read_node "$_p/cpufreq/scaling_governor")
    _pol="$_pol$_sep{\"policy\":$_n,\"governor\":\"$(_vc_esc "$_g")\"}"
    _sep=","
  done
  _pol="$_pol]"
  reply true 0 "{\"available\":$(_vc_arr "$_avail"),\"policies\":$_pol}" null
}

act_cpu_set_governor() {
  _gov=$(arg governor)
  case "$_gov" in ''|*[!a-zA-Z0-9_-]*) reply false 42 '{}' "invalid governor" ;; esac
  _first=""
  for _p in $(_cpu_policies); do _first=$_p; break; done
  [ -n "$_first" ] || reply true 44 '{"skipped":true,"reason":"no cpufreq policies"}' null
  _avail=$(read_node "$_first/cpufreq/scaling_available_governors")
  validate_enum "$_gov" $_avail || reply false 42 '{}' "governor not available on device"

  _reset_apply
  for _p in $(_cpu_policies); do
    _apply_node "$_p/cpufreq/scaling_governor" "$_gov" || { _revert_all; reply false "$_FAILCODE" '{}' "$_FAILMSG"; }
  done
  reply true 0 "{\"applied\":\"$(_vc_esc "$_gov")\",\"policies\":$_APPLIED,\"dryrun\":$(dryrun && echo true || echo false)}" null
}

act_cpu_get_freqs() {
  _first=""
  for _p in $(_cpu_policies); do _first=$_p; break; done
  [ -n "$_first" ] || reply true 44 '{"skipped":true,"reason":"no cpufreq policies"}' null
  _out="["; _sep=""
  for _p in $(_cpu_policies); do
    _n=$(_core_num "$_p")
    _cpus=$(read_node "$_p/cpufreq/related_cpus")
    _hwmin=$(read_node "$_p/cpufreq/cpuinfo_min_freq")
    _hwmax=$(read_node "$_p/cpufreq/cpuinfo_max_freq")
    _smin=$(read_node "$_p/cpufreq/scaling_min_freq")
    _smax=$(read_node "$_p/cpufreq/scaling_max_freq")
    _cur=$(read_node "$_p/cpufreq/scaling_cur_freq")
    _av=$(read_node "$_p/cpufreq/scaling_available_frequencies")
    _out="$_out$_sep{\"policy\":$_n,\"cpus\":$(_vc_arr "$_cpus"),\"hwMin\":${_hwmin:-0},\"hwMax\":${_hwmax:-0},\"scalingMin\":${_smin:-0},\"scalingMax\":${_smax:-0},\"cur\":${_cur:-0},\"unit\":\"kHz\",\"available\":$(_vc_arr "$_av")}"
    _sep=","
  done
  _out="$_out]"
  reply true 0 "{\"policies\":$_out}" null
}

_cpu_set_freq() { # <which: scaling_max_freq|scaling_min_freq> <mode: max|min>
  _which=$1; _mode=$2
  _freq=$(arg freq)
  set -- $(_cpu_bounds); _gmin=$1; _gmax=$2
  [ "$_gmax" -gt 0 ] 2>/dev/null || reply true 44 '{"skipped":true,"reason":"no cpufreq policies"}' null
  validate_int_range "$_freq" "$_gmin" "$_gmax" || reply false 42 '{}' "freq out of range"

  _reset_apply
  for _p in $(_cpu_policies); do
    _pmin=$(read_node "$_p/cpufreq/cpuinfo_min_freq")
    _pmax=$(read_node "$_p/cpufreq/cpuinfo_max_freq")
    case "$_pmin" in ''|*[!0-9]*) _pmin=$_gmin ;; esac
    case "$_pmax" in ''|*[!0-9]*) _pmax=$_gmax ;; esac
    _c=$(_clamp "$_freq" "$_pmin" "$_pmax")
    _av=$(read_node "$_p/cpufreq/scaling_available_frequencies")
    _c=$(_choose_freq "$_mode" "$_c" $_av)
    _apply_node "$_p/cpufreq/$_which" "$_c" || { _revert_all; reply false "$_FAILCODE" '{}' "$_FAILMSG"; }
  done
  reply true 0 "{\"requested\":$_freq,\"unit\":\"kHz\",\"policies\":$_APPLIED,\"dryrun\":$(dryrun && echo true || echo false)}" null
}

act_cpu_set_max_freq() { _cpu_set_freq scaling_max_freq max; }
act_cpu_set_min_freq() { _cpu_set_freq scaling_min_freq min; }

act_cpu_get_cores() {
  _out="["; _sep=""
  for _d in $(_cpu_all); do
    _n=$(_core_num "$_d")
    case "$_n" in ''|*[!0-9]*) continue ;; esac
    _on=$(_core_online "$_n")
    _hasctl=$([ -e "$CPU_ROOT/cpu$_n/online" ] && echo true || echo false)
    _out="$_out$_sep{\"core\":$_n,\"online\":$([ "$_on" = 1 ] && echo true || echo false),\"controllable\":$_hasctl}"
    _sep=","
  done
  _out="$_out]"
  reply true 0 "{\"cores\":$_out,\"onlineCount\":$(_online_count)}" null
}

act_cpu_set_core() {
  _core=$(arg core)
  _online=$(arg online)
  _maxc=$(_max_core)
  [ "$_maxc" -ge 0 ] 2>/dev/null || reply true 44 '{"skipped":true,"reason":"no cpus"}' null
  validate_int_range "$_core" 0 "$_maxc" || reply false 42 '{}' "core index out of range"
  validate_bool "$_online" || reply false 42 '{}' "invalid online flag"
  case "$_online" in 1|true) _val=1 ;; *) _val=0 ;; esac

  # HARD bound: cpu0 can never be offlined; keep at least one core online.
  if [ "$_val" = 0 ]; then
    [ "$_core" = 0 ] && reply false 42 '{}' "cpu0 cannot be offlined"
    if [ "$(_online_count)" -le 1 ]; then reply false 42 '{}' "refusing to offline last online core"; fi
  fi

  _node="$CPU_ROOT/cpu$_core/online"
  if ! node_exists "$_node"; then
    reply true 44 "{\"skipped\":true,\"reason\":\"core hotplug not controllable\",\"core\":$_core}" null
  fi
  _reset_apply
  _apply_node "$_node" "$_val" || reply false "$_FAILCODE" '{}' "$_FAILMSG"
  reply true 0 "{\"core\":$_core,\"online\":$([ "$_val" = 1 ] && echo true || echo false),\"dryrun\":$(dryrun && echo true || echo false)}" null
}

act_cpu_status() {
  _first=""
  for _p in $(_cpu_policies); do _first=$_p; break; done
  [ -n "$_first" ] || reply true 44 '{"skipped":true,"reason":"no cpufreq policies"}' null
  _out="["; _sep=""
  for _p in $(_cpu_policies); do
    _n=$(_core_num "$_p")
    _g=$(read_node "$_p/cpufreq/scaling_governor")
    _cur=$(read_node "$_p/cpufreq/scaling_cur_freq")
    _smin=$(read_node "$_p/cpufreq/scaling_min_freq")
    _smax=$(read_node "$_p/cpufreq/scaling_max_freq")
    _out="$_out$_sep{\"policy\":$_n,\"governor\":\"$(_vc_esc "$_g")\",\"cur\":${_cur:-0},\"scalingMin\":${_smin:-0},\"scalingMax\":${_smax:-0}}"
    _sep=","
  done
  _out="$_out]"
  reply true 0 "{\"unit\":\"kHz\",\"onlineCount\":$(_online_count),\"policies\":$_out}" null
}
