# shellcheck shell=sh
# VoltClamp — domains/cpu.sh  (M7 / THREAT-MODEL §3.1)
#
# Sourced by `vc` AFTER lib/ (core,json,validate,nodes,caps,log). This file
# contains FUNCTION DEFINITIONS ONLY — zero top-level side effects (no reads or
# writes at source time), because `vc` sources it on every invocation.
#
# Exposes:
#   domain_get_cpu               -> emits {"ok":true,"data":<cpu state>}
#   domain_set_cpu <key> <value> -> runs the full a–f write pipeline
#   domain_panic_reset_cpu       -> non-sysfs safety restore hook (re-online CPUs)
#
# SAFETY INVARIANTS enforced HERE (not the UI, B4):
#   * never offline cpu0 (boot CPU)
#   * never offline the last online CPU (floor >= 1)
#   * freq must be a member of that policy's scaling_available_frequencies (snap)
#   * preserve min <= max per policy (reorder, never write an inverted pair)
#   * governor must be in that policy's scaling_available_governors
#   * support BOTH cpufreq/policyN (GKI) and cpuN/cpufreq (legacy) layouts,
#     detected at runtime.
#
# All writes go through write_node (audited, allowlisted); all values through
# validate + snap_to_set. No raw `echo > /sys`.

# ---------------------------------------------------------------------------
# Layout detection
# ---------------------------------------------------------------------------

# Prints "policy", "percpu", or "none".
_cpu_layout() {
  if find "$VC_SYSFS_ROOT/devices/system/cpu/cpufreq" -maxdepth 1 -type d \
        -name 'policy[0-9]*' 2>/dev/null | grep -q .; then
    echo policy
  elif find "$VC_SYSFS_ROOT/devices/system/cpu" -maxdepth 2 -type d \
        -name cpufreq 2>/dev/null | grep -q .; then
    echo percpu
  else
    echo none
  fi
}

# Prints the freq-domain indices (policy numbers for GKI, cpu numbers for
# legacy) one per line. Indices come from the filesystem, never user input,
# but are still numeric-validated before being used to build a path.
_cpu_freq_indices() {
  # NOTE: `find | while read` returns non-zero at EOF; under `set -e` (core.sh)
  # a bare failing pipeline aborts vc, so each pipeline is guarded with `|| true`
  # and the function ends with an explicit `return 0`.
  case "$1" in
    policy)
      find "$VC_SYSFS_ROOT/devices/system/cpu/cpufreq" -maxdepth 1 -type d \
        -name 'policy[0-9]*' 2>/dev/null | while IFS= read -r d; do
          idx=${d##*/policy}
          case "$idx" in ''|*[!0-9]*) continue ;; esac
          echo "$idx"
        done || true
      ;;
    percpu)
      find "$VC_SYSFS_ROOT/devices/system/cpu" -maxdepth 2 -type d \
        -name cpufreq 2>/dev/null | while IFS= read -r d; do
          parent=${d%/cpufreq}
          idx=${parent##*/cpu}
          case "$idx" in ''|*[!0-9]*) continue ;; esac
          echo "$idx"
        done || true
      ;;
  esac
  return 0
}

# Build the relative node path for a freq leaf on a given index.
# $1 layout  $2 index  $3 leaf (scaling_max_freq, scaling_min_freq,
# scaling_governor, scaling_available_frequencies, scaling_available_governors,
# scaling_cur_freq)
_cpu_freq_path() {
  case "$1" in
    policy) printf 'devices/system/cpu/cpufreq/policy%s/%s' "$2" "$3" ;;
    percpu) printf 'devices/system/cpu/cpu%s/cpufreq/%s' "$2" "$3" ;;
  esac
}

# cpu_avail_freqs <layout> <idx> — print the policy's available DVFS operating
# points (kHz, whitespace-separated), discovered from the DEVICE'S OWN nodes.
# Never a hardcoded guess. Sources, in priority order:
#   1. scaling_available_frequencies      (the canonical list, when present)
#   2. scaling_boost_frequencies unioned with #1 (boost OPPs, when present)
#   3. stats/time_in_state first column   (every real OPP the governor accepts;
#      newer Qualcomm/GKI kernels drop scaling_available_frequencies but keep
#      this table — the POCO F7 Pro / SD 8 Gen 3 case)
#   4. {cpuinfo_min_freq, cpuinfo_max_freq} as a two-point set (last resort so a
#      min/max clamp is still offered; every cpufreq policy exposes these)
# The result is ALWAYS a subset of frequencies the kernel itself advertises, so
# snap_to_set can never produce an out-of-range write (M7 preserved).
cpu_avail_freqs() {
  _cav_layout=$1
  _cav_idx=$2

  _cav_out=$(read_node "$(_cpu_freq_path "$_cav_layout" "$_cav_idx" scaling_available_frequencies)" 2>/dev/null || echo '')
  _cav_boost=$(read_node "$(_cpu_freq_path "$_cav_layout" "$_cav_idx" scaling_boost_frequencies)" 2>/dev/null || echo '')
  if [ -n "$_cav_boost" ]; then
    _cav_out="$_cav_out $_cav_boost"
  fi
  if _cpu_has_uint "$_cav_out"; then
    _cpu_norm_uint_set "$_cav_out"
    return 0
  fi

  # time_in_state: "<freq> <ticks>" per line — take column 1 (the OPP freq).
  _cav_tis=$(read_node "$(_cpu_freq_path "$_cav_layout" "$_cav_idx" stats/time_in_state)" 2>/dev/null || echo '')
  if [ -n "$_cav_tis" ]; then
    _cav_freqs=$(printf '%s\n' "$_cav_tis" | while IFS= read -r _cav_l; do
      _cav_f=${_cav_l%% *}
      case "$_cav_f" in ''|*[!0-9]*) continue ;; esac
      printf '%s ' "$_cav_f"
    done)
    if _cpu_has_uint "$_cav_freqs"; then
      _cpu_norm_uint_set "$_cav_freqs"
      return 0
    fi
  fi

  # Last resort: cpuinfo bounds as a two-point {min,max} set.
  _cav_lo=$(read_node "$(_cpu_freq_path "$_cav_layout" "$_cav_idx" cpuinfo_min_freq)" 2>/dev/null || echo '')
  _cav_hi=$(read_node "$(_cpu_freq_path "$_cav_layout" "$_cav_idx" cpuinfo_max_freq)" 2>/dev/null || echo '')
  case "$_cav_lo" in ''|*[!0-9]*) _cav_lo='' ;; esac
  case "$_cav_hi" in ''|*[!0-9]*) _cav_hi='' ;; esac
  if [ -n "$_cav_lo" ] && [ -n "$_cav_hi" ]; then
    if [ "$_cav_lo" = "$_cav_hi" ]; then
      printf '%s' "$_cav_lo"
    else
      _cpu_norm_uint_set "$_cav_lo $_cav_hi"
    fi
    return 0
  fi
  return 1
}

# _cpu_has_uint <set> — true if the whitespace set has >=1 numeric member.
_cpu_has_uint() {
  for _chu in $1; do
    case "$_chu" in ''|*[!0-9]*) continue ;; esac
    return 0
  done
  return 1
}

# _cpu_norm_uint_set <set> — print unique numeric members, ascending, space-sep.
# Globbing is disabled process-wide (core.sh `set -f`), so the unquoted split of
# $1 here only word-splits on IFS — an input token can never expand to a path.
_cpu_norm_uint_set() {
  _cnu_lines=''
  for _cnu in $1; do
    case "$_cnu" in ''|*[!0-9]*) continue ;; esac
    _cnu_lines="$_cnu_lines$_cnu
"
  done
  [ -n "$_cnu_lines" ] || return 0
  printf '%s' "$_cnu_lines" | sort -n -u | tr '\n' ' ' | sed 's/ $//'
}

# All cpuN directory indices (for online counting), one per line.
_cpu_all_indices() {
  find "$VC_SYSFS_ROOT/devices/system/cpu" -maxdepth 1 -type d \
    -name 'cpu[0-9]*' 2>/dev/null | while IFS= read -r d; do
      idx=${d##*/cpu}
      case "$idx" in ''|*[!0-9]*) continue ;; esac
      echo "$idx"
    done || true
  return 0
}

# Count currently-online CPUs. cpu0 is always counted (boot CPU / unremovable).
_cpu_count_online() {
  _n=1
  _idxs=$(_cpu_all_indices)
  for _i in $_idxs; do
    [ "$_i" = 0 ] && continue
    _st=$(read_node "devices/system/cpu/cpu${_i}/online" 2>/dev/null || echo 1)
    [ "$_st" = 1 ] && _n=$((_n + 1))
  done
  echo "$_n"
}

# ---------------------------------------------------------------------------
# SET pipeline
# ---------------------------------------------------------------------------

domain_set_cpu() {
  _key=$1
  _val=$2
  case "$_key" in
    cpu.maxfreq)  _cpu_set_freq max "$_val" ;;
    cpu.minfreq)  _cpu_set_freq min "$_val" ;;
    cpu.governor) _cpu_set_governor "$_val" ;;
    cpu.online.*) _cpu_set_online "${_key#cpu.online.}" "$_val" ;;
    *) json_err 22 bad_arg "unknown cpu key" ;;
  esac
}

# $1 which (max|min)  $2 requested kHz
_cpu_set_freq() {
  _which=$1
  _req=$2
  validate uint "$_req" || json_err 22 bad_arg "cpu.${_which}freq must be an unsigned integer (kHz)"
  caps_has cpufreq || json_err 95 unsupported "cpufreq control not supported on this device"
  _layout=$(_cpu_layout)
  [ "$_layout" = none ] && json_err 95 unsupported "no cpufreq layout detected"

  _applied=0
  _idxs=$(_cpu_freq_indices "$_layout")
  for _i in $_idxs; do
    if _cpu_apply_freq_one "$_layout" "$_i" "$_which" "$_req"; then
      _applied=1
    fi
  done
  [ "$_applied" -eq 1 ] || json_err 34 out_of_range "requested frequency not applicable to any cpufreq policy"
  json_ok "$(printf '{"key":"cpu.%sfreq","requested":%s,"applied":true}' "$_which" "$_req")"
}

# Apply to a single policy with per-policy snap + min<=max preservation.
# Returns 0 if it wrote, non-zero if this policy could not accept the value
# (missing nodes) — caller treats non-zero as "skip this policy".
_cpu_apply_freq_one() {
  _layout=$1
  _idx=$2
  _which=$3
  _req=$4

  # Discover this policy's real OPP set from the device's own nodes (with a
  # fallback chain for kernels that omit scaling_available_frequencies).
  _avail=$(cpu_avail_freqs "$_layout" "$_idx") || return 1
  [ -n "$_avail" ] || return 1

  _snapped=$(snap_to_set "$_req" "$_avail") || return 1
  case "$_snapped" in ''|*[!0-9]*) return 1 ;; esac

  _maxp=$(_cpu_freq_path "$_layout" "$_idx" scaling_max_freq)
  _minp=$(_cpu_freq_path "$_layout" "$_idx" scaling_min_freq)
  _curmax=$(read_node "$_maxp" 2>/dev/null || echo '')
  _curmin=$(read_node "$_minp" 2>/dev/null || echo '')

  if [ "$_which" = max ]; then
    # If the new max would fall below the current min, lower min FIRST so the
    # pair is never inverted (an inverted pair can wedge the governor, §3.1).
    if [ -n "$_curmin" ] && _is_uint "$_curmin" && [ "$_snapped" -lt "$_curmin" ]; then
      _oldmin=$(read_node "$_minp" 2>/dev/null || echo '')
      if write_node "$_minp" "$_snapped"; then
        log_write "cpu.policy${_idx}.minfreq" "$_oldmin" "$_snapped"
      fi
    fi
    _oldmax=$(read_node "$_maxp" 2>/dev/null || echo '')
    write_node "$_maxp" "$_snapped" || return 1
    log_write "cpu.policy${_idx}.maxfreq" "$_oldmax" "$_snapped"
  else
    # Setting min: if it would exceed the current max, raise max FIRST.
    if [ -n "$_curmax" ] && _is_uint "$_curmax" && [ "$_snapped" -gt "$_curmax" ]; then
      _oldmax=$(read_node "$_maxp" 2>/dev/null || echo '')
      if write_node "$_maxp" "$_snapped"; then
        log_write "cpu.policy${_idx}.maxfreq" "$_oldmax" "$_snapped"
      fi
    fi
    _oldmin=$(read_node "$_minp" 2>/dev/null || echo '')
    write_node "$_minp" "$_snapped" || return 1
    log_write "cpu.policy${_idx}.minfreq" "$_oldmin" "$_snapped"
  fi
  return 0
}

_is_uint() {
  case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}

# $1 governor
_cpu_set_governor() {
  _gov=$1
  caps_has cpufreq || json_err 95 unsupported "cpufreq control not supported on this device"
  _layout=$(_cpu_layout)
  [ "$_layout" = none ] && json_err 95 unsupported "no cpufreq layout detected"

  _applied=0
  _idxs=$(_cpu_freq_indices "$_layout")
  for _i in $_idxs; do
    _govp=$(_cpu_freq_path "$_layout" "$_i" scaling_governor)
    _availgp=$(_cpu_freq_path "$_layout" "$_i" scaling_available_governors)
    # enum-from-node: governor must be in the LIVE available list for THIS policy.
    if validate enum-from-node "$_gov" "$_availgp"; then
      _old=$(read_node "$_govp" 2>/dev/null || echo '')
      if write_node "$_govp" "$_gov"; then
        log_write "cpu.policy${_i}.governor" "$_old" "$_gov"
        _applied=1
      fi
    fi
  done
  [ "$_applied" -eq 1 ] || json_err 34 out_of_range "governor not available on any cpufreq policy"
  json_ok "$(printf '{"key":"cpu.governor","value":%s,"applied":true}' "$(json_str "$_gov")")"
}

# $1 cpu index (user-derived) $2 bool 0|1
_cpu_set_online() {
  _n=$1
  _val=$2
  # HARD numeric gate on the index BEFORE it ever touches a path (B2/M5).
  validate uint "$_n" || json_err 22 bad_arg "cpu index must be an unsigned integer"
  [ "${#_n}" -le 3 ] || json_err 22 bad_arg "cpu index out of bounds"
  validate bool "$_val" || json_err 22 bad_arg "cpu.online value must be 0 or 1"
  caps_has cpu_online || json_err 95 unsupported "cpu hotplug not supported"

  # INVARIANT: never toggle cpu0 (boot CPU). §3.1.
  [ "$_n" = 0 ] && json_err 34 out_of_range "cpu0 is the boot CPU and cannot be toggled"

  _onp="devices/system/cpu/cpu${_n}/online"
  read_node "$_onp" >/dev/null 2>&1 || json_err 95 unsupported "cpu${_n} has no online control"

  if [ "$_val" = 0 ]; then
    # INVARIANT: never offline the last online CPU; keep floor >= 1. §3.1.
    _online_now=$(_cpu_count_online)
    [ "$_online_now" -ge 2 ] || json_err 34 out_of_range "refusing to offline: would drop online CPU count below the safety floor (1)"
  fi

  _old=$(read_node "$_onp" 2>/dev/null || echo '')
  write_node "$_onp" "$_val" || json_err 70 internal "failed to write cpu${_n}/online"
  log_write "cpu.online.${_n}" "$_old" "$_val"
  json_ok "$(printf '{"key":"cpu.online.%s","value":%s,"applied":true}' "$_n" "$_val")"
}

# ---------------------------------------------------------------------------
# GET reader
# ---------------------------------------------------------------------------

# Build a JSON array of unsigned ints from a whitespace-separated list.
_cpu_json_uint_array() {
  _out=''
  for _x in $1; do
    case "$_x" in ''|*[!0-9]*) continue ;; esac
    if [ -z "$_out" ]; then _out=$_x; else _out="$_out,$_x"; fi
  done
  printf '[%s]' "$_out"
}

# Build a JSON array of strings from a whitespace-separated list.
_cpu_json_str_array() {
  _out=''
  for _x in $1; do
    _e=$(json_str "$_x")
    if [ -z "$_out" ]; then _out=$_e; else _out="$_out,$_e"; fi
  done
  printf '[%s]' "$_out"
}

# READ handler: prints a BARE data fragment and returns 0; dispatch wraps it in
# json_ok (never self-emit the envelope here — it would be double-wrapped).
domain_get_cpu() {
  if ! caps_has cpufreq; then
    printf '%s\n' '{"supported":false}'
    return 0
  fi
  _layout=$(_cpu_layout)
  if [ "$_layout" = none ]; then
    printf '%s\n' '{"supported":false}'
    return 0
  fi

  _pols=''
  _idxs=$(_cpu_freq_indices "$_layout")
  for _i in $_idxs; do
    _cur=$(read_node "$(_cpu_freq_path "$_layout" "$_i" scaling_cur_freq)" 2>/dev/null || echo 0)
    _min=$(read_node "$(_cpu_freq_path "$_layout" "$_i" scaling_min_freq)" 2>/dev/null || echo 0)
    _max=$(read_node "$(_cpu_freq_path "$_layout" "$_i" scaling_max_freq)" 2>/dev/null || echo 0)
    _gov=$(read_node "$(_cpu_freq_path "$_layout" "$_i" scaling_governor)" 2>/dev/null || echo '')
    # Derived OPP set: canonical list when present, else time_in_state / cpuinfo
    # bounds (so devices without scaling_available_frequencies still get bins).
    _af=$(cpu_avail_freqs "$_layout" "$_i" 2>/dev/null || echo '')
    _ag=$(read_node "$(_cpu_freq_path "$_layout" "$_i" scaling_available_governors)" 2>/dev/null || echo '')
    _is_uint "$_cur" || _cur=0
    _is_uint "$_min" || _min=0
    _is_uint "$_max" || _max=0
    _entry=$(printf '{"id":%s,"curFreq":%s,"minFreq":%s,"maxFreq":%s,"governor":%s,"availFreqs":%s,"availGovernors":%s}' \
      "$_i" "$_cur" "$_min" "$_max" "$(json_str "$_gov")" \
      "$(_cpu_json_uint_array "$_af")" "$(_cpu_json_str_array "$_ag")")
    if [ -z "$_pols" ]; then _pols=$_entry; else _pols="$_pols,$_entry"; fi
  done

  # online map: cpuIdx -> 0|1 (cpu0 is always 1)
  _online=''
  _allidx=$(_cpu_all_indices)
  for _i in $_allidx; do
    if [ "$_i" = 0 ]; then
      _st=1
    else
      _st=$(read_node "devices/system/cpu/cpu${_i}/online" 2>/dev/null || echo 1)
      [ "$_st" = 0 ] || _st=1
    fi
    _pair=$(printf '"%s":%s' "$_i" "$_st")
    if [ -z "$_online" ]; then _online=$_pair; else _online="$_online,$_pair"; fi
  done

  if caps_has cpu_online; then _oc=true; else _oc=false; fi

  printf '{"supported":true,"layout":"%s","policies":[%s],"online":{%s},"onlineControl":%s}\n' \
    "$_layout" "$_pols" "$_online" "$_oc"
  return 0
}

# ---------------------------------------------------------------------------
# Panic-reset hook (non-sysfs / safety-net restore). The sysfs pass in BE_1's
# panic-reset already rewrites captured stock values; this hook is belt-and-
# suspenders: bring every offlineable CPU back online so a bad hotplug state
# can never survive a panic-reset even if stock-defaults is missing.
# ---------------------------------------------------------------------------
domain_panic_reset_cpu() {
  _allidx=$(_cpu_all_indices)
  for _i in $_allidx; do
    [ "$_i" = 0 ] && continue
    _onp="devices/system/cpu/cpu${_i}/online"
    _st=$(read_node "$_onp" 2>/dev/null || echo 1)
    if [ "$_st" = 0 ]; then
      if write_node "$_onp" 1; then
        log_write "cpu.online.${_i}" "0" "1"
      fi
    fi
  done
  return 0
}
