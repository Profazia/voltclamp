# shellcheck shell=sh
# VoltClamp — wakelock domain: block / unblock kernel-exposed wakelocks.
#
# Sourced by `vc` AFTER lib/. FUNCTION DEFINITIONS ONLY — no top-level side effects.
#
# Handlers:
#   domain_get_wakelock                     -> data fragment: [{name,active,blocked}, ...]
#   domain_wakelock <block|unblock> <name>  -> self-emits json_ok/json_err
#   domain_caps_wakelock                    -> caps fragment (probe-time)
#
# Dispatch validates the action enum and charset-gates <name> ^[A-Za-z0-9._:-]{1,64}$.
# Semantics: block  -> write_node(power.wake_unlock, name)  (force-release) + record marker
#            unblock -> write_node(power.wake_lock,  name)  (re-acquire/allow) + drop marker
# Membership gate (enum-from-node, MINE): <name> must appear in the detected list =
# whitespace-split contents of the wake_lock / wake_unlock nodes. `blocked` reflects our
# recorded intent (a marker file); the kernel interface itself is action-based, not stateful.

# Concrete path for the "user asked to block this wakelock" markers.
wakelock_marker_dir() (
  printf '%s/state/wakelock-blocked' "${VC_DATADIR:-/data/adb/voltclamp}"
)

# Direct (cache-free) support probe for caps time: both nodes must resolve.
wakelock_supported() (
  _a=$(node_resolve power.wake_lock 2>/dev/null) || _a=""
  _b=$(node_resolve power.wake_unlock 2>/dev/null) || _b=""
  if [ -n "$_a" ] && [ -n "$_b" ]; then exit 0; fi
  exit 1
)

# Prints the detected wakelock names (space-separated union of both nodes).
wakelock_detected() (
  _wl=$(read_node power.wake_lock 2>/dev/null) || _wl=""
  _wu=$(read_node power.wake_unlock 2>/dev/null) || _wu=""
  printf '%s %s' "$_wl" "$_wu"
)

wakelock_is_known() {
  case " $(wakelock_detected) " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

# The tr calls below deliberately map BOTH space and tab to newline: SET2 lists
# one newline per SET1 char (space,tab), so the repeated newline is intentional,
# not a word-replacement mistake. Kept verbatim for stable busybox tr behaviour.
# shellcheck disable=SC2020
domain_get_wakelock() {
  if ! wakelock_supported; then
    printf '[]'
    return 0
  fi
  _held=$(read_node power.wake_lock 2>/dev/null | tr ' \t' '\n\n') || _held=""
  _all=$(wakelock_detected | tr ' \t' '\n\n')
  _mdir=$(wakelock_marker_dir)
  printf '%s\n' "$_all" \
    | grep -E '^[A-Za-z0-9._:-]+$' \
    | sort -u \
    | while IFS= read -r _n; do
        if printf '%s\n' "$_held" | grep -qxF "$_n"; then _a=true; else _a=false; fi
        if [ -f "$_mdir/$_n" ]; then _b=true; else _b=false; fi
        printf '%s\t%s\t%s\n' "$_n" "$_a" "$_b"
      done \
    | awk -F'\t' 'BEGIN{printf "[";f=1} {if(!f)printf ",";printf "{\"name\":\"%s\",\"active\":%s,\"blocked\":%s}",$1,$2,$3;f=0} END{printf "]"}'
}

# Same intentional space+tab -> newline mapping as domain_get_wakelock (SC2020).
# shellcheck disable=SC2020
domain_caps_wakelock() {
  if wakelock_supported; then
    _cnt=$(wakelock_detected | tr ' \t' '\n\n' | grep -cE '^[A-Za-z0-9._:-]+$') || _cnt=0
    printf '{"supported":true,"count":%s}' "$_cnt"
  else
    printf '{"supported":false,"count":0}'
  fi
}

domain_wakelock() {
  _act=$1
  _name=$2
  if ! caps_has wakelock; then
    json_err 95 unsupported "wakelock control node(s) not available on this device"
  fi
  if ! wakelock_is_known "$_name"; then
    json_err 95 unsupported "unknown wakelock '$_name' (not in the detected wakelock list)"
  fi
  _mdir=$(wakelock_marker_dir)
  case "$_act" in
    block)
      if ! write_node power.wake_unlock "$_name"; then
        json_err 95 not_allowlisted "wakelock block write rejected"
      fi
      mkdir -p "$_mdir" 2>/dev/null || true
      : > "$_mdir/$_name" 2>/dev/null || true
      ;;
    unblock)
      if ! write_node power.wake_lock "$_name"; then
        json_err 95 not_allowlisted "wakelock unblock write rejected"
      fi
      rm -f "$_mdir/$_name" 2>/dev/null || true
      ;;
    *)
      json_err 22 bad_arg "wakelock action must be block|unblock"
      ;;
  esac
  log_event wakelock "$_act $_name"
  json_ok "$(printf '{"action":%s,"name":%s}' "$(json_str "$_act")" "$(json_str "$_name")")"
}
