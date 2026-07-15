# shellcheck shell=sh
# ==========================================================================
# common.sh — shared engine helpers (CONTRACT §5). Sourced by dispatch.sh,
# validate.sh, the domain libs, and the boot path. Pure POSIX sh.
#
# THE SEAM: every WebUI action and every boot re-apply flows through these
# helpers. One validator, one write path, one allowlist — enforced at BOTH
# the live boundary and on-read at boot. No eval, no `sh -c "$var"`, no
# unquoted expansion into a command or path.
# ==========================================================================

# Literal control chars used as internal delimiters (never crosses the seam).
_TAB=$(printf '\t')
_NL='
'

# Fail mode. 1 (default) = seam: a rejected value emits the envelope and exits
# (fail-closed). validate.sh flips this to 0 so the SAME validators return
# non-zero without replying, for the boot re-validate path.
VALIDATE_STRICT=${VALIDATE_STRICT:-1}

# Set true by _load_extreme_flag when settings.json marks extremeConfirmed.
EXTREME_CONFIRMED=${EXTREME_CONFIRMED:-0}

# Path allowlist: newline-separated "domain<TAB>glob-pattern" lines. WS2/WS3
# register their canonical sysfs nodes here at source time via allow_node.
_ALLOW=""

# Parsed args: _ARGS_KV holds "key<TAB>base64(value)" lines; ARGS_JSON holds
# the raw decoded compact JSON (for handlers that need nested arrays/objects).
_ARGS_KV=""
ARGS_JSON="{}"

# --------------------------------------------------------------------------
# Environment / init
# --------------------------------------------------------------------------

# resolve_moddir — set/export MODDIR from the sourcing script's own path if it
# was not already provided by the caller (dispatch/tests may preset it).
resolve_moddir() {
  if [ -n "${MODDIR:-}" ] && [ -d "${MODDIR}" ]; then
    return 0
  fi
  _rm_dir=$(unset CDPATH; cd -- "$(dirname -- "$0")" 2>/dev/null && pwd) || _rm_dir=""
  case "$_rm_dir" in
    */engine/lib) MODDIR=${_rm_dir%/engine/lib} ;;
    */engine)     MODDIR=${_rm_dir%/engine} ;;
    *)            MODDIR=$_rm_dir ;;
  esac
  export MODDIR
}

# _modid — the module id from module.prop (falls back to voltclamp).
_modid() {
  _mid=$(sed -n 's/^id=//p' "${MODDIR}/module.prop" 2>/dev/null | head -n 1)
  [ -n "$_mid" ] || _mid="voltclamp"
  printf '%s' "$_mid"
}

# engine_init — call once after MODDIR is known. Ensures the log dir, refuses
# to run on loose permissions (C4), and loads the extreme-confirm flag.
engine_init() {
  resolve_moddir
  mkdir -p "${MODDIR}/log" 2>/dev/null || true
  _check_perms
  _load_extreme_flag
}

_load_extreme_flag() {
  _le_f="${MODDIR}/config/settings.json"
  if [ -f "$_le_f" ] && grep -q '"extremeConfirmed"[[:space:]]*:[[:space:]]*true' "$_le_f" 2>/dev/null; then
    EXTREME_CONFIRMED=1
  else
    EXTREME_CONFIRMED=0
  fi
  export EXTREME_CONFIRMED
}

# --------------------------------------------------------------------------
# C4 — refuse to run on loose (world-writable) module files.
# --------------------------------------------------------------------------

# _is_world_writable <file> — 0 if the other-write bit is set.
_is_world_writable() {
  _iw_mode=$(stat -c '%a' "$1" 2>/dev/null) || return 1
  [ -n "$_iw_mode" ] || return 1
  _iw_last=${_iw_mode#"${_iw_mode%?}"}
  case "$_iw_last" in
    2|3|6|7) return 0 ;;
    *) return 1 ;;
  esac
}

_refuse_perms() {
  log ERROR "refusing to run: unsafe (world-writable) module file: $1"
  if [ "$VALIDATE_STRICT" = "1" ]; then
    reply false 50 '{}' "unsafe module permissions"
  fi
  exit 50
}

_check_perms() {
  for _cp_f in \
    "${MODDIR}/engine/dispatch.sh" \
    "${MODDIR}/engine/validate.sh" \
    "${MODDIR}/engine/lib/common.sh"; do
    [ -e "$_cp_f" ] || continue
    if _is_world_writable "$_cp_f"; then
      _refuse_perms "$_cp_f"
    fi
  done
}

# source_lib <domain> — perm-check then source engine/lib/<domain>.sh (C4).
# Returns non-zero (without exit) if the lib is simply absent, so probes and
# unsupported domains degrade gracefully.
source_lib() {
  _sl_file="${MODDIR}/engine/lib/${1}.sh"
  if [ ! -f "$_sl_file" ]; then
    log WARN "domain lib not present: ${1}"
    return 1
  fi
  if _is_world_writable "$_sl_file"; then
    _refuse_perms "$_sl_file"
  fi
  # shellcheck source=/dev/null
  . "$_sl_file"
}

# --------------------------------------------------------------------------
# Logging — stderr + $MODDIR/log/engine.log. NEVER stdout (envelope is clean).
# --------------------------------------------------------------------------
log() {
  _lg_level=$1
  shift
  _lg_ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '-')
  _lg_line="${_lg_ts} [${_lg_level}] $*"
  if [ -n "${MODDIR:-}" ] && [ -d "${MODDIR}/log" ]; then
    printf '%s\n' "$_lg_line" >> "${MODDIR}/log/engine.log" 2>/dev/null || true
  fi
  printf '%s\n' "$_lg_line" >&2
}

# --------------------------------------------------------------------------
# JSON output helpers — nobody hand-rolls escaping.
# --------------------------------------------------------------------------

# json_escape <s> — escaped but UNquoted.
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e "s/${_TAB}/\\\\t/g" | tr -d '\r'
}

# json_str <s> — a quoted, escaped JSON string.
json_str() {
  printf '"%s"' "$(json_escape "$1")"
}

# json_arr — reads LINES from stdin, emits a JSON array of quoted strings.
json_arr() {
  _ja_out="["
  _ja_first=1
  while IFS= read -r _ja_line || [ -n "$_ja_line" ]; do
    if [ "$_ja_first" = 1 ]; then _ja_first=0; else _ja_out="${_ja_out},"; fi
    _ja_out="${_ja_out}$(json_str "$_ja_line")"
  done
  printf '%s]' "$_ja_out"
}

# reply <ok> <code> <data-json> <error> — emit the §2 envelope (one line) + exit.
reply() {
  _r_ok=$1
  _r_code=$2
  _r_data=$3
  _r_err=$4
  case "$_r_ok" in
    true|1) _r_ok=true ;;
    *) _r_ok=false ;;
  esac
  [ -n "$_r_code" ] || _r_code=0
  [ -n "$_r_data" ] || _r_data='{}'
  if [ -z "$_r_err" ] || [ "$_r_err" = "null" ]; then
    _r_errj=null
  else
    _r_errj=$(json_str "$_r_err")
  fi
  printf '{"ok":%s,"code":%s,"data":%s,"error":%s}\n' \
    "$_r_ok" "$_r_code" "$_r_data" "$_r_errj"
  exit 0
}

# --------------------------------------------------------------------------
# Argument decode + access (CONTRACT §1: WebUI passes DATA, not commands).
# --------------------------------------------------------------------------

# decode_args <b64> — base64-decode + parse a flat JSON object into _ARGS_KV.
# Rejects malformed input (code 41). Nested arrays/objects are captured raw so
# handlers can read them verbatim via `arg`/ARGS_JSON.
decode_args() {
  _da_b64=$1
  if [ -z "$_da_b64" ]; then
    _ARGS_KV=""
    ARGS_JSON="{}"
    return 0
  fi
  case "$_da_b64" in
    *[!A-Za-z0-9+/=]*) _reject 41 "malformed args encoding"; return 1 ;;
  esac
  if [ "${#_da_b64}" -gt 65536 ]; then
    _reject 41 "args too large"; return 1
  fi
  _da_json=$(printf '%s' "$_da_b64" | base64 -d 2>/dev/null) || {
    _reject 41 "malformed args"; return 1
  }
  if [ -z "$_da_json" ]; then
    _reject 41 "empty args"; return 1
  fi
  # shellcheck disable=SC2034  # ARGS_JSON is read by handlers/WS5 in sourced context
  ARGS_JSON=$_da_json
  if ! _json_flat_parse "$_da_json"; then
    _reject 41 "malformed args json"; return 1
  fi
  return 0
}

# arg <key> [default] — echo the value for key (raw JSON substring for
# array/object values). Missing key -> default (or empty).
arg() {
  _a_line=$(printf '%s\n' "$_ARGS_KV" | grep -m 1 -- "^${1}${_TAB}" 2>/dev/null)
  if [ -z "$_a_line" ]; then
    printf '%s' "${2:-}"
    return 0
  fi
  _a_val=${_a_line#*"$_TAB"}
  printf '%s' "$_a_val" | base64 -d 2>/dev/null
}

# arg_json <key> [default] — semantic alias for reading container-valued args.
arg_json() {
  arg "$@"
}

# ---- flat JSON scanner (pure builtin, no awk/jq) --------------------------

_json_flat_parse() {
  _JBUF=$1
  _ARGS_KV=""
  _json_skip_ws
  _json_expect '{' || return 1
  _json_skip_ws
  case "$_JBUF" in
    '}'*) _JBUF=${_JBUF#\}}; return 0 ;;
  esac
  while : ; do
    _json_skip_ws
    _json_read_string || return 1
    _jkey=$_JSTR
    case "$_jkey" in
      ''|*[!A-Za-z0-9_]*) return 1 ;;
    esac
    _json_skip_ws
    _json_expect ':' || return 1
    _json_skip_ws
    _json_read_value || return 1
    _jvalb64=$(printf '%s' "$_JSTR" | base64 | tr -d '\n')
    _ARGS_KV="${_ARGS_KV}${_jkey}${_TAB}${_jvalb64}${_NL}"
    _json_skip_ws
    _jc=${_JBUF%"${_JBUF#?}"}
    case "$_jc" in
      ',') _JBUF=${_JBUF#,} ;;
      '}') _JBUF=${_JBUF#\}}; break ;;
      *) return 1 ;;
    esac
  done
  return 0
}

_json_skip_ws() {
  while : ; do
    _jw=${_JBUF%"${_JBUF#?}"}
    case "$_jw" in
      ' '|"$_TAB"|"$_NL") _JBUF=${_JBUF#?} ;;
      *) break ;;
    esac
  done
}

_json_expect() {
  _je=${_JBUF%"${_JBUF#?}"}
  if [ "$_je" = "$1" ]; then
    _JBUF=${_JBUF#?}
    return 0
  fi
  return 1
}

_json_read_string() {
  _je=${_JBUF%"${_JBUF#?}"}
  [ "$_je" = '"' ] || return 1
  _JBUF=${_JBUF#?}
  _JSTR=""
  while : ; do
    [ -n "$_JBUF" ] || return 1
    _jc=${_JBUF%"${_JBUF#?}"}
    _JBUF=${_JBUF#?}
    case "$_jc" in
      '"') return 0 ;;
      '\')
        [ -n "$_JBUF" ] || return 1
        _je2=${_JBUF%"${_JBUF#?}"}
        _JBUF=${_JBUF#?}
        case "$_je2" in
          n) _JSTR="${_JSTR}${_NL}" ;;
          t) _JSTR="${_JSTR}${_TAB}" ;;
          r) : ;;
          b|f) : ;;
          u) _JBUF=${_JBUF#????}; _JSTR="${_JSTR}?" ;;
          *) _JSTR="${_JSTR}${_je2}" ;;
        esac
        ;;
      *) _JSTR="${_JSTR}${_jc}" ;;
    esac
  done
}

_json_read_number() {
  _JSTR=""
  while : ; do
    _jc=${_JBUF%"${_JBUF#?}"}
    case "$_jc" in
      [0-9]|'-'|'+'|'.'|e|E) _JSTR="${_JSTR}${_jc}"; _JBUF=${_JBUF#?} ;;
      *) break ;;
    esac
  done
  [ -n "$_JSTR" ] || return 1
  return 0
}

_json_read_literal() {
  case "$_JBUF" in
    "$1"*) _JBUF=${_JBUF#"$1"}; _JSTR=$2; return 0 ;;
  esac
  return 1
}

# Capture a balanced [...] / {...} verbatim (nested containers, string-aware).
_json_read_container() {
  _jrc_acc=""
  _jrc_depth=0
  _jrc_instr=0
  while : ; do
    [ -n "$_JBUF" ] || return 1
    _jc=${_JBUF%"${_JBUF#?}"}
    _JBUF=${_JBUF#?}
    _jrc_acc="${_jrc_acc}${_jc}"
    if [ "$_jrc_instr" = 1 ]; then
      case "$_jc" in
        '\')
          [ -n "$_JBUF" ] || return 1
          _jn=${_JBUF%"${_JBUF#?}"}
          _JBUF=${_JBUF#?}
          _jrc_acc="${_jrc_acc}${_jn}"
          ;;
        '"') _jrc_instr=0 ;;
      esac
      continue
    fi
    case "$_jc" in
      '"') _jrc_instr=1 ;;
      '['|'{') _jrc_depth=$((_jrc_depth + 1)) ;;
      ']'|'}')
        _jrc_depth=$((_jrc_depth - 1))
        if [ "$_jrc_depth" -eq 0 ]; then
          _JSTR=$_jrc_acc
          return 0
        fi
        ;;
    esac
  done
}

_json_read_value() {
  _jv=${_JBUF%"${_JBUF#?}"}
  case "$_jv" in
    '"') _json_read_string ;;
    '-'|[0-9]) _json_read_number ;;
    t) _json_read_literal "true" "true" ;;
    f) _json_read_literal "false" "false" ;;
    n) _json_read_literal "null" "" ;;
    '['|'{') _json_read_container ;;
    *) return 1 ;;
  esac
}

# --------------------------------------------------------------------------
# Validators (CONTRACT §5). Fail-closed: seam mode emits code 42/41 and exits;
# boot mode (VALIDATE_STRICT=0) returns non-zero for skip-and-log.
# --------------------------------------------------------------------------

_reject() {
  log WARN "reject code=$1: $2"
  if [ "$VALIDATE_STRICT" = "1" ]; then
    reply false "$1" '{}' "$2"
  fi
  return 1
}

_is_int() {
  case "${1#-}" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

validate_int_range() {
  _vir_label=${4:-value}
  if _is_int "$1" && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; then
    return 0
  fi
  _reject 42 "${_vir_label} must be an integer in [${2},${3}]"
}

validate_enum() {
  _ve_val=$1
  _ve_label=${3:-value}
  # shellcheck disable=SC2086
  for _ve_a in $2; do
    if [ "$_ve_val" = "$_ve_a" ]; then
      return 0
    fi
  done
  _reject 42 "${_ve_label} not in allowed set"
}

validate_bool() {
  case "$1" in
    0|1|true|false) return 0 ;;
  esac
  _reject 42 "${2:-value} must be a boolean"
}

# validate_token <val> [label] — reject anything outside [A-Za-z0-9._:/-].
validate_token() {
  case "$1" in
    ''|*[!A-Za-z0-9._:/-]*) _reject 42 "${2:-value} contains illegal characters" ;;
    *) return 0 ;;
  esac
}

# require_extreme — gate an extreme action on global confirm + per-call flag.
require_extreme() {
  _rx_confirm=$(arg confirm)
  if [ "${EXTREME_CONFIRMED:-0}" = "1" ] && { [ "$_rx_confirm" = "1" ] || [ "$_rx_confirm" = "true" ]; }; then
    return 0
  fi
  reply false 60 '{}' "extreme action requires prior confirmation and per-call confirm flag"
}

# --------------------------------------------------------------------------
# Path allowlist + guarded sysfs I/O (CONTRACT §5, C5, C6-adjacent).
# --------------------------------------------------------------------------

# allow_node <domain> <glob-pattern>... — register canonical node patterns.
allow_node() {
  _an_domain=$1
  shift
  for _an_p in "$@"; do
    _ALLOW="${_ALLOW}${_an_domain}${_TAB}${_an_p}${_NL}"
  done
}

# _path_allowed <path> — 0 if absolute, no traversal, and matches a pattern.
_path_allowed() {
  case "$1" in
    /*) : ;;
    *) return 1 ;;
  esac
  case "$1" in
    *..*) return 1 ;;
  esac
  _pa_old=$IFS
  IFS=$_NL
  for _pa_entry in $_ALLOW; do
    _pa_pat=${_pa_entry#*"$_TAB"}
    # shellcheck disable=SC2254
    case "$1" in
      $_pa_pat) IFS=$_pa_old; return 0 ;;
    esac
  done
  IFS=$_pa_old
  return 1
}

# node_exists <path> — 0 iff allowlisted AND exists AND writable (not symlink).
node_exists() {
  _path_allowed "$1" || return 43
  _ne_file="${SYSFS_ROOT:-}${1}"
  [ -L "$_ne_file" ] && return 43
  [ -e "$_ne_file" ] || return 44
  [ -w "$_ne_file" ] || return 44
  return 0
}

# read_node <path> — echo trimmed value; empty + code 44 if absent/unreadable,
# code 43 if not allowlisted or the leaf is a symlink.
read_node() {
  if ! _path_allowed "$1"; then
    log WARN "read denied (not allowlisted): $1"
    return 43
  fi
  _rn_file="${SYSFS_ROOT:-}${1}"
  if [ -L "$_rn_file" ]; then
    log WARN "read denied (symlink leaf): $1"
    return 43
  fi
  [ -r "$_rn_file" ] || return 44
  _rn_val=$(cat "$_rn_file" 2>/dev/null) || return 44
  printf '%s' "$_rn_val"
  return 0
}

# write_node <path> <value> — allowlist-guarded, DRYRUN-honoring, snapshot-hooked.
# Returns 0 ok/dry-run, 43 not-allowlisted/symlink, 44 absent/not-writable,
# 45 write failed. Does NOT read-back verify (handlers own C6 read-back).
write_node() {
  _wn_path=$1
  _wn_val=$2
  if ! _path_allowed "$_wn_path"; then
    log WARN "write denied (not allowlisted): action=${ACTION_ID:-?} $_wn_path"
    return 43
  fi
  _wn_file="${SYSFS_ROOT:-}${_wn_path}"
  if [ -L "$_wn_file" ]; then
    log WARN "write denied (symlink leaf): $_wn_path"
    return 43
  fi
  if dryrun; then
    log INFO "DRYRUN write '${_wn_val}' -> ${_wn_path}"
    return 0
  fi
  [ -e "$_wn_file" ] || { log WARN "node absent, skip: $_wn_path"; return 44; }
  [ -w "$_wn_file" ] || { log WARN "node not writable, skip: $_wn_path"; return 44; }
  if command -v snapshot >/dev/null 2>&1; then
    snapshot "${ACTION_ID:-unknown}" "$_wn_path" 2>/dev/null || log WARN "snapshot failed: $_wn_path"
  fi
  if printf '%s' "$_wn_val" > "$_wn_file" 2>/dev/null; then
    log INFO "write '${_wn_val}' -> ${_wn_path}"
    return 0
  fi
  log WARN "write failed: $_wn_path"
  return 45
}

# dryrun — 0 if $DRYRUN requests a no-op preview.
dryrun() {
  case "${DRYRUN:-0}" in
    1|true|yes) return 0 ;;
    *) return 1 ;;
  esac
}

# run_cmd <argv...> — sanctioned path for STATE-CHANGING external commands
# (pm/settings/svc/wm/cmd/am/getprop/setprop/dumpsys/device_config). Allowlists
# the binary (else code 43), honors DRYRUN (logs argv, no exec), runs as ARGV
# only (never eval/sh -c), and routes the command's stdout+stderr to the log so
# it can never corrupt the single-line envelope. Returns the command's rc.
run_cmd() {
  case "$1" in
    pm|settings|svc|wm|cmd|am|getprop|setprop|dumpsys|device_config) : ;;
    *) log WARN "command not allowlisted: ${1:-?}"; return 43 ;;
  esac
  if dryrun; then
    log INFO "DRYRUN exec: $*"
    return 0
  fi
  log INFO "exec: $*"
  if [ -n "${MODDIR:-}" ] && [ -d "${MODDIR}/log" ]; then
    "$@" >> "${MODDIR}/log/engine.log" 2>&1
  else
    "$@" >/dev/null 2>&1
  fi
}

# --------------------------------------------------------------------------
# Shared jq-free / awk-free JSON readers + atomic settings writer.
# Used by system.settings_* handlers AND by WS5 (apply.sh/service.sh/daemon/
# profile.sh). One parser, one atomic write path — no external deps.
# NOTE: these operate on flattened (single-line) JSON. tr -d '\n' first.
# --------------------------------------------------------------------------

# _obj_parse <json-object> — fill _OBJ_LINES with "key<TAB>base64(rawvaluetext)"
# lines, preserving order. Save/restore the scanner globals so it is safe to
# call from inside a handler after decode_args.
_obj_parse() {
  _op_savebuf=$_JBUF
  _op_savestr=$_JSTR
  _OBJ_LINES=""
  _JBUF=$1
  _json_skip_ws
  if ! _json_expect '{'; then
    _JBUF=$_op_savebuf; _JSTR=$_op_savestr; return 1
  fi
  _json_skip_ws
  case "$_JBUF" in
    '}'*) _JBUF=$_op_savebuf; _JSTR=$_op_savestr; return 0 ;;
  esac
  while : ; do
    _json_skip_ws
    if ! _json_read_string; then
      _JBUF=$_op_savebuf; _JSTR=$_op_savestr; return 1
    fi
    _op_key=$_JSTR
    _json_skip_ws
    if ! _json_expect ':'; then
      _JBUF=$_op_savebuf; _JSTR=$_op_savestr; return 1
    fi
    _json_skip_ws
    _op_before=$_JBUF
    if ! _json_read_value; then
      _JBUF=$_op_savebuf; _JSTR=$_op_savestr; return 1
    fi
    _op_raw=${_op_before%"$_JBUF"}
    _op_b64=$(printf '%s' "$_op_raw" | base64 | tr -d '\n')
    _OBJ_LINES="${_OBJ_LINES}${_op_key}${_TAB}${_op_b64}${_NL}"
    _json_skip_ws
    _op_c=${_JBUF%"${_JBUF#?}"}
    case "$_op_c" in
      ',') _JBUF=${_JBUF#,} ;;
      '}') break ;;
      *) _JBUF=$_op_savebuf; _JSTR=$_op_savestr; return 1 ;;
    esac
  done
  _JBUF=$_op_savebuf
  _JSTR=$_op_savestr
  return 0
}

# json_field <json-object> <key> — top-level SCALAR value (outer quotes stripped).
json_field() {
  _obj_parse "$1" || return 1
  _jf_line=$(printf '%s\n' "$_OBJ_LINES" | grep -m 1 -- "^${2}${_TAB}") || true
  [ -n "$_jf_line" ] || return 1
  _jf_v=$(printf '%s' "${_jf_line#*"$_TAB"}" | base64 -d 2>/dev/null)
  case "$_jf_v" in
    '"'*'"') _jf_v=${_jf_v#\"}; _jf_v=${_jf_v%\"} ;;
  esac
  printf '%s' "$_jf_v"
}

# json_field_raw <json-object> <key> — raw JSON value verbatim (object/array/scalar).
json_field_raw() {
  _obj_parse "$1" || return 1
  _jfr_line=$(printf '%s\n' "$_OBJ_LINES" | grep -m 1 -- "^${2}${_TAB}") || true
  [ -n "$_jfr_line" ] || return 1
  printf '%s' "${_jfr_line#*"$_TAB"}" | base64 -d 2>/dev/null
}

# json_array_items <json-array> — print ONE raw element per line (flatten first).
json_array_items() {
  _ai_savebuf=$_JBUF
  _ai_savestr=$_JSTR
  _JBUF=$1
  _json_skip_ws
  if ! _json_expect '['; then
    _JBUF=$_ai_savebuf; _JSTR=$_ai_savestr; return 1
  fi
  _json_skip_ws
  case "$_JBUF" in
    ']'*) _JBUF=$_ai_savebuf; _JSTR=$_ai_savestr; return 0 ;;
  esac
  while : ; do
    _json_skip_ws
    _ai_before=$_JBUF
    if ! _json_read_value; then
      _JBUF=$_ai_savebuf; _JSTR=$_ai_savestr; return 1
    fi
    _ai_raw=${_ai_before%"$_JBUF"}
    printf '%s\n' "$_ai_raw"
    _json_skip_ws
    _ai_c=${_JBUF%"${_JBUF#?}"}
    case "$_ai_c" in
      ',') _JBUF=${_JBUF#,} ;;
      ']') break ;;
      *) _JBUF=$_ai_savebuf; _JSTR=$_ai_savestr; return 1 ;;
    esac
  done
  _JBUF=$_ai_savebuf
  _JSTR=$_ai_savestr
  return 0
}

_SETTINGS_DEFAULT='{"version":1,"activeProfile":"balanced","extremeConfirmed":false,"schedule":{"enabled":false,"rules":[]},"overrides":{}}'

settings_path() {
  printf '%s' "${MODDIR}/config/settings.json"
}

settings_ensure() {
  _se_f=$(settings_path)
  if [ ! -f "$_se_f" ]; then
    mkdir -p "${MODDIR}/config" 2>/dev/null || true
    printf '%s\n' "$_SETTINGS_DEFAULT" > "$_se_f" 2>/dev/null || return 1
    chmod 600 "$_se_f" 2>/dev/null || true
  fi
  return 0
}

settings_read() {
  _sr_f=$(settings_path)
  if [ -f "$_sr_f" ]; then
    tr -d '\n' < "$_sr_f" 2>/dev/null
  else
    printf '%s' "$_SETTINGS_DEFAULT"
  fi
}

settings_get() {
  json_field "$(settings_read)" "$1"
}

settings_get_raw() {
  json_field_raw "$(settings_read)" "$1"
}

# settings_put <key> <json-fragment> — atomic rewrite preserving order/other keys.
settings_put() {
  settings_ensure || return 1
  _sp_key=$1
  _sp_frag=$2
  if ! _obj_parse "$(settings_read)"; then
    log WARN "settings unparseable, refusing to write"
    return 1
  fi
  _sp_out="{"
  _sp_first=1
  _sp_seen=0
  _sp_old=$IFS
  IFS=$_NL
  for _sp_entry in $_OBJ_LINES; do
    _sp_k=${_sp_entry%%"$_TAB"*}
    if [ "$_sp_k" = "$_sp_key" ]; then
      _sp_v=$_sp_frag
      _sp_seen=1
    else
      _sp_v=$(printf '%s' "${_sp_entry#*"$_TAB"}" | base64 -d 2>/dev/null)
    fi
    if [ "$_sp_first" = 1 ]; then _sp_first=0; else _sp_out="${_sp_out},"; fi
    _sp_out="${_sp_out}$(json_str "$_sp_k"):${_sp_v}"
  done
  IFS=$_sp_old
  if [ "$_sp_seen" = 0 ]; then
    if [ "$_sp_first" = 1 ]; then _sp_first=0; else _sp_out="${_sp_out},"; fi
    _sp_out="${_sp_out}$(json_str "$_sp_key"):${_sp_frag}"
  fi
  _sp_out="${_sp_out}}"
  _sp_f=$(settings_path)
  _sp_tmp="${_sp_f}.tmp.$"
  if printf '%s\n' "$_sp_out" > "$_sp_tmp" 2>/dev/null; then
    chmod 600 "$_sp_tmp" 2>/dev/null || true
    if mv -f "$_sp_tmp" "$_sp_f" 2>/dev/null; then
      return 0
    fi
  fi
  rm -f "$_sp_tmp" 2>/dev/null || true
  log WARN "settings write failed"
  return 1
}
