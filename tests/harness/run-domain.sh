#!/system/bin/sh
# VoltClamp — test-only mini-dispatcher.
#
# Mirrors how `vc` calls a domain handler: source lib/ (hardened, `set -euf`)
# then domains/*.sh, then invoke ONE function with its args and exit with its
# status. Used by tests/safety/* until BE_1's real `vc` dispatcher is wired.
#
# Required env: VC_LIBDIR, VC_DOMAINDIR (and VC_SYSFS_ROOT/VC_DATADIR/VC_MODDIR
# per CONTRACTS §1). Everything after $1 is passed verbatim to the function.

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

for _f in charge cpu gpu thermal; do
  # shellcheck source=/dev/null
  . "$VC_DOMAINDIR/$_f.sh"
done

"$@"
