# shellcheck shell=sh
# VoltClamp — domains/thermal.sh  (M9 / THREAT-MODEL §3.3)
#
# Sourced by `vc` after lib/ and after charge.sh (so _charge_watchdog_revert is
# available to the shared watchdog tick). FUNCTION DEFINITIONS ONLY.
#
# Exposes:
#   domain_get_thermal                -> bare data fragment + return 0
#   domain_set_thermal <key> <value>  -> self-emits json_ok/json_err
#   domain_watchdog_tick              -> called by vc-autod each poll; enforces
#                                        BOTH thermal + charge-bypass watchdogs
#   domain_panic_reset_thermal        -> re-enable all zones, clear relax
#
# INVARIANTS enforced HERE (not the UI, B4):
#   * NEVER disable ALL thermal zones. Only an explicit RELAXABLE allowlist of
#     compute/perf zone TYPES may be disabled; critical/skin/battery/pmic zones
#     are ALWAYS force-enabled. There is NO "disable everything" profile.
#   * A relaxed profile is self-limiting: a watchdog descriptor is armed and the
#     daemon restores protective throttling once any monitored zone crosses a
#     safety trip temperature.
#   * thermal-engine / userspace thermal daemon is NOT killed — that toggle is
#     intentionally NOT exposed (too dangerous to relax by default, §3.3).
#   * MIUI/HyperOS `settings put global thermal_profile` is BE_3's `miui.*` key,
#     NOT this sysfs path — no overlap.

_thermal_profiles()      { echo "balanced performance"; }
_thermal_trip_millic()   { echo "${VC_THERMAL_TRIP_MILLIC:-85000}"; }  # 85 C restore
_thermal_wd_dir()        { echo "$VC_STATEDIR/watchdog.d"; }
_thermal_state_file()    { echo "$VC_STATEDIR/thermal-profile"; }

_thermal_is_uint() {
  case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}

# Zone indices (from class/thermal; symlinks or dirs), one per line.
_thermal_zone_indices() {
  find "$VC_SYSFS_ROOT/class/thermal" -maxdepth 1 -name 'thermal_zone[0-9]*' 2>/dev/null \
    | while IFS= read -r _d; do
        _i=${_d##*/thermal_zone}
        case "$_i" in ''|*[!0-9]*) continue ;; esac
        echo "$_i"
      done || true
  return 0
}

_thermal_mode_path() { printf 'class/thermal/thermal_zone%s/mode' "$1"; }
_thermal_temp_path() { printf 'class/thermal/thermal_zone%s/temp' "$1"; }
_thermal_type_path() { printf 'class/thermal/thermal_zone%s/type' "$1"; }

# Critical zones — NEVER disabled. Skin/case/battery/PMIC/RF safety governors.
_thermal_is_critical() {
  case "$1" in
    *skin*|*case*|*batt*|*bat_*|*charger*|*usb*|*pa_therm*|*pa-therm*|*pmic*|\
    *quiet*|*xo_*|*xo-*|*vbat*|*safety*|*shell*|*board*) return 0 ;;
    *) return 1 ;;
  esac
}

# Relaxable zones — the ONLY types a performance profile may disable.
_thermal_is_relaxable() {
  # never relaxable if critical
  if _thermal_is_critical "$1"; then return 1; fi
  case "$1" in
    *cpu*|*gpu*|*cluster*|*silver*|*gold*|*prime*|*cdsp*|*npu*|*ddr*|*mem*|\
    *apc*|*soc*|*lmh*|*aoss*|*camera*|*modem*) return 0 ;;
    *) return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# caps hook: caps.sh calls this (if defined) to source the thermal capability
# block, so the profile enum name-set stays with its owner (this file).
# ---------------------------------------------------------------------------
domain_caps_thermal() {
  _sup=false
  _idxs=$(_thermal_zone_indices)
  for _i in $_idxs; do
    if read_node "$(_thermal_mode_path "$_i")" >/dev/null 2>&1; then
      _sup=true
      break
    fi
  done
  _cool=false
  if find "$VC_SYSFS_ROOT/class/thermal" -maxdepth 1 -name 'cooling_device[0-9]*' 2>/dev/null | grep -q .; then
    _cool=true
  fi
  printf '{"supported":%s,"cooling":%s,"floorEnforced":true,"profiles":["balanced","performance"]}' \
    "$_sup" "$_cool"
  return 0
}

# ---------------------------------------------------------------------------
# SET
# ---------------------------------------------------------------------------

domain_set_thermal() {
  _key=$1
  _val=$2
  case "$_key" in
    thermal.profile) _thermal_set_profile "$_val" ;;
    *) json_err 22 bad_arg "unknown thermal key" ;;
  esac
}

_thermal_set_profile() {
  _profile=$1
  # Bounded enum — there is deliberately NO "disabled/off" member (§3.3).
  validate enum "$_profile" balanced performance || json_err 34 out_of_range "unknown thermal profile"
  caps_has thermal || json_err 95 unsupported "thermal zone control not supported"

  case "$_profile" in
    balanced)    _thermal_restore_all ;;
    performance) _thermal_relax || json_err 34 out_of_range "cannot relax thermal safely: would leave no zone enabled (floor)" ;;
  esac

  mkdir -p "$VC_STATEDIR" 2>/dev/null || true
  printf '%s\n' "$_profile" > "$(_thermal_state_file)" 2>/dev/null || true
  json_ok "$(printf '{"key":"thermal.profile","value":%s,"applied":true,"floorEnforced":true}' "$(json_str "$_profile")")"
}

# Re-enable EVERY zone (safe default). Never disables anything.
_thermal_restore_all() {
  _idxs=$(_thermal_zone_indices)
  for _i in $_idxs; do
    _mp=$(_thermal_mode_path "$_i")
    _old=$(read_node "$_mp" 2>/dev/null || echo '')
    if [ "$_old" != enabled ]; then
      if write_node "$_mp" enabled; then
        log_write "thermal.zone${_i}.mode" "$_old" "enabled"
      fi
    fi
  done
  rm -f "$(_thermal_wd_dir)/thermal" 2>/dev/null || true
  return 0
}

# Relax ONLY the allowlisted compute zones; force-enable criticals; enforce the
# floor (>=1 zone enabled). Returns non-zero (no-op restore) if the floor would
# be violated. Arms the watchdog descriptor for the daemon to enforce.
_thermal_relax() {
  _idxs=$(_thermal_zone_indices)
  _total=0
  _relaxable=0
  for _i in $_idxs; do
    _total=$((_total + 1))
    _ty=$(read_node "$(_thermal_type_path "$_i")" 2>/dev/null || echo '')
    if _thermal_is_relaxable "$_ty"; then
      _relaxable=$((_relaxable + 1))
    fi
  done
  [ "$_total" -gt 0 ] || return 1
  # FLOOR: disabling all relaxable zones must still leave >=1 zone enabled.
  if [ "$((_total - _relaxable))" -lt 1 ]; then
    _thermal_restore_all
    return 1
  fi

  _monitor=''
  for _i in $_idxs; do
    _ty=$(read_node "$(_thermal_type_path "$_i")" 2>/dev/null || echo '')
    _mp=$(_thermal_mode_path "$_i")
    if _thermal_is_critical "$_ty"; then
      # Force critical/skin zones ENABLED — never relaxed.
      _old=$(read_node "$_mp" 2>/dev/null || echo '')
      if [ "$_old" != enabled ]; then
        write_node "$_mp" enabled && log_write "thermal.zone${_i}.mode" "$_old" "enabled"
      fi
    elif _thermal_is_relaxable "$_ty"; then
      _old=$(read_node "$_mp" 2>/dev/null || echo '')
      if [ "$_old" != disabled ]; then
        write_node "$_mp" disabled && log_write "thermal.zone${_i}.mode" "$_old" "disabled"
      fi
    fi
    # Monitor every readable zone temp as a watchdog backstop.
    _tp=$(_thermal_temp_path "$_i")
    if read_node "$_tp" >/dev/null 2>&1; then
      _monitor="$_monitor
zone $_tp"
    fi
  done

  _wd=$(_thermal_wd_dir)
  mkdir -p "$_wd" 2>/dev/null || true
  chmod 0700 "$_wd" 2>/dev/null || true
  {
    echo "type thermal"
    echo "restore balanced"
    echo "trip $(_thermal_trip_millic)"
    echo "armed $(date +%s 2>/dev/null || echo 0)"
    printf '%s\n' "$_monitor" | sed '/^$/d'
  } > "$_wd/thermal" 2>/dev/null || true
  chmod 0600 "$_wd/thermal" 2>/dev/null || true
  return 0
}

# ---------------------------------------------------------------------------
# GET (bare fragment + return 0)
# ---------------------------------------------------------------------------

domain_get_thermal() {
  if ! caps_has thermal; then
    printf '%s\n' '{"supported":false}'
    return 0
  fi

  _profile=balanced
  _sf=$(_thermal_state_file)
  if [ -f "$_sf" ]; then
    _p=$(cat "$_sf" 2>/dev/null || echo balanced)
    case "$_p" in balanced|performance) _profile=$_p ;; esac
  fi
  [ "$_profile" = balanced ] && _relaxed=false || _relaxed=true

  _zones=''
  _idxs=$(_thermal_zone_indices)
  for _i in $_idxs; do
    _ty=$(read_node "$(_thermal_type_path "$_i")" 2>/dev/null || echo '')
    _tm=$(read_node "$(_thermal_temp_path "$_i")" 2>/dev/null || echo 0)
    _md=$(read_node "$(_thermal_mode_path "$_i")" 2>/dev/null || echo '')
    _thermal_is_uint "$_tm" || _tm=0
    [ -n "$_md" ] || _md=enabled
    _e=$(printf '{"id":%s,"type":%s,"tempMilliC":%s,"mode":%s}' \
      "$_i" "$(json_str "$_ty")" "$_tm" "$(json_str "$_md")")
    if [ -z "$_zones" ]; then _zones=$_e; else _zones="$_zones,$_e"; fi
  done

  printf '{"supported":true,"profile":%s,"profiles":["balanced","performance"],"floorEnforced":true,"relaxedActive":%s,"zones":[%s]}\n' \
    "$(json_str "$_profile")" "$_relaxed" "$_zones"
  return 0
}

# ---------------------------------------------------------------------------
# WATCHDOG TICK — called once per poll by BE_3's vc-autod via `vc watchdog-tick`.
# Enforces every descriptor in state/watchdog.d/. One bad descriptor NEVER
# aborts the tick. Emits a small fragment (dispatch wraps in json_ok).
# ---------------------------------------------------------------------------
domain_watchdog_tick() {
  _wd=$(_thermal_wd_dir)
  _actions=0
  if [ -d "$_wd" ]; then
    _files=$(find "$_wd" -maxdepth 1 -type f 2>/dev/null || echo '')
    for _f in $_files; do
      if ( _thermal_wd_process_one "$_f" ); then
        :
      else
        log_event "watchdog" "descriptor $(basename "$_f") tick failed"
      fi
    done
  fi
  printf '{"ticked":true,"actions":%s}\n' "$_actions"
  return 0
}

# Process a single descriptor. Returns 0 always-ish; a restore action is logged.
_thermal_wd_process_one() {
  _f=$1
  _type=$(_thermal_wd_field "$_f" type)
  case "$_type" in
    charge-bypass)
      _dl=$(_thermal_wd_field "$_f" deadline)
      _now=$(date +%s 2>/dev/null || echo 0)
      if _thermal_is_uint "$_dl" && [ "$_now" -ge "$_dl" ]; then
        # Deadline passed — revert bypass (charge.sh owns the polarity/write).
        _charge_watchdog_revert
      fi
      ;;
    thermal)
      _trip=$(_thermal_wd_field "$_f" trip)
      _thermal_is_uint "$_trip" || _trip=$(_thermal_trip_millic)
      if _thermal_wd_temp_breached "$_f" "$_trip"; then
        _restore=$(_thermal_wd_field "$_f" restore)
        case "$_restore" in balanced|performance) : ;; *) _restore=balanced ;; esac
        _thermal_restore_all
        printf '%s\n' "$_restore" > "$(_thermal_state_file)" 2>/dev/null || true
        log_event "watchdog" "thermal trip >= ${_trip} mC: protective throttling restored (${_restore})"
      fi
      ;;
    *) : ;;
  esac
  return 0
}

# First value for a key in a line-based descriptor. No eval/source.
_thermal_wd_field() {
  _wf=$1; _wk=$2
  while IFS=' ' read -r _k _v; do
    if [ "$_k" = "$_wk" ]; then
      printf '%s' "$_v"
      return 0
    fi
  done < "$_wf"
  printf '%s' ''
}

# True (0) if ANY monitored zone temp is at/above trip.
_thermal_wd_temp_breached() {
  _wf=$1; _trip=$2
  while IFS=' ' read -r _k _v; do
    [ "$_k" = zone ] || continue
    _t=$(read_node "$_v" 2>/dev/null || echo '')
    if _thermal_is_uint "$_t" && [ "$_t" -ge "$_trip" ]; then
      return 0
    fi
  done < "$_wf"
  return 1
}

# ---------------------------------------------------------------------------
# Panic-reset hook: re-enable all zones, clear relax state. Runs FIRST among
# the domain hooks (BE_1's order) so throttling is restored before anything.
# ---------------------------------------------------------------------------
domain_panic_reset_thermal() {
  _thermal_restore_all
  printf 'balanced\n' > "$(_thermal_state_file)" 2>/dev/null || true
  return 0
}
