#!/bin/sh
# network.sh (WS3, Engine B) — background-data / radio power-saving handlers.
#
# Actions (dispatched by engine/dispatch.sh, sourced after engine/lib/common.sh):
#   network.status               -> act_network_status               (no args)         read-only
#   network.set_screenoff_data   -> act_network_set_screenoff_data   {enabled}         mutating
#   network.set_screenoff_radios -> act_network_set_screenoff_radios {wifi?,data?}     mutating
#   network.reset                -> act_network_reset                 (no args)         mutating
#
# Arg contract (value 1 = ON/enabled, 0 = OFF/disabled — no inverted "restrict" semantics):
#   enabled : bool. set_screenoff_data 1 = restrict background mobile data (power save).
#   wifi    : bool (optional). 1 = wifi radio ON, 0 = OFF.
#   data    : bool (optional). 1 = mobile-data radio ON, 0 = OFF. At least one of wifi/data.
#
# Uses the running framework only (cmd netpolicy / svc / settings). No sysfs, no allowlist.
# Every state change goes through run_cmd with fixed literal subcommands + validated tokens.

_net_svc_available() {
	command -v svc >/dev/null 2>&1
}

_net_netpolicy_available() {
	command -v cmd >/dev/null 2>&1 && cmd -l 2>/dev/null | grep -q '^netpolicy
}

_net_dryrun_bool() {
	if dryrun; then printf 'true'; else printf 'false'; fi
}

_net_is_on() {
	case "$1" in
	1 | true) return 0 ;;
	*) return 1 ;;
	esac
}

# Echo true/false for whether background data is currently restricted.
_net_restrict_bg() {
	if _net_netpolicy_available; then
		case "$(cmd netpolicy get restrict-background 2>/dev/null)" in
		*enabled*) printf 'true' ;;
		*) printf 'false' ;;
		esac
	else
		printf 'false'
	fi
}

# Echo true/false for a global on/off setting key (1 => true).
_net_setting_bool() {
	case "$(settings get global "$1" 2>/dev/null | tr -d '\r')" in
	1) printf 'true' ;;
	*) printf 'false' ;;
	esac
}

act_network_status() {
	if ! _net_svc_available && ! command -v settings >/dev/null 2>&1; then
		reply true 44 '{"supported":false,"screenoffData":false,"screenoffRadios":false,"dataSaverSupported":false,"radios":[]}' ""
	fi

	_ns_wifi=$(_net_setting_bool wifi_on)
	_ns_data=$(_net_setting_bool mobile_data)
	_ns_restrict=$(_net_restrict_bg)
	if _net_netpolicy_available; then _ns_saver=true; else _ns_saver=false; fi

	_ns_radios=$(printf '[{"type":"wifi","on":%s},{"type":"data","on":%s}]' "$_ns_wifi" "$_ns_data")

	# screenoffRadios reflects a persisted preference owned by WS5; the engine reports
	# false here (no observable kernel state) and the live radio state via `radios`.
	reply true 0 "$(printf '{"supported":true,"screenoffData":%s,"screenoffRadios":false,"dataSaverSupported":%s,"radios":%s}' \
		"$_ns_restrict" "$_ns_saver" "$_ns_radios")" ""
}

act_network_set_screenoff_data() {
	_nd_enabled=$(arg enabled)
	validate_bool "$_nd_enabled" enabled

	if ! _net_netpolicy_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	if _net_is_on "$_nd_enabled"; then _nd_val=true; else _nd_val=false; fi

	_nd_rc=0
	run_cmd cmd netpolicy set restrict-background "$_nd_val" || _nd_rc=$?
	if [ "$_nd_rc" -ne 0 ] && ! dryrun; then
		reply false 45 '{}' "failed to set background data policy"
	fi

	reply true 0 "$(printf '{"screenoffData":%s,"dryRun":%s}' "$_nd_val" "$(_net_dryrun_bool)")" ""
}

act_network_set_screenoff_radios() {
	_nr_wifi=$(arg wifi "")
	_nr_data=$(arg data "")

	if [ -z "$_nr_wifi" ] && [ -z "$_nr_data" ]; then
		reply false 42 '{}' "at least one radio required"
	fi

	if ! _net_svc_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	_nr_applied=""

	if [ -n "$_nr_wifi" ]; then
		validate_bool "$_nr_wifi" wifi
		if _net_is_on "$_nr_wifi"; then
			run_cmd svc wifi enable || :
			_nr_wifi_state=true
		else
			run_cmd svc wifi disable || :
			_nr_wifi_state=false
		fi
		_nr_applied="$(printf '"wifi":%s' "$_nr_wifi_state")"
	fi

	if [ -n "$_nr_data" ]; then
		validate_bool "$_nr_data" data
		if _net_is_on "$_nr_data"; then
			run_cmd svc data enable || :
			_nr_data_state=true
		else
			run_cmd svc data disable || :
			_nr_data_state=false
		fi
		_nr_applied="${_nr_applied:+$_nr_applied,}$(printf '"data":%s' "$_nr_data_state")"
	fi

	reply true 0 "$(printf '{%s,"dryRun":%s}' "$_nr_applied" "$(_net_dryrun_bool)")" ""
}

act_network_reset() {
	if ! _net_svc_available && ! _net_netpolicy_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	if _net_netpolicy_available; then
		run_cmd cmd netpolicy set restrict-background false || :
	fi
	if _net_svc_available; then
		run_cmd svc wifi enable || :
		run_cmd svc data enable || :
	fi

	reply true 0 "$(printf '{"reset":true,"dryRun":%s}' "$(_net_dryrun_bool)")" ""
}

}

_net_dryrun_bool() {
	if dryrun; then printf 'true'; else printf 'false'; fi
}

_net_is_on() {
	case "$1" in
	1 | true) return 0 ;;
	*) return 1 ;;
	esac
}

# Echo true/false for whether background data is currently restricted.
_net_restrict_bg() {
	if _net_netpolicy_available; then
		case "$(cmd netpolicy get restrict-background 2>/dev/null)" in
		*enabled*) printf 'true' ;;
		*) printf 'false' ;;
		esac
	else
		printf 'false'
	fi
}

# Echo true/false for a global on/off setting key (1 => true).
_net_setting_bool() {
	case "$(settings get global "$1" 2>/dev/null | tr -d '\r')" in
	1) printf 'true' ;;
	*) printf 'false' ;;
	esac
}

act_network_status() {
	if ! _net_svc_available && ! command -v settings >/dev/null 2>&1; then
		reply true 44 '{"supported":false,"screenoffData":false,"screenoffRadios":false,"dataSaverSupported":false,"radios":[]}' ""
	fi

	_ns_wifi=$(_net_setting_bool wifi_on)
	_ns_data=$(_net_setting_bool mobile_data)
	_ns_restrict=$(_net_restrict_bg)
	if _net_netpolicy_available; then _ns_saver=true; else _ns_saver=false; fi

	_ns_radios=$(printf '[{"type":"wifi","on":%s},{"type":"data","on":%s}]' "$_ns_wifi" "$_ns_data")

	# screenoffRadios reflects a persisted preference owned by WS5; the engine reports
	# false here (no observable kernel state) and the live radio state via `radios`.
	reply true 0 "$(printf '{"supported":true,"screenoffData":%s,"screenoffRadios":false,"dataSaverSupported":%s,"radios":%s}' \
		"$_ns_restrict" "$_ns_saver" "$_ns_radios")" ""
}

act_network_set_screenoff_data() {
	_nd_enabled=$(arg enabled)
	validate_bool "$_nd_enabled" enabled

	if ! _net_netpolicy_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	if _net_is_on "$_nd_enabled"; then _nd_val=true; else _nd_val=false; fi

	_nd_rc=0
	run_cmd cmd netpolicy set restrict-background "$_nd_val" || _nd_rc=$?
	if [ "$_nd_rc" -ne 0 ] && ! dryrun; then
		reply false 45 '{}' "failed to set background data policy"
	fi

	reply true 0 "$(printf '{"screenoffData":%s,"dryRun":%s}' "$_nd_val" "$(_net_dryrun_bool)")" ""
}

act_network_set_screenoff_radios() {
	_nr_wifi=$(arg wifi "")
	_nr_data=$(arg data "")

	if [ -z "$_nr_wifi" ] && [ -z "$_nr_data" ]; then
		reply false 42 '{}' "at least one radio required"
	fi

	if ! _net_svc_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	_nr_applied=""

	if [ -n "$_nr_wifi" ]; then
		validate_bool "$_nr_wifi" wifi
		if _net_is_on "$_nr_wifi"; then
			run_cmd svc wifi enable || :
			_nr_wifi_state=true
		else
			run_cmd svc wifi disable || :
			_nr_wifi_state=false
		fi
		_nr_applied="$(printf '"wifi":%s' "$_nr_wifi_state")"
	fi

	if [ -n "$_nr_data" ]; then
		validate_bool "$_nr_data" data
		if _net_is_on "$_nr_data"; then
			run_cmd svc data enable || :
			_nr_data_state=true
		else
			run_cmd svc data disable || :
			_nr_data_state=false
		fi
		_nr_applied="${_nr_applied:+$_nr_applied,}$(printf '"data":%s' "$_nr_data_state")"
	fi

	reply true 0 "$(printf '{%s,"dryRun":%s}' "$_nr_applied" "$(_net_dryrun_bool)")" ""
}

act_network_reset() {
	if ! _net_svc_available && ! _net_netpolicy_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	if _net_netpolicy_available; then
		run_cmd cmd netpolicy set restrict-background false || :
	fi
	if _net_svc_available; then
		run_cmd svc wifi enable || :
		run_cmd svc data enable || :
	fi

	reply true 0 "$(printf '{"reset":true,"dryRun":%s}' "$(_net_dryrun_bool)")" ""
}
