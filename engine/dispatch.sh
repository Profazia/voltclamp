#!/system/bin/sh
# shellcheck shell=sh
# ==========================================================================
# dispatch.sh (WS1) — THE whitelist. WebUI/boot invoke:
#     [DRYRUN=0|1] [SYSFS_ROOT=...] sh $MODDIR/engine/dispatch.sh <ACTION_ID> <b64(args)>
# It decodes args, verifies ACTION_ID is a KNOWN action (before touching args),
# then dispatches to the owning act_<domain>_<action> handler. NO business
# logic, NO string interpolation into a shell, NO eval. Unknown id -> code 40.
# stdout carries EXACTLY one line: the §2 envelope. Logs go to stderr/engine.log.
# ==========================================================================

# Honor a preset MODDIR (tests), else self-resolve from this script's path.
if [ -z "${MODDIR:-}" ] || [ ! -d "${MODDIR:-}" ]; then
  MODDIR=$(unset CDPATH; cd -- "$(dirname -- "$0")/.." && pwd)
fi
export MODDIR

# shellcheck source=engine/lib/common.sh
. "${MODDIR}/engine/lib/common.sh"

ACTION_ID=${1:-}
ARGS_B64=${2:-}
export ACTION_ID ARGS_B64

# --------------------------------------------------------------------------
# System handlers (WS1-owned)
# --------------------------------------------------------------------------

# _probe_domain <domain> — 0 if any registered allowlist pattern for the domain
# resolves to an existing node (honors SYSFS_ROOT).
_probe_domain() {
  _pd_domain=$1
  _pd_old=$IFS
  IFS=$_NL
  set --
  for _pd_entry in $_ALLOW; do
    case "$_pd_entry" in
      "${_pd_domain}${_TAB}"*) set -- "$@" "${_pd_entry#*"$_TAB"}" ;;
    esac
  done
  IFS=$_pd_old
  for _pd_pat in "$@"; do
    # shellcheck disable=SC2086
    for _pd_cand in ${SYSFS_ROOT:-}$_pd_pat; do
      [ -e "$_pd_cand" ] && return 0
    done
  done
  return 1
}

act_system_probe() {
  for _p_dom in cpu gpu charging thermal doze wakelock network screen bloat; do
    source_lib "$_p_dom" >/dev/null 2>&1 || true
  done
  _p_caps=""
  _p_first=1
  for _p_dom in cpu gpu charging thermal doze wakelock network screen bloat; do
    if _probe_domain "$_p_dom"; then _p_v=true; else _p_v=false; fi
    if [ "$_p_first" = 1 ]; then _p_first=0; else _p_caps="${_p_caps},"; fi
    _p_caps="${_p_caps}\"${_p_dom}\":${_p_v}"
  done
  _p_root=false
  [ "$(id -u 2>/dev/null)" = "0" ] && _p_root=true
  reply true 0 \
    "{\"root\":${_p_root},\"bridge\":\"native\",\"modid\":$(json_str "$(_modid)"),\"capabilities\":{${_p_caps}}}" \
    null
}

act_system_settings_get() {
  _sg_raw=$(settings_read)
  case "$_sg_raw" in
    '{'*'}') reply true 0 "$_sg_raw" null ;;
    *) reply true 0 "$_SETTINGS_DEFAULT" null ;;
  esac
}

act_system_settings_set() {
  _ss_key=$(arg key)
  validate_enum "$_ss_key" "activeProfile extremeConfirmed" "key"
  _ss_val=$(arg value)
  case "$_ss_key" in
    activeProfile)
      validate_token "$_ss_val" "value"
      if [ ! -f "${MODDIR}/config/profiles/${_ss_val}.json" ]; then
        reply false 42 '{}' "unknown profile"
      fi
      settings_put activeProfile "$(json_str "$_ss_val")" \
        || reply false 45 '{}' "settings write failed"
      reply true 0 "{\"activeProfile\":$(json_str "$_ss_val")}" null
      ;;
    extremeConfirmed)
      validate_bool "$_ss_val" "value"
      case "$_ss_val" in
        1|true) _ss_norm=true ;;
        *) _ss_norm=false ;;
      esac
      settings_put extremeConfirmed "$_ss_norm" \
        || reply false 45 '{}' "settings write failed"
      reply true 0 "{\"extremeConfirmed\":${_ss_norm}}" null
      ;;
  esac
  reply false 42 '{}' "unsupported setting"
}

# --------------------------------------------------------------------------
# Handler routing
# --------------------------------------------------------------------------

# load_and_call <domain> <act_fn> — perm-check + source the domain lib, then
# invoke the handler. Missing lib -> unsupported (44); missing fn -> 40.
load_and_call() {
  _lc_domain=$1
  _lc_fn=$2
  if ! source_lib "$_lc_domain"; then
    reply true 44 '{"supported":false,"skipped":true}' null
  fi
  if ! command -v "$_lc_fn" >/dev/null 2>&1; then
    reply false 40 '{}' "handler not implemented"
  fi
  "$_lc_fn"
}

# _is_known_action <id> — membership test for the frozen v1 enum (CONTRACT §4).
_is_known_action() {
  case "$1" in
    cpu.get_governors|cpu.set_governor|cpu.get_freqs|cpu.set_max_freq|cpu.set_min_freq|cpu.get_cores|cpu.set_core|cpu.status) return 0 ;;
    gpu.status|gpu.set_max_freq|gpu.set_min_freq|gpu.set_governor) return 0 ;;
    charging.status|charging.set_limit|charging.set_fastcharge|charging.reset) return 0 ;;
    thermal.status|thermal.set_profile|thermal.reset) return 0 ;;
    doze.status|doze.set_aggressive|doze.force_idle|doze.reset) return 0 ;;
    wakelock.list|wakelock.block|wakelock.unblock|wakelock.status) return 0 ;;
    network.status|network.set_screenoff_data|network.set_screenoff_radios|network.reset) return 0 ;;
    screen.status|screen.set_refresh|screen.set_resolution|screen.set_brightness|screen.reset) return 0 ;;
    bloat.list|bloat.disable|bloat.enable|bloat.status) return 0 ;;
    profile.list|profile.get_active|profile.apply|profile.save|profile.schedule_get|profile.schedule_set) return 0 ;;
    system.probe|system.settings_get|system.settings_set) return 0 ;;
    *) return 1 ;;
  esac
}

# --------------------------------------------------------------------------
# Boot the request
# --------------------------------------------------------------------------
engine_init

# Reject unknown/hostile action ids BEFORE decoding args (never executed).
if ! _is_known_action "$ACTION_ID"; then
  reply false 40 '{}' "unknown action"
fi

decode_args "$ARGS_B64"

# Per-call dry-run preview requested via the args object.
case "$(arg dryrun)" in
  1|true|yes) DRYRUN=1; export DRYRUN ;;
esac

case "$ACTION_ID" in
  # ---- CPU (WS2) ----
  cpu.get_governors)   load_and_call cpu act_cpu_get_governors ;;
  cpu.set_governor)    load_and_call cpu act_cpu_set_governor ;;
  cpu.get_freqs)       load_and_call cpu act_cpu_get_freqs ;;
  cpu.set_max_freq)    load_and_call cpu act_cpu_set_max_freq ;;
  cpu.set_min_freq)    load_and_call cpu act_cpu_set_min_freq ;;
  cpu.get_cores)       load_and_call cpu act_cpu_get_cores ;;
  cpu.set_core)        load_and_call cpu act_cpu_set_core ;;
  cpu.status)          load_and_call cpu act_cpu_status ;;

  # ---- GPU (WS2) ----
  gpu.status)          load_and_call gpu act_gpu_status ;;
  gpu.set_max_freq)    load_and_call gpu act_gpu_set_max_freq ;;
  gpu.set_min_freq)    load_and_call gpu act_gpu_set_min_freq ;;
  gpu.set_governor)    load_and_call gpu act_gpu_set_governor ;;

  # ---- Charging (WS2) ----
  charging.status)     load_and_call charging act_charging_status ;;
  charging.set_limit)  load_and_call charging act_charging_set_limit ;;
  charging.set_fastcharge) load_and_call charging act_charging_set_fastcharge ;;
  charging.reset)      load_and_call charging act_charging_reset ;;

  # ---- Thermal (WS2) ----
  thermal.status)      load_and_call thermal act_thermal_status ;;
  thermal.set_profile) load_and_call thermal act_thermal_set_profile ;;
  thermal.reset)       load_and_call thermal act_thermal_reset ;;

  # ---- Doze (WS3) ----
  doze.status)         load_and_call doze act_doze_status ;;
  doze.set_aggressive) load_and_call doze act_doze_set_aggressive ;;
  doze.force_idle)     load_and_call doze act_doze_force_idle ;;
  doze.reset)          load_and_call doze act_doze_reset ;;

  # ---- Wakelock (WS3) ----
  wakelock.list)       load_and_call wakelock act_wakelock_list ;;
  wakelock.block)      load_and_call wakelock act_wakelock_block ;;
  wakelock.unblock)    load_and_call wakelock act_wakelock_unblock ;;
  wakelock.status)     load_and_call wakelock act_wakelock_status ;;

  # ---- Network (WS3) ----
  network.status)      load_and_call network act_network_status ;;
  network.set_screenoff_data)   load_and_call network act_network_set_screenoff_data ;;
  network.set_screenoff_radios) load_and_call network act_network_set_screenoff_radios ;;
  network.reset)       load_and_call network act_network_reset ;;

  # ---- Screen (WS3) ----
  screen.status)       load_and_call screen act_screen_status ;;
  screen.set_refresh)  load_and_call screen act_screen_set_refresh ;;
  screen.set_resolution) load_and_call screen act_screen_set_resolution ;;
  screen.set_brightness) load_and_call screen act_screen_set_brightness ;;
  screen.reset)        load_and_call screen act_screen_reset ;;

  # ---- Bloat (WS3) ----
  bloat.list)          load_and_call bloat act_bloat_list ;;
  bloat.disable)       load_and_call bloat act_bloat_disable ;;
  bloat.enable)        load_and_call bloat act_bloat_enable ;;
  bloat.status)        load_and_call bloat act_bloat_status ;;

  # ---- Profile (WS5) ----
  profile.list)         load_and_call profile act_profile_list ;;
  profile.get_active)   load_and_call profile act_profile_get_active ;;
  profile.apply)        load_and_call profile act_profile_apply ;;
  profile.save)         load_and_call profile act_profile_save ;;
  profile.schedule_get) load_and_call profile act_profile_schedule_get ;;
  profile.schedule_set) load_and_call profile act_profile_schedule_set ;;

  # ---- System (WS1) ----
  system.probe)        act_system_probe ;;
  system.settings_get) act_system_settings_get ;;
  system.settings_set) act_system_settings_set ;;

  *) reply false 40 '{}' "unknown action" ;;
esac

# A handler must always reply. If control reaches here, something went wrong.
reply false 45 '{}' "handler produced no response"
