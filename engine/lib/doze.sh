#!/bin/sh
# doze.sh (WS3, Engine B) — Android Doze / deviceidle handlers.
#
# Actions (dispatched by engine/dispatch.sh, sourced after engine/lib/common.sh):
#   doze.status         -> act_doze_status         (no args)   read-only
#   doze.set_aggressive -> act_doze_set_aggressive {enabled}   mutating
#   doze.force_idle     -> act_doze_force_idle      (no args)   mutating
#   doze.reset          -> act_doze_reset           (no args)   mutating
#
# Arg contract:
#   enabled : bool (0|1|true|false). 1 = write aggressive device_idle_constants
#             (shorter inactive/idle timeouts). 0 = clear the override (stock).
#
# Uses the running framework only (dumpsys/settings). No sysfs, no allowlist nodes.
# All state changes go through run_cmd with fixed, literal, validated tokens.

# Aggressive deep-doze tuning. A single fixed literal string — never built from input.
# Timeouts are shortened so the device enters deep idle much sooner after the screen
# turns off. Applied to `settings global device_idle_constants`.
DOZE_AGGRESSIVE_CONSTANTS='inactive_to=60000,sensing_to=0,locating_to=0,location_accuracy=20.0,motion_inactive_to=60000,idle_after_inactive_to=30000,idle_pending_to=60000,max_idle_pending_to=120000,idle_pending_factor=2.0,idle_to=900000,max_idle_to=21600000,idle_factor=2.0,min_time_to_alarm=3600000,max_temp_app_whitelist_duration=10000,mms_temp_app_whitelist_duration=10000,sms_temp_app_whitelist_duration=10000'

_doze_available() {
	command -v dumpsys >/dev/null 2>&1 || command -v settings >/dev/null 2>&1
}

_doze_dryrun_bool() {
	if dryrun; then printf 'true'; else printf 'false'; fi
}

# Echo the current deep-idle state (ACTIVE / IDLE / IDLE_MAINTENANCE / ...) or "unknown".
_doze_idle_state() {
	if command -v dumpsys >/dev/null 2>&1; then
		_ds=$(dumpsys deviceidle get deep 2>/dev/null | tr -d ' \r\n')
		[ -n "$_ds" ] && { printf '%s' "$_ds"; return; }
	fi
	printf 'unknown'
}

act_doze_status() {
	if ! _doze_available; then
		reply true 44 '{"supported":false,"aggressive":false,"idleState":"unknown","forceIdleSupported":false}' ""
	fi

	_dst_consts=$(settings get global device_idle_constants 2>/dev/null | tr -d '\r')
	case "$_dst_consts" in
	"" | null) _dst_aggressive=false ;;
	*) _dst_aggressive=true ;;
	esac

	if command -v dumpsys >/dev/null 2>&1; then _dst_force=true; else _dst_force=false; fi

	reply true 0 "$(printf '{"supported":true,"aggressive":%s,"idleState":%s,"forceIdleSupported":%s}' \
		"$_dst_aggressive" "$(json_str "$(_doze_idle_state)")" "$_dst_force")" ""
}

act_doze_set_aggressive() {
	_dsa_enabled=$(arg enabled)
	validate_bool "$_dsa_enabled" enabled

	if ! command -v settings >/dev/null 2>&1; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	case "$_dsa_enabled" in
	1 | true) _dsa_on=1 ;;
	*) _dsa_on=0 ;;
	esac

	_dsa_rc=0
	if [ "$_dsa_on" -eq 1 ]; then
		run_cmd settings put global device_idle_constants "$DOZE_AGGRESSIVE_CONSTANTS" >/dev/null 2>&1 || _dsa_rc=$?
	else
		run_cmd settings delete global device_idle_constants >/dev/null 2>&1 || _dsa_rc=$?
	fi
	if [ "$_dsa_rc" -ne 0 ] && ! dryrun; then
		reply false 45 '{}' "failed to update doze constants"
	fi

	if [ "$_dsa_on" -eq 1 ]; then _dsa_agg=true; else _dsa_agg=false; fi
	reply true 0 "$(printf '{"aggressive":%s,"dryRun":%s}' \
		"$_dsa_agg" "$(_doze_dryrun_bool)")" ""
}

act_doze_force_idle() {
	if ! command -v dumpsys >/dev/null 2>&1; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	# Ensure deep idle is enabled, then force the device into it immediately.
	run_cmd dumpsys deviceidle enable deep >/dev/null 2>&1 || :
	_dfi_rc=0
	run_cmd dumpsys deviceidle force-idle >/dev/null 2>&1 || _dfi_rc=$?
	if [ "$_dfi_rc" -ne 0 ] && ! dryrun; then
		reply false 45 '{}' "failed to force idle"
	fi

	reply true 0 "$(printf '{"forcedIdle":true,"dryRun":%s}' "$(_doze_dryrun_bool)")" ""
}

act_doze_reset() {
	if ! _doze_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	if command -v dumpsys >/dev/null 2>&1; then
		run_cmd dumpsys deviceidle unforce >/dev/null 2>&1 || :
	fi
	if command -v settings >/dev/null 2>&1; then
		run_cmd settings delete global device_idle_constants >/dev/null 2>&1 || :
	fi

	reply true 0 "$(printf '{"reset":true,"dryRun":%s}' "$(_doze_dryrun_bool)")" ""
}
