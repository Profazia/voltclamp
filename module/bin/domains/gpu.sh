# shellcheck shell=sh
# VoltClamp — domains/gpu.sh  (THREAT-MODEL §3.4 capability-gated)
#
# Sourced by `vc` after lib/. FUNCTION DEFINITIONS ONLY — no top-level side
# effects. Uses BE_1's logical ids (node_resolve knows gpu.max/min/gov and
# gpu.avail_freq/gpu.avail_gov; the layout — kgsl vs devfreq — is resolved
# inside the lib, so this file is layout-agnostic).
#
# Exposes:
#   domain_get_gpu               -> bare data fragment + return 0 (dispatch wraps)
#   domain_set_gpu <key> <value> -> self-emits json_ok/json_err
#
# Keys:
#   gpu.maxfreq  uint-clamped -> snap to gpu.avail_freq; preserve min<=max
#   gpu.governor enum-from-node gpu.avail_gov
#
# Capability: caps_has gpufreq (freq control), caps_has gpu_gov (governor).
# Missing node => feature disabled (never a best guess).

_gpu_is_uint() {
  case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac
}

_gpu_json_uint_array() {
  _out=''
  for _x in $1; do
    case "$_x" in ''|*[!0-9]*) continue ;; esac
    if [ -z "$_out" ]; then _out=$_x; else _out="$_out,$_x"; fi
  done
  printf '[%s]' "$_out"
}

_gpu_json_str_array() {
  _out=''
  for _x in $1; do
    _e=$(json_str "$_x")
    if [ -z "$_out" ]; then _out=$_e; else _out="$_out,$_e"; fi
  done
  printf '[%s]' "$_out"
}

# ---------------------------------------------------------------------------
# SET
# ---------------------------------------------------------------------------

domain_set_gpu() {
  _key=$1
  _val=$2
  case "$_key" in
    gpu.maxfreq)  _gpu_set_maxfreq "$_val" ;;
    gpu.governor) _gpu_set_governor "$_val" ;;
    *) json_err 22 bad_arg "unknown gpu key" ;;
  esac
}

_gpu_set_maxfreq() {
  _req=$1
  validate uint "$_req" || json_err 22 bad_arg "gpu.maxfreq must be an unsigned integer (kHz)"
  caps_has gpufreq || json_err 95 unsupported "GPU frequency control not supported"

  _avail=$(read_node gpu.avail_freq 2>/dev/null || echo '')
  [ -n "$_avail" ] || json_err 95 unsupported "no GPU available-frequency list"
  _snapped=$(snap_to_set "$_req" "$_avail") || json_err 34 out_of_range "requested GPU frequency not in the available set"
  _gpu_is_uint "$_snapped" || json_err 34 out_of_range "requested GPU frequency not in the available set"

  # Preserve min <= max: if the new max drops below the current min, lower min
  # first so the pair is never inverted.
  _curmin=$(read_node gpu.min 2>/dev/null || echo '')
  if _gpu_is_uint "$_curmin" && [ "$_snapped" -lt "$_curmin" ]; then
    _oldmin=$(read_node gpu.min 2>/dev/null || echo '')
    if write_node gpu.min "$_snapped"; then
      log_write "gpu.minfreq" "$_oldmin" "$_snapped"
    fi
  fi

  _oldmax=$(read_node gpu.max 2>/dev/null || echo '')
  write_node gpu.max "$_snapped" || json_err 70 internal "failed to write GPU max frequency"
  log_write "gpu.maxfreq" "$_oldmax" "$_snapped"
  json_ok "$(printf '{"key":"gpu.maxfreq","value":%s,"applied":true}' "$_snapped")"
}

_gpu_set_governor() {
  _gov=$1
  caps_has gpu_gov || json_err 95 unsupported "GPU governor control not supported"
  _agpath=$(node_resolve gpu.avail_gov 2>/dev/null || echo '')
  [ -n "$_agpath" ] || json_err 95 unsupported "no GPU available-governor list"
  validate enum-from-node "$_gov" "$_agpath" || json_err 34 out_of_range "GPU governor not in the available set"

  _old=$(read_node gpu.gov 2>/dev/null || echo '')
  write_node gpu.gov "$_gov" || json_err 70 internal "failed to write GPU governor"
  log_write "gpu.governor" "$_old" "$_gov"
  json_ok "$(printf '{"key":"gpu.governor","value":%s,"applied":true}' "$(json_str "$_gov")")"
}

# ---------------------------------------------------------------------------
# GET (bare fragment + return 0)
# ---------------------------------------------------------------------------

domain_get_gpu() {
  if ! caps_has gpufreq; then
    printf '%s\n' '{"supported":false}'
    return 0
  fi

  _max=$(read_node gpu.max 2>/dev/null || echo 0)
  _min=$(read_node gpu.min 2>/dev/null || echo 0)
  _gov=$(read_node gpu.gov 2>/dev/null || echo '')
  _af=$(read_node gpu.avail_freq 2>/dev/null || echo '')
  _ag=$(read_node gpu.avail_gov 2>/dev/null || echo '')
  _gpu_is_uint "$_max" || _max=0
  _gpu_is_uint "$_min" || _min=0

  # Current frequency: derive the cur_freq sibling from the resolved max path.
  _cur=0
  _maxpath=$(node_resolve gpu.max 2>/dev/null || echo '')
  if [ -n "$_maxpath" ]; then
    _dir=${_maxpath%/*}
    _cur=$(read_node "$_dir/cur_freq" 2>/dev/null || read_node "$_dir/gpuclk" 2>/dev/null || echo 0)
    _gpu_is_uint "$_cur" || _cur=0
  fi

  printf '{"supported":true,"curFreq":%s,"minFreq":%s,"maxFreq":%s,"governor":%s,"availFreqs":%s,"availGovernors":%s}\n' \
    "$_cur" "$_min" "$_max" "$(json_str "$_gov")" \
    "$(_gpu_json_uint_array "$_af")" "$(_gpu_json_str_array "$_ag")"
  return 0
}
