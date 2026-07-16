# shellcheck shell=sh
# VoltClamp — screen domain: refresh rate, resolution, backlight brightness.
#
# Sourced by `vc` AFTER lib/. FUNCTION DEFINITIONS ONLY — no top-level side effects.
#
# Handlers:
#   domain_get_screen                  -> data fragment (dispatch wraps in json_ok)
#   domain_set_screen <key> <value>    -> self-emits json_ok/json_err
#     keys: screen.brightness | screen.refresh | screen.resolution
#
# Mechanisms:
#   brightness -> sysfs backlight node via write_node/read_node (caps: screen_brightness),
#                 uint clamped to [1, max_brightness] read from the device's own node.
#   refresh    -> `settings put system peak/min_refresh_rate` (VC_SETTINGS_BIN); value
#                 must be a member of the supported-mode set discovered from dumpsys display.
#   resolution -> `wm size WxH` (VC_WM_BIN); WxH must match ^[0-9]{3,5}x[0-9]{3,5}$ AND be a
#                 member of the panel mode allowlist discovered from dumpsys display / wm.
# Everything is capability-gated; unsupported sub-features report available:false.

# ---------------------------------------------------------------------------
# Small set-membership helper (no globbing surprises; set -e safe).
screen_in_set() {
  case " $2 " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

# --- refresh discovery ------------------------------------------------------

# Prints supported refresh rates (integer Hz), one per line, sorted+unique.
# Falls back to "60" when nothing can be discovered.
screen_refresh_modes() (
  _raw=$("${VC_DUMPSYS_BIN:-dumpsys}" display 2>/dev/null) || _raw=""
  _rates=$(printf '%s\n' "$_raw" | grep -oE 'fps=[0-9]+' | sed 's/fps=//') || _rates=""
  if [ -z "$_rates" ]; then
    _rates=$(printf '%s\n' "$_raw" | grep -oE '@ *[0-9]+(\.[0-9]+)? *Hz' | grep -oE '[0-9]+' | head -n 40) || _rates=""
  fi
  if [ -z "$_rates" ]; then
    printf '60\n'
    exit 0
  fi
  printf '%s\n' "$_rates" | sort -n -u
)

screen_refresh_supported_json() (
  screen_refresh_modes | awk 'BEGIN{printf "[";f=1} NF{if(!f)printf ",";printf "%d",$1;f=0} END{printf "]"}'
)

# --- resolution discovery ---------------------------------------------------

# Prints the current display resolution as WxH (override preferred over physical), or empty.
screen_current_resolution() (
  _out=$("${VC_WM_BIN:-wm}" size 2>/dev/null) || _out=""
  _ov=$(printf '%s\n' "$_out" | sed -n 's/.*Override size: *\([0-9][0-9]*x[0-9][0-9]*\).*/\1/p' | head -n1) || _ov=""
  if [ -n "$_ov" ]; then
    printf '%s' "$_ov"
    exit 0
  fi
  _ph=$(printf '%s\n' "$_out" | sed -n 's/.*Physical size: *\([0-9][0-9]*x[0-9][0-9]*\).*/\1/p' | head -n1) || _ph=""
  printf '%s' "$_ph"
)

# Prints supported resolutions as WxH, one per line, sorted+unique.
screen_resolution_modes() (
  _raw=$("${VC_DUMPSYS_BIN:-dumpsys}" display 2>/dev/null) || _raw=""
  _modes=$(printf '%s\n' "$_raw" | grep -oE 'width=[0-9]+, height=[0-9]+' | sed 's/width=\([0-9]*\), height=\([0-9]*\)/\1x\2/') || _modes=""
  _cur=$(screen_current_resolution) || _cur=""
  {
    if [ -n "$_modes" ]; then printf '%s\n' "$_modes"; fi
    if [ -n "$_cur" ]; then printf '%s\n' "$_cur"; fi
  } | grep -E '^[0-9]{3,5}x[0-9]{3,5}$' | sort -u
)

screen_resolution_supported_json() (
  _list=$(screen_resolution_modes) || _list=""
  if [ -z "$_list" ]; then
    printf '[]'
    exit 0
  fi
  printf '%s\n' "$_list" | awk 'BEGIN{printf "[";f=1} NF{if(!f)printf ",";printf "\"%s\"",$1;f=0} END{printf "]"}'
)

# --- read fragments ---------------------------------------------------------

screen_get_brightness_json() (
  if caps_has screen_brightness; then
    _cur=$(read_node screen.brightness 2>/dev/null) || _cur=""
    _max=$(read_node screen.brightness_max 2>/dev/null) || _max=""
    case "$_cur" in ''|*[!0-9]*) _cur=null ;; esac
    case "$_max" in ''|*[!0-9]*) _max=null ;; esac
    printf '{"available":true,"value":%s,"min":1,"max":%s}' "$_cur" "$_max"
  else
    printf '{"available":false,"value":null,"min":null,"max":null}'
  fi
)

screen_get_refresh_json() (
  if command -v "${VC_SETTINGS_BIN:-settings}" >/dev/null 2>&1; then
    _cur=$("${VC_SETTINGS_BIN:-settings}" get system peak_refresh_rate 2>/dev/null | tr -d '[:space:]') || _cur=""
    case "$_cur" in
      ''|null|*[!0-9.]*) _cur=null ;;
      *) _cur=${_cur%.*}; if [ -z "$_cur" ]; then _cur=null; fi ;;
    esac
    printf '{"available":true,"value":%s,"supported":%s}' "$_cur" "$(screen_refresh_supported_json)"
  else
    printf '{"available":false,"value":null,"supported":[]}'
  fi
)

screen_get_resolution_json() (
  if command -v "${VC_WM_BIN:-wm}" >/dev/null 2>&1; then
    _cur=$(screen_current_resolution) || _cur=""
    if [ -z "$_cur" ]; then _curj=null; else _curj=$(json_str "$_cur"); fi
    printf '{"available":true,"value":%s,"supported":%s}' "$_curj" "$(screen_resolution_supported_json)"
  else
    printf '{"available":false,"value":null,"supported":[]}'
  fi
)

domain_get_screen() {
  printf '{"brightness":%s,"refresh":%s,"resolution":%s}' \
    "$(screen_get_brightness_json)" \
    "$(screen_get_refresh_json)" \
    "$(screen_get_resolution_json)"
}

# --- write handlers ---------------------------------------------------------

screen_set_brightness() {
  _v=$1
  if ! caps_has screen_brightness; then
    json_err 95 unsupported "screen brightness node not available on this device"
  fi
  if ! validate uint "$_v"; then
    json_err 22 bad_arg "brightness must be a non-negative integer"
  fi
  _max=$(read_node screen.brightness_max 2>/dev/null) || _max=""
  case "$_max" in
    ''|*[!0-9]*) json_err 95 unsupported "cannot read max_brightness node" ;;
  esac
  _clamped=$(clamp_uint "$_v" 1 "$_max") || json_err 5 internal "brightness clamp failed"
  _old=$(read_node screen.brightness 2>/dev/null) || _old=""
  if ! write_node screen.brightness "$_clamped"; then
    json_err 95 not_allowlisted "brightness write rejected by write_node"
  fi
  log_write screen.brightness "$_old" "$_clamped"
  json_ok "$(printf '{"key":%s,"value":%s}' "$(json_str screen.brightness)" "$_clamped")"
}

screen_set_refresh() {
  _v=$1
  if ! command -v "${VC_SETTINGS_BIN:-settings}" >/dev/null 2>&1; then
    json_err 95 unsupported "settings binary unavailable; screen refresh unsupported"
  fi
  if ! validate uint "$_v"; then
    json_err 22 bad_arg "refresh must be an integer Hz value"
  fi
  _sup=$(screen_refresh_modes | tr '\n' ' ')
  if ! screen_in_set "$_v" "$_sup"; then
    json_err 34 out_of_range "refresh ${_v}Hz not in supported modes: ${_sup}"
  fi
  _old=$("${VC_SETTINGS_BIN:-settings}" get system peak_refresh_rate 2>/dev/null | tr -d '[:space:]') || _old=""
  if ! "${VC_SETTINGS_BIN:-settings}" put system peak_refresh_rate "$_v" >/dev/null 2>&1; then
    json_err 5 internal "failed to write peak_refresh_rate"
  fi
  "${VC_SETTINGS_BIN:-settings}" put system min_refresh_rate "$_v" >/dev/null 2>&1 || true
  log_write screen.refresh "$_old" "$_v"
  json_ok "$(printf '{"key":%s,"value":%s}' "$(json_str screen.refresh)" "$_v")"
}

screen_set_resolution() {
  _v=$1
  if ! command -v "${VC_WM_BIN:-wm}" >/dev/null 2>&1; then
    json_err 95 unsupported "wm binary unavailable; screen resolution unsupported"
  fi
  if ! printf '%s' "$_v" | grep -qE '^[0-9]{3,5}x[0-9]{3,5}$'; then
    json_err 22 bad_arg "resolution must look like WIDTHxHEIGHT (e.g. 1080x2400)"
  fi
  _sup=$(screen_resolution_modes | tr '\n' ' ')
  if ! screen_in_set "$_v" "$_sup"; then
    json_err 34 out_of_range "resolution $_v is not a supported panel mode: ${_sup}"
  fi
  _old=$(screen_current_resolution) || _old=""
  if ! "${VC_WM_BIN:-wm}" size "$_v" >/dev/null 2>&1; then
    json_err 5 internal "failed to set display resolution"
  fi
  log_write screen.resolution "$_old" "$_v"
  json_ok "$(printf '{"key":%s,"value":%s}' "$(json_str screen.resolution)" "$(json_str "$_v")")"
}

# Caps hook (probe-time): device-discovered refresh/resolution/brightness capability.
# refresh.modes / resolution.modes reuse the SAME discovery functions the set handlers
# validate against, so caps.modes == the accepted allowlist by construction (M6).
domain_caps_screen() {
  _bpath=$(node_resolve screen.brightness 2>/dev/null) || _bpath=""
  if [ -n "$_bpath" ]; then
    _bsup=true
    _bmax=$(read_node screen.brightness_max 2>/dev/null) || _bmax=""
    case "$_bmax" in ''|*[!0-9]*) _bmax=null ;; esac
  else
    _bsup=false
    _bmax=null
  fi
  if command -v "${VC_SETTINGS_BIN:-settings}" >/dev/null 2>&1; then
    _rsup=true
    _rmodes=$(screen_refresh_supported_json)
  else
    _rsup=false
    _rmodes='[]'
  fi
  if command -v "${VC_WM_BIN:-wm}" >/dev/null 2>&1; then
    _xsup=true
    _xmodes=$(screen_resolution_supported_json)
  else
    _xsup=false
    _xmodes='[]'
  fi
  if [ "$_bsup" = true ] || [ "$_rsup" = true ] || [ "$_xsup" = true ]; then _sup=true; else _sup=false; fi
  printf '{"supported":%s,"brightness":{"supported":%s,"min":1,"max":%s},"refresh":{"supported":%s,"modes":%s},"resolution":{"supported":%s,"modes":%s}}' \
    "$_sup" "$_bsup" "$_bmax" "$_rsup" "$_rmodes" "$_xsup" "$_xmodes"
}

domain_set_screen() {
  _key=$1
  _val=$2
  case "$_key" in
    screen.brightness|brightness) screen_set_brightness "$_val" ;;
    screen.refresh|refresh)       screen_set_refresh "$_val" ;;
    screen.resolution|resolution) screen_set_resolution "$_val" ;;
    *) json_err 22 bad_arg "unknown screen key: $_key" ;;
  esac
}
