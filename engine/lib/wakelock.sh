#!/bin/sh
# wakelock.sh (WS3, Engine B) — wakelock inspection and blocking handlers.
#
# Actions (dispatched by engine/dispatch.sh, sourced after engine/lib/common.sh):
#   wakelock.list    -> act_wakelock_list    (no args)   read-only
#   wakelock.status  -> act_wakelock_status  (no args)   read-only
#   wakelock.block   -> act_wakelock_block   {name}      mutating
#   wakelock.unblock -> act_wakelock_unblock {name}      mutating
#
# Arg contract:
#   name : wakelock name, ^[A-Za-z0-9._:-]+$ , length 1..64 (else code 42).
#
# Mechanism (probe-and-skip):
#   * Persistent block: a custom-kernel "wakelock blocker" node (Boeffla-style) holds a
#     comma-separated list of blocked wakelocks. When present, block/unblock edit that list.
#   * Fallback: /sys/power/wake_unlock force-releases a currently held wakelock by name
#     (one-shot; there is no kernel inverse, so unblock without the blocker node is a skip).
#   Active wakelocks are read from fixed diagnostic paths (read-only, hardcoded).
# All sysfs writes go through write_node (allowlist-guarded, DRYRUN-honored, C6 read-back).

WL_BLOCKER_NODE="/sys/class/misc/boeffla_wakelock_blocker/wakelock_blocker"
WL_WAKE_UNLOCK="/sys/power/wake_unlock"
WL_NAME_MAX_LEN=64

allow_node wakelock \
	"/sys/power/wake_lock" \
	"/sys/power/wake_unlock" \
	"$WL_BLOCKER_NODE"

_wl_dryrun_bool() {
	if dryrun; then printf 'true'; else printf 'false'; fi
}

# Validate a user-supplied wakelock name; emit the envelope (42) and exit on failure.
_wl_require_valid_name() {
	_wl_n="$1"
	_wl_len=${#_wl_n}
	if [ "$_wl_len" -lt 1 ] || [ "$_wl_len" -gt "$WL_NAME_MAX_LEN" ]; then
		reply false 42 '{}' "invalid wakelock name"
	fi
	case "$_wl_n" in
	*[!A-Za-z0-9._:-]*) reply false 42 '{}' "invalid wakelock name" ;;
	esac
}

# Echo the first readable active-wakelock diagnostic file, or empty.
_wl_diag_content() {
	for _wl_src in /sys/kernel/debug/wakeup_sources /proc/wakelocks; do
		if [ -r "$_wl_src" ]; then
			cat "$_wl_src" 2>/dev/null
			return 0
		fi
	done
	return 1
}

# Echo the currently blocked wakelock names (space-separated, sanitized) from the node.
_wl_blocked_names() {
	if node_exists "$WL_BLOCKER_NODE"; then
		read_node "$WL_BLOCKER_NODE" 2>/dev/null | grep -oE '[A-Za-z0-9._:-]+' | tr '\n' ' '
	fi
}

# Return 0 if $1 is present in the space-separated list $2.
_wl_in_list() {
	for _wl_item in $2; do
		[ "$_wl_item" = "$1" ] && return 0
	done
	return 1
}

_wl_kernel_supported() {
	node_exists "$WL_BLOCKER_NODE" || node_exists "$WL_WAKE_UNLOCK"
}

act_wakelock_list() {
	_wll_diag=$(_wl_diag_content)
	_wll_blocked=$(_wl_blocked_names)

	if [ -z "$_wll_diag" ]; then
		# No kernel diagnostic available; report support/blocked from what we can see.
		_wll_barr=$(printf '%s\n' "$_wll_blocked" | tr ' ' '\n' | grep -v '^$' | json_arr)
		[ -z "$_wll_barr" ] && _wll_barr='[]'
		reply true 44 "$(printf '{"supported":false,"wakelocks":[],"blocked":%s}' "$_wll_barr")" ""
	fi

	_wll_items=""
	_wll_parsed=$(printf '%s\n' "$_wll_diag" | awk 'NR>1 && NF>=7 { act=($6>0)?1:0; print $1"|"act"|"$7 }')

	while IFS='|' read -r _wll_name _wll_act _wll_tm; do
		case "$_wll_name" in
		'' | *[!A-Za-z0-9._:-]*) continue ;;
		esac
		if [ "$_wll_act" = "1" ]; then _wll_a=true; else _wll_a=false; fi
		case "$_wll_tm" in
		'' | *[!0-9]*) _wll_tm=0 ;;
		esac
		if _wl_in_list "$_wll_name" "$_wll_blocked"; then _wll_b=true; else _wll_b=false; fi
		_wll_obj=$(printf '{"name":%s,"active":%s,"blocked":%s,"timeMs":%s}' \
			"$(json_str "$_wll_name")" "$_wll_a" "$_wll_b" "$_wll_tm")
		_wll_items="${_wll_items:+$_wll_items,}$_wll_obj"
	done <<WLEOF
$_wll_parsed
WLEOF

	_wll_barr=$(printf '%s\n' "$_wll_blocked" | tr ' ' '\n' | grep -v '^$' | json_arr)
	[ -z "$_wll_barr" ] && _wll_barr='[]'

	reply true 0 "$(printf '{"supported":true,"wakelocks":[%s],"blocked":%s}' \
		"$_wll_items" "$_wll_barr")" ""
}

act_wakelock_status() {
	_wls_blocked=$(_wl_blocked_names)
	_wls_count=0
	for _wls_item in $_wls_blocked; do
		_wls_count=$((_wls_count + 1))
	done

	if _wl_diag_content >/dev/null; then _wls_sup=true; else _wls_sup=false; fi
	if _wl_kernel_supported; then _wls_kern=true; else _wls_kern=false; fi

	reply true 0 "$(printf '{"supported":%s,"blockedCount":%s,"kernelWakelockSupported":%s}' \
		"$_wls_sup" "$_wls_count" "$_wls_kern")" ""
}

act_wakelock_block() {
	_wlb_name=$(arg name)
	_wl_require_valid_name "$_wlb_name"

	if node_exists "$WL_BLOCKER_NODE"; then
		_wlb_cur=$(_wl_blocked_names)
		if _wl_in_list "$_wlb_name" "$_wlb_cur"; then
			reply true 0 "$(printf '{"name":%s,"blocked":true,"via":"blocker","dryRun":%s}' \
				"$(json_str "$_wlb_name")" "$(_wl_dryrun_bool)")" ""
		fi
		_wlb_new=$_wlb_name
		for _wlb_item in $_wlb_cur; do
			_wlb_new="$_wlb_item,$_wlb_new"
		done
		_wlb_rc=0
		write_node "$WL_BLOCKER_NODE" "$_wlb_new" || _wlb_rc=$?
		if [ "$_wlb_rc" -ne 0 ] && ! dryrun; then
			reply false 45 '{}' "failed to write wakelock blocker"
		fi
		reply true 0 "$(printf '{"name":%s,"blocked":true,"via":"blocker","dryRun":%s}' \
			"$(json_str "$_wlb_name")" "$(_wl_dryrun_bool)")" ""
	fi

	if node_exists "$WL_WAKE_UNLOCK"; then
		# One-shot force-release: write the name to /sys/power/wake_unlock.
		_wlb_rc=0
		write_node "$WL_WAKE_UNLOCK" "$_wlb_name" || _wlb_rc=$?
		if [ "$_wlb_rc" -ne 0 ] && ! dryrun; then
			reply false 45 '{}' "failed to release wakelock"
		fi
		reply true 0 "$(printf '{"name":%s,"blocked":true,"via":"wake_unlock","persistent":false,"dryRun":%s}' \
			"$(json_str "$_wlb_name")" "$(_wl_dryrun_bool)")" ""
	fi

	reply true 44 '{"supported":false,"skipped":true}' ""
}

act_wakelock_unblock() {
	_wlu_name=$(arg name)
	_wl_require_valid_name "$_wlu_name"

	if ! node_exists "$WL_BLOCKER_NODE"; then
		# Without a persistent blocker node there is nothing to undo (block was one-shot).
		reply true 44 "$(printf '{"supported":false,"skipped":true,"name":%s}' "$(json_str "$_wlu_name")")" ""
	fi

	_wlu_cur=$(_wl_blocked_names)
	_wlu_new=""
	for _wlu_item in $_wlu_cur; do
		[ "$_wlu_item" = "$_wlu_name" ] && continue
		_wlu_new="${_wlu_new:+$_wlu_new,}$_wlu_item"
	done

	_wlu_rc=0
	write_node "$WL_BLOCKER_NODE" "$_wlu_new" || _wlu_rc=$?
	if [ "$_wlu_rc" -ne 0 ] && ! dryrun; then
		reply false 45 '{}' "failed to update wakelock blocker"
	fi

	reply true 0 "$(printf '{"name":%s,"blocked":false,"via":"blocker","dryRun":%s}' \
		"$(json_str "$_wlu_name")" "$(_wl_dryrun_bool)")" ""
}
