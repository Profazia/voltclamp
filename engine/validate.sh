# shellcheck shell=sh
# ==========================================================================
# validate.sh (WS1) — thin wrapper so the BOOT path (WS5 apply.sh / service.sh /
# scheduler) can call the SAME validators that guard a live WebUI action.
#
# CSO KEYSTONE (§9a): one validator, enforced at BOTH the live-action boundary
# AND on-read at boot. Sourcing this file sets VALIDATE_STRICT=0 and pulls in
# common.sh, so validate_int_range / validate_enum / validate_bool / validate_token
# RETURN non-zero on failure (and log) instead of emitting an envelope + exiting.
# The boot path skips + logs a failing value; it never applies it.
#
# The authoritative re-validation still happens by routing each persisted action
# THROUGH dispatch.sh (the handler validates before any effect). This file adds
# standalone predicates for pre-screening and a structural settings-file check.
# ==========================================================================

if [ -z "${MODDIR:-}" ] || [ ! -d "${MODDIR:-}" ]; then
  MODDIR=$(unset CDPATH; cd -- "$(dirname -- "$0")/.." && pwd)
fi
export MODDIR

# Boot/read mode: validators return non-zero instead of replying + exiting.
VALIDATE_STRICT=0
export VALIDATE_STRICT

# shellcheck source=engine/lib/common.sh
. "${MODDIR}/engine/lib/common.sh"

# validate_settings_file [path] — structural + anti-injection check of the
# persisted settings before the boot path trusts it (C2). Returns non-zero
# (and logs WARN) if the file is missing, not a JSON object, lacks the
# activeProfile key, or contains raw shell-injection sequences. `overrides`
# and `schedule` are treated as OPAQUE — their nested contents are not policed.
validate_settings_file() {
  _vs_f=${1:-$(settings_path)}
  if [ ! -f "$_vs_f" ]; then
    log WARN "settings file missing: $_vs_f"
    return 1
  fi
  _vs_raw=$(tr -d '\n' < "$_vs_f" 2>/dev/null)
  case "$_vs_raw" in
    '{'*'}') : ;;
    *) log WARN "settings is not a JSON object"; return 1 ;;
  esac
  # shellcheck disable=SC2016
  case "$_vs_raw" in
    *'`'*|*'$('*)
      log WARN "settings contains shell-injection sequences — refusing"
      return 1
      ;;
  esac
  if ! printf '%s' "$_vs_raw" | grep -q '"activeProfile"[[:space:]]*:'; then
    log WARN "settings missing activeProfile"
    return 1
  fi
  return 0
}
