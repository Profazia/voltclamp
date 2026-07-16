# shellcheck shell=sh
# VoltClamp — automation config surface (read/write $VC_DATADIR/automation.json).
#
# Sourced by `vc` AFTER lib/. FUNCTION DEFINITIONS ONLY — no top-level side effects.
#
# Handlers:
#   automation_get   -> data fragment (BE_1 wraps in json_ok); missing file => valid default
#   automation_set   -> reads strict JSON on STDIN, validates EVERY field fail-closed,
#                       atomically persists, then self-emits json_ok/json_err
#
# Schema (frozen with FE_2/FE_1):
#   { "enabled": bool,
#     "schedules": [ {"id","enabled","profile","time":"HH:MM","days":[mon..sun]} ],
#     "triggers":  [ {"id","enabled","event":<enum>,"delaySec":0..3600,"profile"} ] }
#   event enum: screen-off | screen-on | charge-plugged | charge-unplugged
#
# JSON is parsed/validated with jq ONLY — never sourced/eval'd (THREAT-MODEL M2).

automation_file() (
  printf '%s/automation.json' "${VC_DATADIR:-/data/adb/voltclamp}"
)

automation_profiles_dir() (
  printf '%s/profiles' "${VC_DATADIR:-/data/adb/voltclamp}"
)

# Resolves a usable jq path. Prefers BE_1's lib resolver `_jq_bin` (VC_JQ_BIN override
# -> vendored-by-arch -> jq on PATH); falls back to a standalone probe for isolation tests.
# Returns non-zero (prints nothing) if no jq is available.
automation_jq() {
  if command -v _jq_bin >/dev/null 2>&1; then
    _jq_bin
    return $?
  fi
  if [ -n "${VC_JQ_BIN:-}" ] && command -v "${VC_JQ_BIN}" >/dev/null 2>&1; then
    printf '%s' "${VC_JQ_BIN}"
    return 0
  fi
  if command -v jq >/dev/null 2>&1; then
    printf 'jq'
    return 0
  fi
  return 1
}

# True if a profile with the given (already safe-name) exists. Canonical: <name>.json.
automation_profile_exists() (
  _d="${VC_PROFILEDIR:-$(automation_profiles_dir)}"
  if [ -f "$_d/$1.json" ]; then exit 0; fi
  exit 1
)

automation_get() {
  _file=$(automation_file)
  _jq=$(automation_jq) || _jq=""
  if [ -f "$_file" ]; then
    if [ -n "$_jq" ]; then
      _out=$("$_jq" -c '.' "$_file" 2>/dev/null) || _out=""
      if [ -n "$_out" ]; then
        printf '%s' "$_out"
        return 0
      fi
    else
      # No jq: emit the stored file verbatim (best effort).
      cat "$_file"
      return 0
    fi
  fi
  printf '{"enabled":true,"schedules":[],"triggers":[]}'
  return 0
}

automation_set() {
  _jq=$(automation_jq) || _jq=""
  if [ -z "$_jq" ]; then
    json_err 95 unsupported "JSON parser (jq) unavailable; cannot validate automation config"
  fi

  # Body arrives via VC_BODY_JSON (dispatch resolves stdin/env, size-caps, and confirms
  # it is well-formed JSON before calling us directly in the same shell).
  _input="${VC_BODY_JSON:-}"
  if [ -z "$_input" ]; then
    json_err 22 parse_error "empty automation payload (VC_BODY_JSON not set)"
  fi

  # Strict structural + field validation. error() aborts jq non-zero with a message.
  # shellcheck disable=SC2016  # $s/$t/$e/$d are jq variables, not shell expansions.
  _filter='
    def is_id:   type=="string" and test("^[A-Za-z0-9_-]{1,32}$");
    def is_prof: type=="string" and test("^[A-Za-z0-9_-]{1,32}$");
    def is_time: type=="string" and test("^([01][0-9]|2[0-3]):[0-5][0-9]$");
    def day_ok:  (["mon","tue","wed","thu","fri","sat","sun"]) as $d | all(.[]; . as $x | ($d|index($x))!=null);
    (if type!="object" then error("root must be a JSON object") else . end)
    | .enabled   = (if has("enabled") then .enabled else true end)
    | (if (.enabled|type)=="boolean" then . else error("enabled must be boolean") end)
    | .schedules = (.schedules // [])
    | .triggers  = (.triggers // [])
    | (if (.schedules|type)=="array" then . else error("schedules must be an array") end)
    | (if (.triggers|type)=="array"  then . else error("triggers must be an array") end)
    | (reduce .schedules[] as $s (.;
          (if ($s.id|is_id)                              then . else error("schedule.id must match [A-Za-z0-9_-]{1,32}") end)
        | (if (($s.enabled//true)|type)=="boolean"        then . else error("schedule.enabled must be boolean") end)
        | (if ($s.profile|is_prof)                        then . else error("schedule.profile invalid") end)
        | (if ($s.time|is_time)                           then . else error("schedule.time must be HH:MM 24h") end)
        | (if (($s.days//[])|type)=="array" and (($s.days//[])|day_ok) then . else error("schedule.days must be a subset of mon..sun") end)
      ))
    | (reduce .triggers[] as $t (.;
          (if ($t.id|is_id)                              then . else error("trigger.id must match [A-Za-z0-9_-]{1,32}") end)
        | (if (($t.enabled//true)|type)=="boolean"        then . else error("trigger.enabled must be boolean") end)
        | ($t.event as $e | if ($e|type)=="string" and ((["screen-off","screen-on","charge-plugged","charge-unplugged"])|index($e))!=null then . else error("trigger.event invalid") end)
        | (($t.delaySec//0) as $d | if ($d|type)=="number" and $d>=0 and $d<=3600 then . else error("trigger.delaySec must be 0..3600") end)
        | (if ($t.profile|is_prof)                        then . else error("trigger.profile invalid") end)
      ))
    | { enabled: .enabled,
        schedules: [ .schedules[] | { id, enabled: (.enabled // true), profile, time, days: (.days // []) } ],
        triggers:  [ .triggers[]  | { id, enabled: (.enabled // true), event, delaySec: (.delaySec // 0), profile } ] }
  '

  _errf="${VC_DATADIR:-/data/adb/voltclamp}/state/automation-set.err"
  mkdir -p "$(dirname "$_errf")" 2>/dev/null || true
  if _norm=$(printf '%s' "$_input" | "$_jq" -ce "$_filter" 2>"$_errf"); then
    rm -f "$_errf" 2>/dev/null || true
  else
    _msg=$(head -n1 "$_errf" 2>/dev/null | sed 's/^jq: error[^:]*: *//') || _msg=""
    rm -f "$_errf" 2>/dev/null || true
    if [ -z "$_msg" ]; then _msg="invalid automation config"; fi
    json_err 22 parse_error "$_msg"
  fi

  # Every referenced profile must exist (reject the whole payload otherwise).
  _profs=$(printf '%s' "$_norm" | "$_jq" -r '[.schedules[].profile, .triggers[].profile] | unique | .[]' 2>/dev/null) || _profs=""
  # Iterate in the MAIN shell (not a pipe subshell) so json_err can exit fail-closed.
  # shellcheck disable=SC2086  # profile names are safe-name (no spaces/globs); split intended.
  for _p in $_profs; do
    if ! automation_profile_exists "$_p"; then
      json_err 22 bad_arg "automation references unknown profile: $_p"
    fi
  done

  _file=$(automation_file)
  mkdir -p "$(dirname "$_file")" 2>/dev/null || true
  _tmp="${_file}.tmp.$$"
  if ! printf '%s\n' "$_norm" > "$_tmp"; then
    json_err 5 internal "failed to write temporary automation file"
  fi
  if ! mv -f "$_tmp" "$_file"; then
    rm -f "$_tmp" 2>/dev/null || true
    json_err 5 internal "failed to persist automation config"
  fi
  log_event automation "config updated (schedules+triggers)"
  json_ok "$_norm"
}
