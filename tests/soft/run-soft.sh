#!/system/bin/sh
# VoltClamp — SOFT-domain test dispatcher (BE_3).
#
# Stand-in for BE_1's real `vc` until it is wired, for the soft domains only.
# Sources lib/ (hardened, `set -euf`) then BE_3's domains, then reproduces the
# EXACT dispatch division agreed with BE_1: dispatch does subcommand-allowlist +
# arity + enum/pkg-name/charset/safe-name validation; the DOMAIN does type-validate
# + caps + clamp + write + log. Reads = fragment (wrapped here in json_ok);
# writes/actions = self-emit json_ok/json_err. Each invocation is a fresh process.
#
# Required env: VC_LIBDIR, VC_DOMAINDIR (+ CONTRACTS §1 paths). Args = a vc-style
# subcommand line, e.g. `run-soft.sh set screen.brightness 120`.

: "${VC_LIBDIR:?set VC_LIBDIR}"
: "${VC_DOMAINDIR:?set VC_DOMAINDIR}"

# shellcheck source=/dev/null
. "$VC_LIBDIR/core.sh"
# shellcheck source=/dev/null
. "$VC_LIBDIR/json.sh"
# shellcheck source=/dev/null
. "$VC_LIBDIR/validate.sh"
# shellcheck source=/dev/null
. "$VC_LIBDIR/nodes.sh"
# shellcheck source=/dev/null
. "$VC_LIBDIR/caps.sh"
# shellcheck source=/dev/null
. "$VC_LIBDIR/log.sh"

for _d in screen net app miui drain wakelock automation; do
  # shellcheck source=/dev/null
  . "$VC_DOMAINDIR/$_d.sh"
done

vc_ensure_datadir 2>/dev/null || true

_wrap_read() {
  # $1 = fragment (already valid JSON). Wrap like real dispatch does for reads.
  json_ok "$1"
}

_sub=${1:-}
if [ "$#" -ge 1 ]; then shift; fi

case "$_sub" in
  get)
    [ "$#" -eq 1 ] || json_err 22 bad_arity "get needs exactly one domain"
    case "$1" in
      screen)   _frag=$(domain_get_screen)   || json_err 5 internal "screen read failed" ;;
      net)      _frag=$(domain_get_net)       || json_err 5 internal "net read failed" ;;
      miui)     _frag=$(domain_get_miui)      || json_err 5 internal "miui read failed" ;;
      wakelock) _frag=$(domain_get_wakelock)  || json_err 5 internal "wakelock read failed" ;;
      *)        json_err 22 bad_arg "unknown or non-BE3 domain: $1" ;;
    esac
    _wrap_read "$_frag"
    ;;

  set)
    [ "$#" -eq 2 ] || json_err 22 bad_arity "set needs <key> <value>"
    case "$1" in
      screen.brightness|screen.refresh|screen.resolution) domain_set_screen "$1" "$2" ;;
      miui.*) domain_set_miui "$1" "$2" ;;
      *) json_err 22 bad_arg "unknown set key: $1" ;;
    esac
    ;;

  app)
    [ "$#" -eq 2 ] || json_err 22 bad_arity "app needs <action> <pkg>"
    validate enum "$1" freeze unfreeze hibernate || json_err 22 bad_arg "app action must be freeze|unfreeze|hibernate"
    validate pkg-name "$2" || json_err 22 bad_arg "package invalid or not installed: $2"
    domain_app "$1" "$2"
    ;;

  net)
    [ "$#" -eq 2 ] || json_err 22 bad_arity "net needs <action> <pkg>"
    validate enum "$1" restrict allow || json_err 22 bad_arg "net action must be restrict|allow"
    validate pkg-name "$2" || json_err 22 bad_arg "package invalid or not installed: $2"
    domain_set_net "$1" "$2"
    ;;

  doze)
    [ "$#" -eq 1 ] || json_err 22 bad_arity "doze needs <on|off>"
    validate enum "$1" on off || json_err 22 bad_arg "doze must be on|off"
    domain_doze "$1"
    ;;

  wakelock)
    [ "$#" -eq 2 ] || json_err 22 bad_arity "wakelock needs <action> <name>"
    validate enum "$1" block unblock || json_err 22 bad_arg "wakelock action must be block|unblock"
    case "$2" in ''|*[!A-Za-z0-9._:-]*) json_err 22 bad_arg "wakelock name has invalid characters" ;; esac
    _len_between "$2" 1 64 || json_err 22 bad_arg "wakelock name length must be 1..64"
    domain_wakelock "$1" "$2"
    ;;

  drain)
    [ "$#" -eq 0 ] || json_err 22 bad_arity "drain takes no arguments"
    _frag=$(domain_get_drain) || _frag='[]'
    _wrap_read "$_frag"
    ;;

  caps)
    [ "$#" -eq 0 ] || json_err 22 bad_arity "caps takes no arguments"
    caps_probe
    _wrap_read "$(caps_json)"
    ;;

  automation-get)
    [ "$#" -eq 0 ] || json_err 22 bad_arity "automation-get takes no arguments"
    _frag=$(automation_get) || json_err 5 internal "automation read failed"
    _wrap_read "$_frag"
    ;;

  automation-set)
    [ "$#" -eq 0 ] || json_err 22 bad_arity "automation-set takes no arguments (JSON on stdin)"
    _body=$(cat) || _body=""
    json_wellformed "$_body" || json_err 22 parse_error "request body is not well-formed JSON"
    VC_BODY_JSON=$_body
    export VC_BODY_JSON
    automation_set
    ;;

  *)
    json_err 22 bad_subcommand "unknown subcommand: ${_sub:-<none>}"
    ;;
esac
