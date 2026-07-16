#!/system/bin/sh
# shellcheck shell=sh
# =============================================================================
# engine/lib/gpu.sh  — WS2 Engine A : GPU action handlers
# Sourced by engine/dispatch.sh AFTER engine/lib/common.sh (WS1).
# Backends probed at runtime: Adreno (kgsl devfreq) or Mali (misc/platform devfreq).
# Every write goes through write_node (allowlist-guarded, DRYRUN-aware). No eval.
#
# ACTIONS (param key : validator : bounds)
#   gpu.status         (none)   -> {supported,backend,governor,governors[],maxFreq,minFreq,curFreq,unit:"Hz",available[],load}
#   gpu.set_governor   governor : validate_token + validate_enum(available_governors, live)
#   gpu.set_max_freq   freq : validate_int_range(available_frequencies min..max, Hz); clamp+snap
#   gpu.set_min_freq   freq : validate_int_range(available_frequencies min..max, Hz); clamp+snap
#
# C6 per node: probe -> read-current -> clamp/snap -> write -> read-back verify
# -> auto-revert on mismatch (code 45). DRYRUN skips write+verify, reports intent.
# =============================================================================

# Canonical /sys paths; $SYSFS_ROOT is prepended by common.sh (I/O) and _real() (globs).
_real() { printf '%s' "${SYSFS_ROOT:-}$1"; }
_canon() { printf '%s' "${1#"${SYSFS_ROOT:-}"}"; }

# Register the GPU nodes this module may touch (glob patterns; WS1 allowlist).
allow_node gpu \
  "/sys/class/kgsl/kgsl-3d0/devfreq/governor" \
  "/sys/class/kgsl/kgsl-3d0/devfreq/available_governors" \
  "/sys/class/kgsl/kgsl-3d0/devfreq/max_freq" \
  "/sys/class/kgsl/kgsl-3d0/devfreq/min_freq" \
  "/sys/class/kgsl/kgsl-3d0/devfreq/cur_freq" \
  "/sys/class/kgsl/kgsl-3d0/devfreq/available_frequencies" \
  "/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage" \
  "/sys/class/misc/mali0/device/devfreq/*/governor" \
  "/sys/class/misc/mali0/device/devfreq/*/available_governors" \
  "/sys/class/misc/mali0/device/devfreq/*/max_freq" \
  "/sys/class/misc/mali0/device/devfreq/*/min_freq" \
  "/sys/class/misc/mali0/device/devfreq/*/cur_freq" \
  "/sys/class/misc/mali0/device/devfreq/*/available_frequencies" \
  "/sys/devices/platform/*.mali/devfreq/*/governor" \
  "/sys/devices/platform/*.mali/devfreq/*/available_governors" \
  "/sys/devices/platform/*.mali/devfreq/*/max_freq" \
  "/sys/devices/platform/*.mali/devfreq/*/min_freq" \
  "/sys/devices/platform/*.mali/devfreq/*/cur_freq" \
  "/sys/devices/platform/*.mali/devfreq/*/available_frequencies"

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
_vc_dry() { dryrun && printf 'true' || printf 'false'; }
_wr_flag() { dryrun && printf 'false' || printf 'true'; }
_mhz() { case "$1" in ''|*[!0-9]*) printf '0' ;; *) printf '%s' $(( $1 / 1000000 )) ;; esac; }
# convert a space list of Hz values to a JSON array of MHz ints
_mhz_arr() {
  _out=""
  for _t in $1; do
    case "$_t" in ''|*[!0-9]*) continue ;; esac
    _m=$(( _t / 1000000 ))
    if [ -z "$_out" ]; then _out="$_m"; else _out="$_out,$_m"; fi
  done
  printf '[%s]' "$_out"
}

# --- backend discovery --------------------------------------------------------
# Echoes the devfreq directory of the active GPU. Empty if none.
# (Runs in a subshell via $(...), so we DERIVE backend from the path, not a global.)
_gpu_dir() {   # echoes CANONICAL devfreq dir
  _cand="/sys/class/kgsl/kgsl-3d0/devfreq"
  if [ -e "$(_real "$_cand")/governor" ]; then printf '%s' "$_cand"; return 0; fi
  for _d in "$(_real /sys/class/misc/mali0/device/devfreq)/"* "$(_real /sys/devices/platform)/"*.mali/devfreq/*; do
    [ -e "$_d/governor" ] || continue
    _canon "$_d"; return 0
  done
  return 1
}
_gpu_backend() { case "$1" in *kgsl*) printf 'kgsl' ;; *mali*) printf 'mali' ;; *) printf 'devfreq' ;; esac; }
_gpu_load() { # echoes integer 0-100 or empty
  _n="/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage"
  [ -e "$(_real "$_n")" ] || return 1
  read_node "$_n" | grep -oE '[0-9]+' | head -n1
}

_clamp() {
  if [ "$1" -lt "$2" ]; then printf '%s' "$2"
  elif [ "$1" -gt "$3" ]; then printf '%s' "$3"
  else printf '%s' "$1"; fi
}
_choose_freq() { # mode target list...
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
_freq_bounds() { # <avail-list> -> "min max" (0 0 if empty)
  _mn=""; _mx=""
  for _f in $1; do
    case "$_f" in ''|*[!0-9]*) continue ;; esac
    [ -z "$_mn" ] || [ "$_f" -lt "$_mn" ] && _mn=$_f
    [ -z "$_mx" ] || [ "$_f" -gt "$_mx" ] && _mx=$_f
  done
  printf '%s %s' "${_mn:-0}" "${_mx:-0}"
}

# --- verified-write engine (C6) ----------------------------------------------
_apply_verified() { # <path> <value> -> emits reply on failure; 0 on ok
  _p=$1; _v=$2
  node_exists "$_p" || reply true 44 '{"supported":false,"skipped":true,"reason":"gpu node not writable"}' null
  _old=$(read_node "$_p")
  if dryrun; then
    log info "DRYRUN gpu write target=$_p value=$_v was=$_old"
    return 0
  fi
  write_node "$_p" "$_v"; _rc=$?
  if [ "$_rc" != 0 ]; then
    [ "$_rc" = 44 ] && reply true 44 '{"supported":false,"skipped":true}' null
    reply false "$_rc" '{}' "gpu write failed"
  fi
  _new=$(read_node "$_p")
  if [ "$_new" != "$_v" ]; then
    write_node "$_p" "$_old" 2>/dev/null || log warn "gpu revert failed"
    reply false 45 '{}' "read-back mismatch, reverted"
  fi
  return 0
}

# =============================================================================
# Handlers
# =============================================================================

act_gpu_status() {
  _dir=$(_gpu_dir) || reply true 44 '{"supported":false,"skipped":true,"reason":"no gpu devfreq"}' null
  _bk=$(_gpu_backend "$_dir")
  _gov=$(read_node "$_dir/governor")
  _gavail=$(read_node "$_dir/available_governors")
  _max=$(read_node "$_dir/max_freq"); _min=$(read_node "$_dir/min_freq"); _cur=$(read_node "$_dir/cur_freq")
  _av=$(read_node "$_dir/available_frequencies")
  _load=$(_gpu_load)
  if [ -n "$_load" ]; then _loadj=$_load; else _loadj=null; fi
  reply true 0 "{\"supported\":true,\"backend\":\"$_bk\",\"governor\":\"$(_vc_esc "$_gov")\",\"availableGovernors\":$(_vc_arr "$_gavail"),\"maxFreq\":$(_mhz "$_max"),\"minFreq\":$(_mhz "$_min"),\"curFreq\":$(_mhz "$_cur"),\"unit\":\"MHz\",\"availableFreqs\":$(_mhz_arr "$_av"),\"load\":$_loadj,\"maxFreqHz\":${_max:-0},\"minFreqHz\":${_min:-0}}" null
}

act_gpu_set_governor() {
  _gov=$(arg governor)
  validate_token "$_gov" governor || reply false 42 '{}' "invalid governor"
  _dir=$(_gpu_dir) || reply true 44 '{"supported":false,"skipped":true,"reason":"no gpu devfreq"}' null
  _bk=$(_gpu_backend "$_dir")
  _gavail=$(read_node "$_dir/available_governors")
  validate_enum "$_gov" "$_gavail" governor || reply false 42 '{}' "governor not available on device"
  _apply_verified "$_dir/governor" "$_gov"
  reply true 0 "{\"applied\":$(_wr_flag),\"value\":\"$(_vc_esc "$_gov")\",\"dryrun\":$(_vc_dry),\"verified\":$(_wr_flag),\"backend\":\"$_bk\"}" null
}

_gpu_set_freq() { # <which> <mode>  — arg freq is in MHz; sysfs node is Hz
  _which=$1; _mode=$2
  _freq=$(arg freq)
  _dir=$(_gpu_dir) || reply true 44 '{"supported":false,"skipped":true,"reason":"no gpu devfreq"}' null
  _bk=$(_gpu_backend "$_dir")
  _av=$(read_node "$_dir/available_frequencies")   # Hz list
  # shellcheck disable=SC2046
  set -- $(_freq_bounds "$_av"); _loHz=$1; _hiHz=$2
  { [ "$_hiHz" -gt 0 ] 2>/dev/null; } || reply true 44 '{"supported":false,"skipped":true,"reason":"no available_frequencies"}' null
  _loM=$(_mhz "$_loHz"); _hiM=$(_mhz "$_hiHz")
  validate_int_range "$_freq" "$_loM" "$_hiM" freq || reply false 42 '{}' "freq out of range (MHz)"
  _reqHz=$(( _freq * 1000000 ))
  _cHz=$(_clamp "$_reqHz" "$_loHz" "$_hiHz")
  # shellcheck disable=SC2086
  _cHz=$(_choose_freq "$_mode" "$_cHz" $_av)
  _apply_verified "$_dir/$_which" "$_cHz"
  reply true 0 "{\"applied\":$(_wr_flag),\"value\":$_freq,\"unit\":\"MHz\",\"dryrun\":$(_vc_dry),\"verified\":$(_wr_flag),\"appliedHz\":$_cHz,\"backend\":\"$_bk\"}" null
}
act_gpu_set_max_freq() { _gpu_set_freq max_freq max; }
act_gpu_set_min_freq() { _gpu_set_freq min_freq min; }
