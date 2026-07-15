#!/system/bin/sh
# voltclamp — engine/lib/profile.sh (WS5)
# PROFILE domain handlers. Sourced by engine/dispatch.sh (WS1), which has already sourced
# common.sh and decoded the args, then calls one of the act_profile_* functions below.
#
# NO jq / NO awk (this runs in the toybox WebUI exec context). All JSON is read with
# common.sh helpers (json_field / json_field_raw / json_array_items / settings_get*),
# built with printf + json_str, and persisted via settings_put / an atomic file writer.
#
# CONTRACT §4 handler rules honored:
#   (1) read args via common.sh `arg <key>` (scalars) and `arg <key>` raw for containers;
#   (2) validate EVERY value BEFORE any effect — a bad value is rejected (code 42/60),
#       never persisted/applied;
#   (3) all persistence is atomic (settings_put for settings.json; tmp+chmod0600+mv for
#       profile files) — I own config/settings.json and config/profiles/*.json;
#   (4) NO eval, NO `sh -c "$var"`, NO unvalidated var interpolated into a path/command —
#       ids are shape-checked, string values escaped with json_str;
#   (5) every path returns via reply (§2 envelope).
#
# profile.apply NEVER re-implements a domain action: it delegates to engine/apply.sh, which
# routes each action through dispatch (DRY + the C2 keystone).

# Defensive: dispatch sources common.sh before us, but allow standalone sourcing too.
if ! command -v json_field >/dev/null 2>&1; then
  if [ -n "${MODDIR:-}" ] && [ -f "$MODDIR/engine/lib/common.sh" ]; then
    # shellcheck source=/dev/null
    . "$MODDIR/engine/lib/common.sh"
  fi
fi

# --- reply wrappers (centralized null/error convention; common.sh treats "" and null alike)
_reply_ok()  { reply true 0 "$1" null; }
_reply_err() { reply false "$1" '{}' "$2"; }

_pf_profile_dir() { printf '%s' "$MODDIR/config/profiles"; }

_pf_dryrun() {
  if command -v dryrun >/dev/null 2>&1; then dryrun; return $?; fi
  [ "${DRYRUN:-0}" = "1" ]
}

# Frozen ACTION_ID whitelist (CONTRACT §4) — validate persisted/saved action ids.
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

# HH:MM (00:00..23:59) validator (pure parameter expansion; no jq/awk).
_pf_is_hhmm() {
  case "$1" in
    [0-2][0-9]:[0-5][0-9]) : ;;
    *) return 1 ;;
  esac
  _hh=${1%%:*}; _hh=${_hh#0}; [ -z "$_hh" ] && _hh=0
  [ "$_hh" -le 23 ]
}

# Normalize a JSON/loose bool to the literal true/false.
_pf_bool() { case "$1" in 1|true|TRUE|True) printf 'true' ;; *) printf 'false' ;; esac; }

# Atomic profile-file write (tmp + chmod 0600 + mv, mount fallback). $1=path $2=content.
_pf_write_file() {
  _tmp="$1.tmp.$$"
  if printf '%s\n' "$2" >"$_tmp" 2>/dev/null; then
    chmod 0600 "$_tmp" 2>/dev/null || true
    if mv -f "$_tmp" "$1" 2>/dev/null; then return 0; fi
    if cat "$_tmp" >"$1" 2>/dev/null; then rm -f "$_tmp"; return 0; fi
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
      _raw=$(tr -d '\n' <"$_f" 2>/dev/null)
      [ -n "$_raw" ] || continue
      _id=$(json_field "$_raw" id)
      if [ -z "$_id" ]; then _base=${_f##*/}; _id=${_base%.json}; fi
      _label=$(json_field "$_raw" label); [ -n "$_label" ] || _label=$_id
      _ext=$(_pf_bool "$(json_field "$_raw" extreme)")
      _actraw=$(json_field_raw "$_raw" actions)
      _cnt=$(json_array_items "$_actraw" 2>/dev/null | grep -c '.')
      case "$_cnt" in ''|*[!0-9]*) _cnt=0 ;; esac
      _it=$(printf '{"id":%s,"label":%s,"extreme":%s,"actions":%s}' \
        "$(json_str "$_id")" "$(json_str "$_label")" "$_ext" "$_cnt")
      _items="$_items${_items:+,}$_it"
    done
  fi
  _reply_ok "$(printf '{"profiles":[%s]}' "$_items")"
}

# =======================================================================================
# profile.get_active  — args: none
# =======================================================================================
act_profile_get_active() {
  _active=$(settings_get activeProfile)
  { [ -n "$_active" ] && [ "$_active" != "null" ]; } || _active="balanced"
  _label=$_active
  _pf="$(_pf_profile_dir)/$_active.json"
  if [ -f "$_pf" ]; then
    _raw=$(tr -d '\n' <"$_pf" 2>/dev/null)
    _l=$(json_field "$_raw" label); [ -n "$_l" ] && _label=$_l
  fi
  _reply_ok "$(printf '{"activeProfile":%s,"label":%s}' "$(json_str "$_active")" "$(json_str "$_label")")"
}

# =======================================================================================
# profile.apply  — args: id (required), confirm (=1 required for extreme profiles)
# Persists activeProfile (unless dry-run), then delegates to apply.sh (DRY / keystone).
# =======================================================================================
act_profile_apply() {
  _id=$(arg id)
  case "$_id" in
    *[!a-zA-Z0-9_]*|'') _reply_err 42 "invalid profile id"; return 0 ;;
  esac
  _pf="$(_pf_profile_dir)/$_id.json"
  [ -f "$_pf" ] || { _reply_err 44 "profile not found"; return 0; }
  _raw=$(tr -d '\n' <"$_pf" 2>/dev/null)
  [ -n "$_raw" ] || { _reply_err 42 "profile file corrupt"; return 0; }

  _extreme=$(_pf_bool "$(json_field "$_raw" extreme)")
  if [ "$_extreme" = "true" ]; then
    _confirm=$(arg confirm 0)
    _ec=$(settings_get extremeConfirmed)
    if [ "$_confirm" != "1" ] || [ "$_ec" != "true" ]; then
      _reply_err 60 "extreme profile requires per-call confirm:1 and extremeConfirmed"; return 0
    fi
  fi

  # Persist the chosen profile as active (skip persistence in dry-run preview).
  if ! _pf_dryrun; then
    if ! settings_put activeProfile "$(json_str "$_id")"; then
      _reply_err 45 "could not persist active profile"; return 0
    fi
  fi

  # Delegate the actual writes. apply.sh routes each action through dispatch, which
  # re-validates every value (keystone) and honors DRYRUN. Capture its summary line.
  _summary=$(DRYRUN="${DRYRUN:-}" sh "$MODDIR/engine/apply.sh" --profile "$_id" 2>/dev/null)
  case "$_summary" in
    '{'*'}') : ;;
    *) _summary='{}' ;;
  esac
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

  _extreme_in=$(arg extreme 0)
  validate_bool "$_extreme_in"      # rejects (code 42) if not a bool
  _exj=$(_pf_bool "$_extreme_in")

  _actions=$(arg actions)
  [ -n "$_actions" ] || _actions='[]'
  case "$_actions" in '['*']') : ;; *) _reply_err 42 "actions must be a JSON array"; return 0 ;; esac

  # Validate each action structurally (id on whitelist, args is an object). Deep param
  # validation happens at apply time through dispatch (DRY).
  _tmp="$MODDIR/log/.saveitems.$$"
  mkdir -p "$MODDIR/log" 2>/dev/null || true
  json_array_items "$_actions" >"$_tmp" 2>/dev/null || : >"$_tmp"
  _n=0
  _bad=""
  while IFS= read -r _a; do
    [ -n "$_a" ] || continue
    _n=$((_n + 1))
    _aid=$(json_field "$_a" id)
    if ! _pf_action_ok "$_aid"; then _bad="action id not on whitelist"; break; fi
    _aargs=$(json_field_raw "$_a" args)
    case "$_aargs" in ''|'{'*'}') : ;; *) _bad="action args must be an object"; break ;; esac
  done <"$_tmp"
  rm -f "$_tmp" 2>/dev/null || true
  if [ -n "$_bad" ]; then _reply_err 42 "$_bad"; return 0; fi
  if [ "$_n" -gt 64 ]; then _reply_err 42 "too many actions (max 64)"; return 0; fi

  _dir=$(_pf_profile_dir); mkdir -p "$_dir" 2>/dev/null || true
  _file="$_dir/$_id.json"
  _content=$(printf '{"id":%s,"label":%s,"extreme":%s,"actions":%s}' \
    "$(json_str "$_id")" "$(json_str "$_label")" "$_exj" "$_actions")
  if ! _pf_write_file "$_file" "$_content"; then
    _reply_err 45 "could not write profile"; return 0
  fi
  _reply_ok "$(printf '{"id":%s,"saved":true}' "$(json_str "$_id")")"
}

# =======================================================================================
# profile.schedule_get  — args: none
# =======================================================================================
act_profile_schedule_get() {
  _sched=$(settings_get_raw schedule)
  case "$_sched" in '{'*'}') : ;; *) _sched='{"enabled":false,"rules":[]}' ;; esac
  _reply_ok "$_sched"
}

# =======================================================================================
# profile.schedule_set  — args: enabled (bool), rules (array of {profile,start,end,days?})
# =======================================================================================
act_profile_schedule_set() {
  _enabled=$(arg enabled "")
  if [ -z "$_enabled" ]; then _enabled=$(json_field "$(settings_get_raw schedule)" enabled); fi
  [ -n "$_enabled" ] || _enabled=false
  validate_bool "$_enabled"       # rejects (code 42) if not a bool
  _enj=$(_pf_bool "$_enabled")

  _rules=$(arg rules)
  [ -n "$_rules" ] || _rules='[]'
  case "$_rules" in '['*']') : ;; *) _reply_err 42 "rules must be a JSON array"; return 0 ;; esac

  _tmp="$MODDIR/log/.ruleitems.$$"
  mkdir -p "$MODDIR/log" 2>/dev/null || true
  json_array_items "$_rules" >"$_tmp" 2>/dev/null || : >"$_tmp"
  _n=0
  _bad=""
  while IFS= read -r _r; do
    [ -n "$_r" ] || continue
    _n=$((_n + 1))
    _rp=$(json_field "$_r" profile)
    case "$_rp" in *[!a-zA-Z0-9_]*|'') _bad="rule has invalid profile id"; break ;; esac
    if [ ! -f "$(_pf_profile_dir)/$_rp.json" ]; then _bad="rule references unknown profile"; break; fi
    _pf_is_hhmm "$(json_field "$_r" start)" || { _bad="rule start must be HH:MM"; break; }
    _pf_is_hhmm "$(json_field "$_r" end)"   || { _bad="rule end must be HH:MM"; break; }
    _draw=$(json_field_raw "$_r" days)
    case "$_draw" in
      ''|'[]') : ;;
      *)
        _dbad=0
        for _d in $(json_array_items "$_draw" 2>/dev/null); do
          case "$_d" in [0-6]) : ;; *) _dbad=1; break ;; esac
        done
        [ "$_dbad" = "0" ] || { _bad="rule days must be integers 0-6"; break; }
        ;;
    esac
  done <"$_tmp"
  rm -f "$_tmp" 2>/dev/null || true
  if [ -n "$_bad" ]; then _reply_err 42 "$_bad"; return 0; fi
  if [ "$_n" -gt 32 ]; then _reply_err 42 "too many rules (max 32)"; return 0; fi

  _frag=$(printf '{"enabled":%s,"rules":%s}' "$_enj" "$_rules")
  if ! settings_put schedule "$_frag"; then
    _reply_err 45 "could not persist schedule"; return 0
  fi
  _reply_ok "$_frag"
}
