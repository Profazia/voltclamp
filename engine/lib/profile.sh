#!/system/bin/sh
# voltclamp — engine/lib/profile.sh (WS5)
# PROFILE domain handlers. Sourced by engine/dispatch.sh (WS1), which has already sourced
# common.sh and decoded the args, then calls one of the act_profile_* functions below.
#
# CONTRACT §4 handler rules honored:
#   (1) read args via common.sh `arg <key>` (scalars) / _arg_json (nested);
#   (2) validate EVERY value with common.sh validators (validate_bool/…) or explicit checks
#       BEFORE any effect — a bad value is rejected (code 42/60), never persisted/applied;
#   (3) all persistence is atomic (tmp + chmod 0600 + mv) — I own config/settings.json and
#       config/profiles/*.json;
#   (4) NO eval, NO `sh -c "$var"`, NO unvalidated var interpolated into a path or command —
#       ids are shape-checked, JSON is built with jq -n so values are escaped;
#   (5) every path returns via reply (§2 envelope).
#
# These handlers NEVER re-implement a domain action: profile.apply delegates to
# engine/apply.sh, which routes each action through dispatch (DRY + the C2 keystone).

# ---------------------------------------------------------------------------------------
# reply wrappers — centralized so the null/error convention lives in ONE place.
#   reply <ok> <code> <data-json> <error-str>  (common.sh, WS1): data-json embedded verbatim;
#   error position takes the literal word `null` for success and a bare string otherwise
#   (common.sh JSON-quotes it).
# ---------------------------------------------------------------------------------------
_reply_ok()  { reply true 0 "$1" null; }
_reply_err() { reply false "$1" '{}' "$2"; }

_pf_settings()    { printf '%s' "$MODDIR/config/settings.json"; }
_pf_profile_dir() { printf '%s' "$MODDIR/config/profiles"; }

# Frozen ACTION_ID whitelist (CONTRACT §4) — used to validate persisted/saved action ids.
# Mirrors apply.sh; both are mine and this is a frozen contract constant.
_PF_ACTION_WHITELIST="\
cpu.get_governors cpu.set_governor cpu.get_freqs cpu.set_max_freq cpu.set_min_freq cpu.get_cores cpu.set_core cpu.status \
gpu.status gpu.set_max_freq gpu.set_min_freq gpu.set_governor \
charging.status charging.set_limit charging.set_fastcharge charging.reset \
thermal.status thermal.set_profile thermal.reset \
doze.status doze.set_aggressive doze.force_idle doze.reset \
wakelock.list wakelock.block wakelock.unblock wakelock.status \
network.status network.set_screenoff_data network.set_screenoff_radios network.reset \
screen.status screen.set_refresh screen.set_resolution screen.set_brightness screen.reset \
bloat.list bloat.disable bloat.enable bloat.status \
profile.list profile.get_active profile.apply profile.save profile.schedule_get profile.schedule_set \
system.probe system.settings_get system.settings_set"

_pf_action_ok() {
  case " $_PF_ACTION_WHITELIST " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

# Read a NESTED arg (array/object) as raw compact JSON. Robust across common.sh variants:
# prefers WS1's arg_json <key>; else falls back to a raw-args variable; else the b64 blob.
_arg_json() {
  if command -v arg_json >/dev/null 2>&1; then
    arg_json "$1" 2>/dev/null; return 0
  fi
  _raw=""
  if   [ -n "${ARGS_JSON:-}" ];  then _raw=$ARGS_JSON
  elif [ -n "${_ARGS_JSON:-}" ]; then _raw=$_ARGS_JSON
  elif [ -n "${ARGS_B64:-}" ];   then _raw=$(printf '%s' "$ARGS_B64" | base64 -d 2>/dev/null)
  elif [ -n "${_ARGS_B64:-}" ];  then _raw=$(printf '%s' "$_ARGS_B64" | base64 -d 2>/dev/null)
  fi
  [ -n "$_raw" ] || { printf ''; return 0; }
  printf '%s' "$_raw" | jq -c --arg k "$1" '(.[$k]) // empty' 2>/dev/null
}

# HH:MM (00:00..23:59) validator.
_pf_is_hhmm() {
  case "$1" in
    [0-2][0-9]:[0-5][0-9]) : ;;
    *) return 1 ;;
  esac
  _hh=${1%%:*}; _hh=${_hh#0}; [ -z "$_hh" ] && _hh=0
  [ "$_hh" -le 23 ]
}

# Atomic write of a jq-transformed settings.json (tmp + chmod 0600 + mv, mount fallback).
_pf_write_settings() {
  # args: jq program + jq flags; settings path appended. stdin: none.
  _s=$(_pf_settings); _tmp="$_s.tmp.$$"
  if jq "$@" "$_s" >"$_tmp" 2>/dev/null; then
    chmod 0600 "$_tmp" 2>/dev/null || true
    if mv -f "$_tmp" "$_s" 2>/dev/null; then return 0; fi
    if cat "$_tmp" >"$_s" 2>/dev/null; then rm -f "$_tmp"; return 0; fi
  fi
  rm -f "$_tmp" 2>/dev/null || true
  return 1
}

# =======================================================================================
# profile.list  — args: none
# =======================================================================================
act_profile_list() {
  _dir=$(_pf_profile_dir)
  _items=""
  if [ -d "$_dir" ]; then
    for _f in "$_dir"/*.json; do
      [ -f "$_f" ] || continue
      _it=$(jq -c '{id:(.id // (input_filename|split("/")|last|rtrimstr(".json"))),
                    label:(.label // .id // "?"),
                    extreme:(.extreme // false),
                    actions:((.actions // []) | length)}' "$_f" 2>/dev/null) || continue
      [ -n "$_it" ] || continue
      _items="$_items${_items:+,}$_it"
    done
  fi
  _reply_ok "$(printf '{"profiles":[%s]}' "$_items")"
}

# =======================================================================================
# profile.get_active  — args: none
# =======================================================================================
act_profile_get_active() {
  _s=$(_pf_settings)
  _active=$(jq -r '.activeProfile // "balanced"' "$_s" 2>/dev/null)
  { [ -n "$_active" ] && [ "$_active" != "null" ]; } || _active="balanced"
  _label=$(jq -r '.label // .id // empty' "$(_pf_profile_dir)/$_active.json" 2>/dev/null)
  [ -n "$_label" ] || _label="$_active"
  _reply_ok "$(jq -nc --arg a "$_active" --arg l "$_label" '{activeProfile:$a,label:$l}')"
}

# =======================================================================================
# profile.apply  — args: id (required), confirm (required =1 for extreme profiles)
# Persists activeProfile (unless dry-run), then delegates to apply.sh (DRY / keystone).
# =======================================================================================
act_profile_apply() {
  _id=$(arg id)
  case "$_id" in
    *[!a-zA-Z0-9_]*|'') _reply_err 42 "invalid profile id"; return 0 ;;
  esac
  _pf="$(_pf_profile_dir)/$_id.json"
  [ -f "$_pf" ] || { _reply_err 44 "profile not found"; return 0; }
  if ! jq -e . "$_pf" >/dev/null 2>&1; then _reply_err 42 "profile file corrupt"; return 0; fi

  _extreme=$(jq -r '.extreme // false' "$_pf" 2>/dev/null)
  if [ "$_extreme" = "true" ]; then
    _confirm=$(arg confirm 0)
    _ec=$(jq -r '.extremeConfirmed // false' "$(_pf_settings)" 2>/dev/null)
    if [ "$_confirm" != "1" ] || [ "$_ec" != "true" ]; then
      _reply_err 60 "extreme profile requires per-call confirm:1 and extremeConfirmed"; return 0
    fi
  fi

  # Persist the chosen profile as active (skip persistence in dry-run preview).
  if ! dryrun; then
    if ! _pf_write_settings --arg a "$_id" '.activeProfile = $a'; then
      _reply_err 45 "could not persist active profile"; return 0
    fi
  fi

  # Delegate the actual writes. apply.sh routes each action through dispatch, which
  # re-validates every value (keystone) and honors DRYRUN. Capture its summary line.
  _summary=$(DRYRUN="${DRYRUN:-}" sh "$MODDIR/engine/apply.sh" --profile "$_id" 2>/dev/null)
  if ! printf '%s' "$_summary" | jq -e . >/dev/null 2>&1; then _summary='{}'; fi
  _reply_ok "$_summary"
}

# =======================================================================================
# profile.save  — args: id (custom_*), label, extreme (bool), actions (array of {id,args})
# =======================================================================================
act_profile_save() {
  _id=$(arg id)
  case "$_id" in
    custom_[a-z0-9_]*) : ;;
    *) _reply_err 42 "profile id must match custom_<name> (a-z0-9_)"; return 0 ;;
  esac
  if [ "${#_id}" -gt 64 ]; then _reply_err 42 "profile id too long"; return 0; fi

  _label=$(arg label "$_id")
  _label=$(printf '%s' "$_label" | cut -c1-48)

  _extreme=$(arg extreme 0)
  validate_bool "$_extreme"    # rejects (code 42) if not a bool
  case "$_extreme" in 1|true) _exj=true ;; *) _exj=false ;; esac

  _actions=$(_arg_json actions)
  [ -n "$_actions" ] || _actions='[]'
  if ! printf '%s' "$_actions" | jq -e 'type=="array"' >/dev/null 2>&1; then
    _reply_err 42 "actions must be an array"; return 0
  fi
  _n=$(printf '%s' "$_actions" | jq 'length' 2>/dev/null); case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
  if [ "$_n" -gt 64 ]; then _reply_err 42 "too many actions (max 64)"; return 0; fi

  _i=0
  while [ "$_i" -lt "$_n" ]; do
    _a=$(printf '%s' "$_actions" | jq -c ".[$_i]" 2>/dev/null)
    _aid=$(printf '%s' "$_a" | jq -r '.id // ""' 2>/dev/null)
    if ! _pf_action_ok "$_aid"; then _reply_err 42 "action id not on whitelist"; return 0; fi
    if ! printf '%s' "$_a" | jq -e '(.args // {}) | type=="object"' >/dev/null 2>&1; then
      _reply_err 42 "action args must be an object"; return 0
    fi
    _i=$((_i + 1))
  done

  _dir=$(_pf_profile_dir); mkdir -p "$_dir" 2>/dev/null || true
  _file="$_dir/$_id.json"; _tmp="$_file.tmp.$$"
  if jq -nc --arg id "$_id" --arg label "$_label" --argjson extreme "$_exj" --argjson actions "$_actions" \
       '{id:$id,label:$label,extreme:$extreme,actions:$actions}' >"$_tmp" 2>/dev/null; then
    chmod 0600 "$_tmp" 2>/dev/null || true
    if ! mv -f "$_tmp" "$_file" 2>/dev/null; then
      if ! { cat "$_tmp" >"$_file" 2>/dev/null && rm -f "$_tmp"; }; then
        rm -f "$_tmp" 2>/dev/null; _reply_err 45 "could not write profile"; return 0
      fi
    fi
  else
    rm -f "$_tmp" 2>/dev/null; _reply_err 45 "could not build profile JSON"; return 0
  fi

  _reply_ok "$(jq -nc --arg id "$_id" '{id:$id,saved:true}')"
}

# =======================================================================================
# profile.schedule_get  — args: none
# =======================================================================================
act_profile_schedule_get() {
  _s=$(_pf_settings)
  _sched=$(jq -c '.schedule // {enabled:false,rules:[]}' "$_s" 2>/dev/null)
  [ -n "$_sched" ] || _sched='{"enabled":false,"rules":[]}'
  _reply_ok "$_sched"
}

# =======================================================================================
# profile.schedule_set  — args: enabled (bool), rules (array of {profile,start,end,days?})
# =======================================================================================
act_profile_schedule_set() {
  _s=$(_pf_settings)

  _enabled=$(arg enabled "")
  if [ -z "$_enabled" ]; then _enabled=$(jq -r '.schedule.enabled // false' "$_s" 2>/dev/null); fi
  validate_bool "$_enabled"    # rejects (code 42) if not a bool
  case "$_enabled" in 1|true) _enj=true ;; *) _enj=false ;; esac

  _rules=$(_arg_json rules)
  [ -n "$_rules" ] || _rules='[]'
  if ! printf '%s' "$_rules" | jq -e 'type=="array"' >/dev/null 2>&1; then
    _reply_err 42 "rules must be an array"; return 0
  fi
  _n=$(printf '%s' "$_rules" | jq 'length' 2>/dev/null); case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
  if [ "$_n" -gt 32 ]; then _reply_err 42 "too many rules (max 32)"; return 0; fi

  _i=0
  while [ "$_i" -lt "$_n" ]; do
    _r=$(printf '%s' "$_rules" | jq -c ".[$_i]" 2>/dev/null)
    _rp=$(printf '%s' "$_r" | jq -r '.profile // ""' 2>/dev/null)
    case "$_rp" in *[!a-zA-Z0-9_]*|'') _reply_err 42 "rule has invalid profile id"; return 0 ;; esac
    [ -f "$(_pf_profile_dir)/$_rp.json" ] || { _reply_err 42 "rule references unknown profile"; return 0; }
    _rs=$(printf '%s' "$_r" | jq -r '.start // ""' 2>/dev/null)
    _re=$(printf '%s' "$_r" | jq -r '.end // ""' 2>/dev/null)
    _pf_is_hhmm "$_rs" || { _reply_err 42 "rule start must be HH:MM"; return 0; }
    _pf_is_hhmm "$_re" || { _reply_err 42 "rule end must be HH:MM"; return 0; }
    if ! printf '%s' "$_r" | jq -e '((.days // [0,1,2,3,4,5,6]) | type=="array" and all(.[]; (type=="number") and . >= 0 and . <= 6))' >/dev/null 2>&1; then
      _reply_err 42 "rule days must be an array of ints 0-6"; return 0
    fi
    _i=$((_i + 1))
  done

  if ! _pf_write_settings --argjson en "$_enj" --argjson ru "$_rules" '.schedule = {enabled:$en, rules:$ru}'; then
    _reply_err 45 "could not persist schedule"; return 0
  fi
  _reply_ok "$(jq -nc --argjson en "$_enj" --argjson ru "$_rules" '{enabled:$en,rules:$ru}')"
}
