# shellcheck shell=sh
# VoltClamp — app domain: freeze / unfreeze / hibernate installed packages.
#
# Sourced by `vc` AFTER lib/. FUNCTION DEFINITIONS ONLY — no top-level side effects.
#
# Handler (dispatch validates action enum + pkg-name incl. live pm membership):
#   domain_app <freeze|unfreeze|hibernate> <pkg>   -> self-emits json_ok/json_err
#
# Mechanism (detected, "as available"): freeze = `pm disable-user --user 0` +
# `am set-inactive true`; unfreeze = `pm enable` + `am set-inactive false`;
# hibernate = freeze + `am force-stop` (deep freeze). Tools from VC_PM_BIN/VC_AM_BIN
# (default pm/am) so the harness can stub them.
#
# Anti-brick guard: refuse to freeze/hibernate a small denylist of critical system
# packages (freezing them can soft-brick the UI/telephony). Unfreeze is always
# allowed so a mistaken freeze is recoverable.

# Critical packages that must never be frozen/hibernated (would break core UI/telephony).
app_is_protected() (
  # Intentional constant-word subject: a space-padded denylist string that the
  # pattern arms test $1 for membership against (*" $pkg "*). The constant IS
  # the data here — not a forgotten variable — so SC2194 is expected.
  # shellcheck disable=SC2194
  case " android com.android.systemui com.android.settings com.android.phone com.android.shell com.android.providers.settings com.android.keychain com.android.server.telecom com.android.systemui.plugins " in
    *" $1 "*) exit 0 ;;
    *) exit 1 ;;
  esac
)

app_freeze() {
  _fp=$1
  "${VC_PM_BIN:-pm}" disable-user --user 0 "$_fp" >/dev/null 2>&1 || return 1
  "${VC_AM_BIN:-am}" set-inactive "$_fp" true >/dev/null 2>&1 || true
  return 0
}

app_unfreeze() {
  _up=$1
  "${VC_PM_BIN:-pm}" enable "$_up" >/dev/null 2>&1 || return 1
  "${VC_AM_BIN:-am}" set-inactive "$_up" false >/dev/null 2>&1 || true
  return 0
}

app_hibernate() {
  _hp=$1
  app_freeze "$_hp" || return 1
  "${VC_AM_BIN:-am}" force-stop "$_hp" >/dev/null 2>&1 || true
  return 0
}

domain_app() {
  _act=$1
  _pkg=$2
  if ! command -v "${VC_PM_BIN:-pm}" >/dev/null 2>&1; then
    json_err 95 unsupported "pm not available for app control"
  fi
  if [ "$_act" != unfreeze ] && app_is_protected "$_pkg"; then
    json_err 22 bad_arg "refusing to freeze protected system package: $_pkg"
  fi
  case "$_act" in
    freeze)    app_freeze "$_pkg"    || json_err 5 internal "failed to freeze $_pkg" ;;
    unfreeze)  app_unfreeze "$_pkg"  || json_err 5 internal "failed to unfreeze $_pkg" ;;
    hibernate) app_hibernate "$_pkg" || json_err 5 internal "failed to hibernate $_pkg" ;;
    *)         json_err 22 bad_arg "app action must be freeze|unfreeze|hibernate" ;;
  esac
  log_event app "$_act $_pkg"
  json_ok "$(printf '{"action":%s,"pkg":%s}' "$(json_str "$_act")" "$(json_str "$_pkg")")"
}
