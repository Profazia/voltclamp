# shellcheck shell=sh
# VoltClamp — MIUI/HyperOS domain: bounded-enum power tweaks via `settings put`.
#
# Sourced by `vc` AFTER lib/. FUNCTION DEFINITIONS ONLY — no top-level side effects.
#
# Handlers:
#   domain_get_miui                -> data fragment (nested per-key {available,value,supported})
#   domain_set_miui <key> <value>  -> self-emits json_ok/json_err; key is "miui.<sub>"
#   domain_caps_miui               -> caps fragment (probe-time)
#
# These are `settings put` writes (NOT sysfs / write_node). Dispatch wildcards the
# `miui.*` prefix and routes here; THIS handler owns per-subkey validation and rejects
# any unknown subkey or out-of-range value fail-closed (zero writes). Every value is a
# hardcoded bounded enum — never a free integer (THREAT-MODEL §3.3 for thermal_profile).
#
# Key table (subkey -> settings namespace / name / allowed enum):
#   thermal_profile -> global thermal_profile      {0,1,2,3}   (0 = safe stock default)
#   speed_mode      -> system speed_mode           {0,1}       (1 = high-FPS/performance)
#   power_5g_save   -> system power_center_5g_save_mode {0,1}

miui_ns() {
  case "$1" in
    thermal_profile) printf 'global' ;;
    speed_mode|power_5g_save) printf 'system' ;;
    *) return 1 ;;
  esac
}

miui_setting() {
  case "$1" in
    thermal_profile) printf 'thermal_profile' ;;
    speed_mode) printf 'speed_mode' ;;
    power_5g_save) printf 'power_center_5g_save_mode' ;;
    *) return 1 ;;
  esac
}

miui_allowed() {
  case "$1" in
    thermal_profile) printf '0 1 2 3' ;;
    speed_mode|power_5g_save) printf '0 1' ;;
    *) return 1 ;;
  esac
}

miui_in_set() {
  case " $2 " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

# True (exit 0) when the device is MIUI / HyperOS.
miui_detected() (
  for _p in ro.miui.ui.version.name ro.mi.os.version.name ro.miui.version.code_time ro.miui.build.region; do
    _v=$("${VC_GETPROP_BIN:-getprop}" "$_p" 2>/dev/null) || _v=""
    if [ -n "$_v" ]; then exit 0; fi
  done
  exit 1
)

# Per-key read fragment: {available,value,supported}.
miui_key_json() (
  _sub=$1
  _avail=$2
  _allowed=$3
  _ns=$(miui_ns "$_sub") || _ns=""
  _sname=$(miui_setting "$_sub") || _sname=""
  _val=null
  if [ "$_avail" = true ] && [ -n "$_ns" ] && command -v "${VC_SETTINGS_BIN:-settings}" >/dev/null 2>&1; then
    _cur=$("${VC_SETTINGS_BIN:-settings}" get "$_ns" "$_sname" 2>/dev/null | tr -d '[:space:]') || _cur=""
    case "$_cur" in
      ''|null|*[!0-9]*) _val=null ;;
      *) _val=$_cur ;;
    esac
  fi
  _sup=$(printf '%s' "$_allowed" | tr ' ' '\n' | awk 'BEGIN{printf "[";f=1} NF{if(!f)printf ",";printf "%d",$1;f=0} END{printf "]"}')
  printf '{"available":%s,"value":%s,"supported":%s}' "$_avail" "$_val" "$_sup"
)

domain_get_miui() {
  if miui_detected; then _avail=true; else _avail=false; fi
  printf '{"thermal_profile":%s,"speed_mode":%s,"power_5g_save":%s}' \
    "$(miui_key_json thermal_profile "$_avail" '0 1 2 3')" \
    "$(miui_key_json speed_mode "$_avail" '0 1')" \
    "$(miui_key_json power_5g_save "$_avail" '0 1')"
}

domain_caps_miui() {
  if miui_detected; then
    printf '{"supported":true,"keys":["thermal_profile","speed_mode","power_5g_save"]}'
  else
    printf '{"supported":false,"keys":[]}'
  fi
}

domain_set_miui() {
  _key=$1
  _val=$2
  case "$_key" in
    miui.*) _sub=${_key#miui.} ;;
    *)      _sub=$_key ;;
  esac
  _ns=$(miui_ns "$_sub") || json_err 22 bad_arg "unknown miui key: $_key"
  _sname=$(miui_setting "$_sub") || json_err 22 bad_arg "unknown miui key: $_key"
  _allowed=$(miui_allowed "$_sub")
  if ! miui_in_set "$_val" "$_allowed"; then
    json_err 34 out_of_range "$_key must be one of: $_allowed"
  fi
  if ! command -v "${VC_SETTINGS_BIN:-settings}" >/dev/null 2>&1; then
    json_err 95 unsupported "settings binary unavailable; MIUI tweaks unsupported"
  fi
  _old=$("${VC_SETTINGS_BIN:-settings}" get "$_ns" "$_sname" 2>/dev/null | tr -d '[:space:]') || _old=""
  if ! "${VC_SETTINGS_BIN:-settings}" put "$_ns" "$_sname" "$_val" >/dev/null 2>&1; then
    json_err 5 internal "failed to write settings $_ns/$_sname"
  fi
  log_write "$_key" "$_old" "$_val"
  json_ok "$(printf '{"key":%s,"value":%s}' "$(json_str "$_key")" "$_val")"
}
