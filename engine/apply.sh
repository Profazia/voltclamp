#!/system/bin/sh
# voltclamp — engine/apply.sh (WS5)
# Reads a profile and executes each actions[] entry THROUGH engine/dispatch.sh by
# ACTION_ID. It NEVER re-implements an action (DRY) — the domain handlers own all effects.
#
# NO jq / NO awk: this script runs in BOTH the busybox boot context AND the toybox WebUI
# exec context, so it only uses common.sh's pure-POSIX JSON helpers (json_field,
# json_field_raw, json_array_items) plus base64/sed/tr/printf.
#
# KEYSTONE control (CSO C2): every persisted value is RE-VALIDATED on read before it is
# ever applied. Two enforcement layers, neither duplicating handler logic:
#   L1 (owned here): structural re-validation of the persisted entry — the ACTION_ID must
#       be a member of the frozen whitelist (CONTRACT §4) and args must be a JSON object.
#       A tampered/corrupt entry is SKIPPED + logged at WARN and NEVER dispatched.
#   L2 (owned by handlers, reached via dispatch): the SAME param validators that guard a
#       live WebUI action re-check every argument. A value that fails validation makes the
#       handler return a reject code (41/42/43/60); apply.sh treats that as SKIPPED + WARN
#       and the value is never applied. One code path validates both the live boundary AND
#       the on-read-at-boot boundary.
#
# Flags:
#   --profile <id>   apply every action in config/profiles/<id>.json
#   --boot           apply ONLY the early/safe subset (charging.set_limit, charging.reset,
#                    thermal.set_profile limited to default|light|moderate, thermal.reset);
#                    everything else is deferred to service.sh (post sys.boot_completed).
#                    Extreme actions are NEVER run here.
# Idempotent. $DRYRUN is honored end-to-end (exported to dispatch); apply.sh writes nothing.
set -u

# --- resolve module dir: this script lives at $MODDIR/engine/apply.sh ------------------
SELF=$0
case "$SELF" in
  */*) ENGINE_DIR=$(cd "${SELF%/*}" && pwd) ;;
  *)   ENGINE_DIR=$(cd "$(dirname "$0")" && pwd) ;;
esac
if [ -n "${MODDIR:-}" ] && [ -d "$MODDIR" ]; then :; else MODDIR=$(cd "$ENGINE_DIR/.." && pwd); fi
export MODDIR

DISPATCH="$MODDIR/engine/dispatch.sh"
COMMON="$MODDIR/engine/lib/common.sh"
PROFILE_DIR="$MODDIR/config/profiles"
LOG_DIR="$MODDIR/log"
mkdir -p "$LOG_DIR" 2>/dev/null || true
LOG="$LOG_DIR/engine.log"

alog() {
  _line="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '?') [$1] apply: $2"
  printf '%s\n' "$_line" >>"$LOG" 2>/dev/null || true
  printf '%s\n' "$_line" >&2
}
die() { alog ERROR "$1"; exit "${2:-1}"; }

# --- shared JSON helpers (WS1 common.sh) — required to operate -------------------------
if [ -f "$COMMON" ]; then
  # shellcheck source=/dev/null
  . "$COMMON"
fi
if ! command -v json_field >/dev/null 2>&1; then
  die "common.sh JSON helpers unavailable — cannot apply" 1
fi

# --- frozen ACTION_ID whitelist (CONTRACT §4) — L1 structural re-validation ------------
ACTION_WHITELIST="
cpu.get_governors cpu.set_governor cpu.get_freqs cpu.set_max_freq cpu.set_min_freq cpu.get_cores cpu.set_core cpu.status
gpu.status gpu.set_max_freq gpu.set_min_freq gpu.set_governor
charging.status charging.set_limit charging.set_fastcharge charging.reset
thermal.status thermal.set_profile thermal.reset
doze.status doze.set_aggressive doze.force_idle doze.reset
wakelock.list wakelock.block wakelock.unblock wakelock.status
network.status network.set_screenoff_data network.set_screenoff_radios network.reset
screen.status screen.set_refresh screen.set_resolution screen.set_brightness screen.reset
bloat.list bloat.disable bloat.enable bloat.status
profile.list profile.get_active profile.apply profile.save profile.schedule_get profile.schedule_set
system.probe system.settings_get system.settings_set
"
is_whitelisted() {
  case " $(printf '%s' "$ACTION_WHITELIST" | tr '\n' ' ') " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

# --- early/safe boot subset (confirmed with WS2) --------------------------------------
boot_safe_action() {
  # $1 = id, $2 = compact args json.  return 0 if allowed pre-boot.
  case "$1" in
    charging.set_limit|charging.reset|thermal.reset) return 0 ;;
    thermal.set_profile)
      _p=$(json_field "$2" profile)
      case "$_p" in default|light|moderate) return 0 ;; *) return 1 ;; esac
      ;;
    *) return 1 ;;
  esac
}

# --- safe-mode gate (WS6 owns engine/lib/safemode.sh; fall back to a local check) ------
SAFEMODE_LIB="$MODDIR/engine/lib/safemode.sh"
if [ -f "$SAFEMODE_LIB" ]; then
  # shellcheck source=/dev/null
  . "$SAFEMODE_LIB"
fi
_modid() {
  if [ -f "$MODDIR/module.prop" ]; then
    _v=$(sed -n 's/^id=//p' "$MODDIR/module.prop" 2>/dev/null | head -n1)
    [ -n "$_v" ] && { printf '%s' "$_v"; return; }
  fi
  printf 'voltclamp'
}
in_safe_mode() {
  if command -v safe_mode_active >/dev/null 2>&1; then
    safe_mode_active && return 0 || return 1
  fi
  _id=$(_modid)
  [ -f "/sdcard/.${_id}_safe" ] && return 0
  [ -f "/storage/emulated/0/.${_id}_safe" ] && return 0
  [ -f "$MODDIR/disable" ] && return 0
  [ -f "$MODDIR/remove" ] && return 0
  return 1
}

# --- dispatch one action, classify the envelope ---------------------------------------
N_APPLIED=0; N_SKIPPED=0; N_ABSENT=0; N_FAILED=0
dispatch_action() {
  _id=$1
  _args=$2

  # L1: structural re-validation of the persisted entry.
  if ! is_whitelisted "$_id"; then
    alog WARN "skipping unknown/persisted-invalid action id '$_id' (not on whitelist)"
    N_SKIPPED=$((N_SKIPPED + 1)); return 0
  fi
  case "$_args" in
    '{'*'}') : ;;
    *)
      alog WARN "skipping '$_id': args is not a JSON object"
      N_SKIPPED=$((N_SKIPPED + 1)); return 0 ;;
  esac

  _b64=$(printf '%s' "$_args" | base64 2>/dev/null | tr -d '\n')
  if [ -z "$_b64" ]; then
    alog WARN "skipping '$_id': could not base64-encode args"
    N_SKIPPED=$((N_SKIPPED + 1)); return 0
  fi
  if [ ! -f "$DISPATCH" ]; then
    alog ERROR "dispatch.sh missing — cannot apply '$_id'"
    N_FAILED=$((N_FAILED + 1)); return 0
  fi

  # L2: route THROUGH dispatch — the handler's validators re-check every param.
  _resp=$(DRYRUN="${DRYRUN:-}" sh "$DISPATCH" "$_id" "$_b64" 2>>"$LOG")
  _code=$(json_field "$_resp" code)
  case "$_code" in
    ''|*[!0-9]*) _code=99 ;;
  esac

  case "$_code" in
    0)  alog INFO "applied '$_id'"; N_APPLIED=$((N_APPLIED + 1)) ;;
    44) alog INFO "skipped '$_id' — node absent on this device"; N_ABSENT=$((N_ABSENT + 1)) ;;
    41|42|43|60)
        alog WARN "SKIPPED '$_id' — persisted value failed re-validation (code $_code); not applied"
        N_SKIPPED=$((N_SKIPPED + 1)) ;;
    45|46)
        alog WARN "'$_id' write/revert failed (code $_code)"
        N_FAILED=$((N_FAILED + 1)) ;;
    *)
        alog WARN "'$_id' returned unexpected code $_code"
        N_FAILED=$((N_FAILED + 1)) ;;
  esac
  return 0
}

# --- arg parse ------------------------------------------------------------------------
PROFILE_ID=""
BOOT_MODE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --profile) shift; [ $# -gt 0 ] || die "--profile requires an id" 2; PROFILE_ID=$1 ;;
    --profile=*) PROFILE_ID=${1#--profile=} ;;
    --boot) BOOT_MODE=1 ;;
    *) die "unknown flag: $1" 2 ;;
  esac
  shift
done

# Fall back to the persisted active profile when none is given.
if [ -z "$PROFILE_ID" ]; then
  PROFILE_ID=$(settings_get activeProfile 2>/dev/null)
  [ -n "$PROFILE_ID" ] && [ "$PROFILE_ID" != "null" ] || PROFILE_ID="balanced"
fi
case "$PROFILE_ID" in
  *[!a-zA-Z0-9_]*|'') die "invalid profile id" 2 ;;
esac

PROFILE_FILE="$PROFILE_DIR/$PROFILE_ID.json"
[ -f "$PROFILE_FILE" ] || die "profile not found: $PROFILE_ID" 3

# --- safe-mode short-circuit ----------------------------------------------------------
if in_safe_mode; then
  alog WARN "SAFE MODE active — neutering all writes for profile '$PROFILE_ID' (escape file or module disabled)"
  printf '{"profile":"%s","applied":0,"skipped":0,"absent":0,"failed":0,"safeMode":true}\n' "$PROFILE_ID"
  exit 0
fi

if [ "$BOOT_MODE" -eq 1 ]; then
  alog INFO "boot mode: applying early-safe subset of '$PROFILE_ID'"
else
  alog INFO "applying profile '$PROFILE_ID' (dryrun=${DRYRUN:-0})"
fi

# --- iterate actions (jq/awk-free) ----------------------------------------------------
# Flatten the file to one line, pull the raw actions array, iterate one object per line.
PROFILE_RAW=$(tr -d '\n' <"$PROFILE_FILE" 2>/dev/null)
ACTIONS_RAW=$(json_field_raw "$PROFILE_RAW" actions)
case "$ACTIONS_RAW" in
  '['*']') : ;;
  *) alog WARN "profile '$PROFILE_ID' has no actions array"; ACTIONS_RAW='[]' ;;
esac

# Materialize items to a temp file so the counter updates survive (no subshell).
TMP_ACTIONS=$(mktemp 2>/dev/null || echo "$LOG_DIR/.actions.$$")
json_array_items "$ACTIONS_RAW" >"$TMP_ACTIONS" 2>/dev/null || : >"$TMP_ACTIONS"

while IFS= read -r item; do
  [ -n "$item" ] || continue
  aid=$(json_field "$item" id)
  aargs=$(json_field_raw "$item" args)
  [ -n "$aid" ] || { alog WARN "skipping action with no id"; N_SKIPPED=$((N_SKIPPED + 1)); continue; }
  case "$aargs" in '{'*'}') : ;; *) aargs='{}' ;; esac

  if [ "$BOOT_MODE" -eq 1 ] && ! boot_safe_action "$aid" "$aargs"; then
    alog INFO "deferring '$aid' to post-boot (not early-safe)"
    continue
  fi
  dispatch_action "$aid" "$aargs"
done <"$TMP_ACTIONS"

rm -f "$TMP_ACTIONS" 2>/dev/null || true

alog INFO "profile '$PROFILE_ID' done: applied=$N_APPLIED skipped=$N_SKIPPED absent=$N_ABSENT failed=$N_FAILED"
printf '{"profile":"%s","applied":%d,"skipped":%d,"absent":%d,"failed":%d,"safeMode":false}\n' \
  "$PROFILE_ID" "$N_APPLIED" "$N_SKIPPED" "$N_ABSENT" "$N_FAILED"

# Exit non-zero only on hard failures; skipped/absent are expected on heterogeneous devices.
[ "$N_FAILED" -eq 0 ]
