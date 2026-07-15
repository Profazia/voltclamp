#!/bin/sh
# bloat.sh (WS3, Engine B) — package enable/disable handlers.
#
# Actions (dispatched by engine/dispatch.sh, sourced after engine/lib/common.sh):
#   bloat.list    -> act_bloat_list       (no args)          read-only
#   bloat.status  -> act_bloat_status     {package?}         read-only
#   bloat.disable -> act_bloat_disable    {package}          mutating
#   bloat.enable  -> act_bloat_enable     {package}          mutating
#
# Arg contract:
#   package : string, MUST match ^[A-Za-z0-9._]+$ and length 1..255 (CONTRACT C7).
#
# CONTRACT C7 (CRITICAL): a server-side DENY-LIST is refused regardless of request.
# Disabling SystemUI / phone / settings / keyguard / packageinstaller / launcher /
# the root-manager package can brick the device UI, so those are hard-refused (code 42).
# No eval, no sh -c, no string-built commands: the validated package is passed as a
# single positional token to `run_cmd pm ...`.

BLOAT_PKG_MAX_LEN=255

# Reject the package name unless it is a well-formed, non-protected package.
# Emits the §2 envelope and exits (via reply) on any failure; returns only when safe.
_bloat_require_safe_pkg() {
	_bp_pkg="$1"
	_bp_len=${#_bp_pkg}
	if [ "$_bp_len" -lt 1 ] || [ "$_bp_len" -gt "$BLOAT_PKG_MAX_LEN" ]; then
		reply false 42 '{}' "invalid package name"
	fi
	case "$_bp_pkg" in
	*[!A-Za-z0-9._]*)
		reply false 42 '{}' "invalid package name"
		;;
	esac
	if _bloat_is_protected "$_bp_pkg"; then
		reply false 42 '{}' "protected package refused"
	fi
}

# Return 0 if the package is on the C7 deny-list (protected), 1 otherwise.
# Matched case-insensitively against exact ids and substring/suffix patterns.
_bloat_is_protected() {
	_bip=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
	case "$_bip" in
	com.android.systemui | com.android.systemui.plugin | \
		com.android.phone | com.android.server.telecom | \
		com.android.settings | com.android.settings.intelligence | \
		com.android.keyguard | \
		com.android.packageinstaller | com.google.android.packageinstaller | \
		com.android.launcher | com.android.launcher3 | \
		com.google.android.apps.nexuslauncher | com.sec.android.app.launcher | \
		com.topjohnwu.magisk | io.github.huskydg.magisk | \
		me.weishu.kernelsu | com.rifsxd.ksunext | io.github.a13e300.ksuwebui | \
		com.android.shell | android)
		return 0
		;;
	esac
	case "$_bip" in
	*systemui* | *launcher* | *keyguard* | *packageinstaller* | \
		*dialer* | *telephony* | *kernelsu* | *magisk* | *.telecom)
		return 0
		;;
	esac
	return 1
}

# Is a package currently disabled? (checks pm's disabled set). Echoes true/false.
_bloat_is_disabled() {
	if pm list packages -d 2>/dev/null | sed 's/^package://' | grep -qxF "$1"; then
		printf 'true'
	else
		printf 'false'
	fi
}

_bloat_pm_available() {
	command -v pm >/dev/null 2>&1
}

_bloat_dryrun_bool() {
	if dryrun; then printf 'true'; else printf 'false'; fi
}

act_bloat_list() {
	if ! _bloat_pm_available; then
		reply true 44 '{"supported":false,"packages":[]}' ""
	fi

	_bl_disabled=$(pm list packages -d 2>/dev/null | sed 's/^package://')
	_bl_all=$(pm list packages 2>/dev/null | sed 's/^package://' | sort -u)
	_bl_items=""

	_bl_oldifs=$IFS
	IFS='
'
	for _bl_pkg in $_bl_all; do
		[ -n "$_bl_pkg" ] || continue
		case "$_bl_pkg" in
		*[!A-Za-z0-9._]*) continue ;;
		esac
		if printf '%s\n' "$_bl_disabled" | grep -qxF "$_bl_pkg"; then
			_bl_dis=true
		else
			_bl_dis=false
		fi
		if _bloat_is_protected "$_bl_pkg"; then
			_bl_safe=false
		else
			_bl_safe=true
		fi
		_bl_obj=$(printf '{"pkg":%s,"label":%s,"disabled":%s,"safe":%s}' \
			"$(json_str "$_bl_pkg")" "$(json_str "$_bl_pkg")" "$_bl_dis" "$_bl_safe")
		_bl_items="${_bl_items:+$_bl_items,}$_bl_obj"
	done
	IFS=$_bl_oldifs

	reply true 0 "$(printf '{"supported":true,"packages":[%s]}' "$_bl_items")" ""
}

act_bloat_status() {
	if ! _bloat_pm_available; then
		reply true 44 '{"supported":false,"disabledCount":0}' ""
	fi

	_bs_count=$(pm list packages -d 2>/dev/null | grep -c '^package:')
	_bs_pkg=$(arg package "")

	if [ -z "$_bs_pkg" ]; then
		reply true 0 "$(printf '{"supported":true,"disabledCount":%s}' "$_bs_count")" ""
	fi

	# A single-package query is read-only, so protected packages may be inspected,
	# but the name must still be well-formed to be safe as a positional token.
	_bs_len=${#_bs_pkg}
	if [ "$_bs_len" -lt 1 ] || [ "$_bs_len" -gt "$BLOAT_PKG_MAX_LEN" ]; then
		reply false 42 '{}' "invalid package name"
	fi
	case "$_bs_pkg" in
	*[!A-Za-z0-9._]*) reply false 42 '{}' "invalid package name" ;;
	esac

	_bs_disabled=$(_bloat_is_disabled "$_bs_pkg")
	if _bloat_is_protected "$_bs_pkg"; then _bs_prot=true; else _bs_prot=false; fi

	reply true 0 "$(printf '{"supported":true,"disabledCount":%s,"package":%s,"disabled":%s,"protected":%s}' \
		"$_bs_count" "$(json_str "$_bs_pkg")" "$_bs_disabled" "$_bs_prot")" ""
}

act_bloat_disable() {
	_bd_pkg=$(arg package)
	_bloat_require_safe_pkg "$_bd_pkg"

	if ! _bloat_pm_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	_bd_rc=0
	run_cmd pm disable-user --user 0 "$_bd_pkg" >/dev/null 2>&1 || _bd_rc=$?
	if [ "$_bd_rc" -ne 0 ] && ! dryrun; then
		reply false 45 '{}' "failed to disable package"
	fi

	reply true 0 "$(printf '{"package":%s,"disabled":true,"dryRun":%s}' \
		"$(json_str "$_bd_pkg")" "$(_bloat_dryrun_bool)")" ""
}

act_bloat_enable() {
	_be_pkg=$(arg package)
	_bloat_require_safe_pkg "$_be_pkg"

	if ! _bloat_pm_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	_be_rc=0
	run_cmd pm enable "$_be_pkg" >/dev/null 2>&1 || _be_rc=$?
	if [ "$_be_rc" -ne 0 ] && ! dryrun; then
		reply false 45 '{}' "failed to enable package"
	fi

	reply true 0 "$(printf '{"package":%s,"disabled":false,"dryRun":%s}' \
		"$(json_str "$_be_pkg")" "$(_bloat_dryrun_bool)")" ""
}
