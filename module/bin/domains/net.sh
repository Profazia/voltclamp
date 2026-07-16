# shellcheck shell=sh
# VoltClamp — net domain: per-app background-data restriction + Doze control.
#
# Sourced by `vc` AFTER lib/ (core,json,validate,nodes,caps,log). This file is
# FUNCTION DEFINITIONS ONLY — zero top-level side effects.
#
# Handlers (called by dispatch with pre-validated args):
#   domain_get_net                       -> prints data fragment (dispatch wraps in json_ok)
#   domain_set_net <restrict|allow> <pkg>-> action+pkg pre-validated (pkg-name incl. live pm membership)
#   domain_doze <on|off>                 -> action pre-validated
#
# Errno convention (also the process exit code): 22=EINVAL(bad_arg/arity),
# 34=ERANGE(out_of_range), 95=EOPNOTSUPP(unsupported/not_allowlisted), 5=EIO(internal).
#
# Mechanism: prefer `cmd netpolicy` (per-uid restrict-background), fall back to
# iptables/ip6tables owner-match. Doze via `dumpsys deviceidle`. All Android tools
# come from overridable env (VC_CMD_BIN/VC_DUMPSYS_BIN/VC_IPTABLES_BIN/VC_IP6TABLES_BIN)
# with plain defaults so the test harness can stub them on PATH.

# --- capability detection ---------------------------------------------------

# Prints the active restriction mechanism: netpolicy | iptables | none
net_capability() (
  if command -v "${VC_CMD_BIN:-cmd}" >/dev/null 2>&1; then
    printf 'netpolicy'
  elif command -v "${VC_IPTABLES_BIN:-iptables}" >/dev/null 2>&1; then
    printf 'iptables'
  else
    printf 'none'
  fi
)

# Prints current doze state: on | off | unknown
net_doze_state() (
  _s=$("${VC_DUMPSYS_BIN:-dumpsys}" deviceidle get deep 2>/dev/null | tr -d '[:space:]') || _s=""
  case "$_s" in
    '') printf 'unknown' ;;
    IDLE*|SENSING|LOCATING|PRE_IDLE) printf 'on' ;;
    *) printf 'off' ;;
  esac
)

# --- uid resolution ---------------------------------------------------------

# Prints the numeric uid for a package, or empty if it cannot be resolved.
# <pkg> arrives pre-validated (pkg-name charset + installed) from dispatch.
net_pkg_uid() (
  _pkg=$1
  _uid=""
  # Preferred: `cmd package list packages -U` -> "package:com.foo uid:10123"
  _line=$("${VC_CMD_BIN:-cmd}" package list packages -U 2>/dev/null | grep -F "package:${_pkg} " | head -n1) || _line=""
  if [ -n "$_line" ]; then
    _uid=$(printf '%s' "$_line" | sed -n 's/.*[Uu][Ii][Dd]:\([0-9][0-9]*\).*/\1/p') || _uid=""
  fi
  # Fallback: dumpsys package <pkg> -> "userId=10123"
  if [ -z "$_uid" ]; then
    _uid=$("${VC_DUMPSYS_BIN:-dumpsys}" package "$_pkg" 2>/dev/null | sed -n 's/.*userId=\([0-9][0-9]*\).*/\1/p' | head -n1) || _uid=""
  fi
  printf '%s' "$_uid"
)

# --- restriction application ------------------------------------------------

net_apply_iptables() {
  _ipt_act=$1
  _ipt_uid=$2
  _ipt_rc=0
  case "$_ipt_act" in
    restrict)
      "${VC_IPTABLES_BIN:-iptables}" -w -A OUTPUT -m owner --uid-owner "$_ipt_uid" -j REJECT >/dev/null 2>&1 || _ipt_rc=1
      "${VC_IP6TABLES_BIN:-ip6tables}" -w -A OUTPUT -m owner --uid-owner "$_ipt_uid" -j REJECT >/dev/null 2>&1 || true
      ;;
    allow)
      while "${VC_IPTABLES_BIN:-iptables}" -w -D OUTPUT -m owner --uid-owner "$_ipt_uid" -j REJECT >/dev/null 2>&1; do : ; done
      while "${VC_IP6TABLES_BIN:-ip6tables}" -w -D OUTPUT -m owner --uid-owner "$_ipt_uid" -j REJECT >/dev/null 2>&1; do : ; done
      ;;
  esac
  return "$_ipt_rc"
}

net_apply() {
  _ap_act=$1
  _ap_uid=$2
  _ap_mech=$3
  case "$_ap_mech" in
    netpolicy)
      case "$_ap_act" in
        restrict) "${VC_CMD_BIN:-cmd}" netpolicy add restrict-background-blacklist "$_ap_uid" >/dev/null 2>&1 ;;
        allow)    "${VC_CMD_BIN:-cmd}" netpolicy remove restrict-background-blacklist "$_ap_uid" >/dev/null 2>&1 ;;
        *)        return 1 ;;
      esac
      ;;
    iptables)
      net_apply_iptables "$_ap_act" "$_ap_uid"
      ;;
    *)
      return 1
      ;;
  esac
}

# Prints a JSON array of packages currently on the restrict-background blacklist
# (best-effort; empty for mechanisms that cannot enumerate).
# The tr call inside deliberately maps BOTH space and tab to newline (SET2 lists
# one newline per SET1 char); the repeated newline is intentional, not a word-
# replacement mistake. Kept verbatim for stable busybox tr behaviour.
# shellcheck disable=SC2020
net_restricted_json() (
  _mech=$1
  if [ "$_mech" != netpolicy ]; then
    printf '[]'
    exit 0
  fi
  _uids=$("${VC_CMD_BIN:-cmd}" netpolicy list restrict-background-blacklist 2>/dev/null | tr ' \t' '\n\n' | grep -E '^[0-9]+$') || _uids=""
  if [ -z "$_uids" ]; then
    printf '[]'
    exit 0
  fi
  _pmap=$("${VC_CMD_BIN:-cmd}" package list packages -U 2>/dev/null) || _pmap=""
  printf '%s\n' "$_uids" | awk -v pmap="$_pmap" '
    BEGIN {
      n = split(pmap, lines, "\n")
      for (i = 1; i <= n; i++) {
        if (match(lines[i], /package:[A-Za-z0-9._]+/)) {
          pk = substr(lines[i], RSTART + 8, RLENGTH - 8)
          if (match(lines[i], /[Uu][Ii][Dd]:[0-9]+/)) {
            u = substr(lines[i], RSTART + 4, RLENGTH - 4)
            map[u] = pk
          }
        }
      }
      printf "["
      first = 1
    }
    /^[0-9]+$/ {
      name = (($0 in map) ? map[$0] : ("uid:" $0))
      if (!first) printf ","
      printf "\"%s\"", name
      first = 0
    }
    END { printf "]" }
  '
)

# --- handlers ---------------------------------------------------------------

domain_get_net() {
  _mech=$(net_capability)
  _doze=$(net_doze_state)
  if [ "$_mech" = none ]; then _avail=false; else _avail=true; fi
  _restr=$(net_restricted_json "$_mech") || _restr='[]'
  printf '{"mechanism":%s,"available":%s,"doze":%s,"restricted":%s}' \
    "$(json_str "$_mech")" "$_avail" "$(json_str "$_doze")" "$_restr"
}

domain_set_net() {
  _act=$1
  _pkg=$2
  _mech=$(net_capability)
  if [ "$_mech" = none ]; then
    json_err 95 unsupported "no network-restriction mechanism available (need cmd netpolicy or iptables)"
  fi
  _uid=$(net_pkg_uid "$_pkg") || _uid=""
  case "$_uid" in
    ''|*[!0-9]*) json_err 95 unsupported "could not resolve uid for package $_pkg" ;;
  esac
  if ! net_apply "$_act" "$_uid" "$_mech"; then
    json_err 5 internal "failed to apply net $_act for $_pkg"
  fi
  log_event net "$_act $_pkg uid=$_uid mech=$_mech"
  json_ok "$(printf '{"action":%s,"pkg":%s,"uid":%s,"mechanism":%s}' \
    "$(json_str "$_act")" "$(json_str "$_pkg")" "$_uid" "$(json_str "$_mech")")"
}

# Caps hook (probe-time): restriction mechanism + doze availability.
domain_caps_net() {
  _mech=$(net_capability)
  if [ "$_mech" = none ]; then _sup=false; else _sup=true; fi
  if command -v "${VC_DUMPSYS_BIN:-dumpsys}" >/dev/null 2>&1; then _dz=true; else _dz=false; fi
  printf '{"supported":%s,"mechanism":%s,"doze":%s}' "$_sup" "$(json_str "$_mech")" "$_dz"
}

domain_doze() {
  _act=$1
  if ! command -v "${VC_DUMPSYS_BIN:-dumpsys}" >/dev/null 2>&1; then
    json_err 95 unsupported "dumpsys not available for doze control"
  fi
  case "$_act" in
    on)  "${VC_DUMPSYS_BIN:-dumpsys}" deviceidle force-idle >/dev/null 2>&1 || json_err 5 internal "failed to force doze on" ;;
    off) "${VC_DUMPSYS_BIN:-dumpsys}" deviceidle unforce   >/dev/null 2>&1 || json_err 5 internal "failed to release forced doze" ;;
    *)   json_err 22 bad_arg "doze action must be on|off" ;;
  esac
  log_event doze "$_act"
  json_ok "$(printf '{"doze":%s}' "$(json_str "$_act")")"
}
