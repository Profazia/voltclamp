#!/bin/sh
# screen.sh (WS3, Engine B) — display refresh / resolution / brightness handlers.
#
# Actions (dispatched by engine/dispatch.sh, sourced after engine/lib/common.sh):
#   screen.status         -> act_screen_status         (no args)             read-only
#   screen.set_refresh    -> act_screen_set_refresh    {rate}                mutating
#   screen.set_resolution -> act_screen_set_resolution {width,height,confirm} EXTREME
#   screen.set_brightness -> act_screen_set_brightness {value}               mutating
#   screen.reset          -> act_screen_reset          (no args)             mutating
#
# Arg contract:
#   rate   : int 24..240 (Hz). Locks peak_refresh_rate AND min_refresh_rate to rate.
#   width  : int 240..4320 (px).   height : int 240..4320 (px).
#   confirm: must equal 1 for screen.set_resolution (EXTREME; else code 60).
#   value  : int 0..255 (raw brightness; screen_brightness_mode set to manual first).
#
# Sysfs brightness fallback nodes are registered on the allowlist below and written
# ONLY via write_node (with C6 read-back verify). settings/wm go through run_cmd.

allow_node screen \
	"/sys/class/leds/lcd-backlight/brightness" \
	"/sys/class/leds/lcd-backlight/max_brightness" \
	"/sys/class/backlight/*/brightness" \
	"/sys/class/backlight/*/max_brightness"

SCREEN_BRIGHTNESS_DEFAULT_MAX=255

_screen_dryrun_bool() {
	if dryrun; then printf 'true'; else printf 'false'; fi
}

_screen_settings_available() {
	command -v settings >/dev/null 2>&1
}

_screen_wm_available() {
	command -v wm >/dev/null 2>&1
}

# Echo the first writable sysfs brightness node (canonical path), or empty.
# Globs against ${SYSFS_ROOT} so discovery works under a test root, then strips
# the root back to the canonical path (node_exists re-prepends ${SYSFS_ROOT}).
_screen_brightness_node() {
	for _sb in "${SYSFS_ROOT:-}"/sys/class/leds/lcd-backlight/brightness "${SYSFS_ROOT:-}"/sys/class/backlight/*/brightness; do
		[ -e "$_sb" ] || continue
		_sbc=${_sb#"${SYSFS_ROOT:-}"}
		if node_exists "$_sbc"; then
			printf '%s' "$_sbc"
			return 0
		fi
	done
	return 1
}

# Echo the sysfs max-brightness value if readable, else the default ceiling.
# max_brightness is read-only, so use read_node (-r) rather than node_exists (-w).
_screen_brightness_max() {
	for _sm in "${SYSFS_ROOT:-}"/sys/class/leds/lcd-backlight/max_brightness "${SYSFS_ROOT:-}"/sys/class/backlight/*/max_brightness; do
		[ -r "$_sm" ] || continue
		_smc=${_sm#"${SYSFS_ROOT:-}"}
		_smv=$(read_node "$_smc") || continue
		case "$_smv" in
		'' | *[!0-9]*) : ;;
		*)
			printf '%s' "$_smv"
			return 0
			;;
		esac
	done
	printf '%s' "$SCREEN_BRIGHTNESS_DEFAULT_MAX"
}

# Echo a numeric value verbatim, or the JSON literal null for anything non-numeric.
_screen_num_or_null() {
	case "$1" in
	'' | null | *[!0-9]*) printf 'null' ;;
	*) printf '%s' "$1" ;;
	esac
}

# Echo a JSON array of the integer refresh rates the display advertises (best effort).
_screen_refresh_available() {
	if ! command -v dumpsys >/dev/null 2>&1; then
		printf '[]'
		return
	fi
	_sra=$(dumpsys display 2>/dev/null | grep -oE 'fps=[0-9]+' | sed 's/fps=//' | sort -un)
	if [ -z "$_sra" ]; then
		printf '[]'
		return
	fi
	_sra_out=""
	for _r in $_sra; do
		_sra_out="${_sra_out:+$_sra_out,}$_r"
	done
	printf '[%s]' "$_sra_out"
}

act_screen_status() {
	if ! _screen_settings_available && ! _screen_wm_available && ! _screen_brightness_node >/dev/null; then
		reply true 44 '{"supported":false,"refresh":{"supported":false,"value":null,"available":[]},"resolution":{"supported":false,"value":null,"available":null},"brightness":{"supported":false,"value":0,"max":255}}' ""
	fi

	# Refresh
	if _screen_settings_available; then _st_refresh_sup=true; else _st_refresh_sup=false; fi
	_st_peak=$(settings get system peak_refresh_rate 2>/dev/null | tr -d '\r')
	case "$_st_peak" in
	'' | null) _st_peak=$(settings get system min_refresh_rate 2>/dev/null | tr -d '\r') ;;
	esac
	_st_refresh_val=$(_screen_num_or_null "$_st_peak")
	_st_refresh_avail=$(_screen_refresh_available)

	# Resolution (parse `wm size`: prefer override over physical)
	_st_res_sup=false
	_st_res_val=null
	_st_res_avail=null
	if _screen_wm_available; then
		_st_res_sup=true
		_st_wm=$(wm size 2>/dev/null)
		_st_phys=$(printf '%s\n' "$_st_wm" | sed -n 's/.*Physical size: \([0-9]*x[0-9]*\).*/\1/p')
		_st_over=$(printf '%s\n' "$_st_wm" | sed -n 's/.*Override size: \([0-9]*x[0-9]*\).*/\1/p')
		if [ -n "$_st_over" ]; then
			_st_res_val=$(json_str "$_st_over")
		elif [ -n "$_st_phys" ]; then
			_st_res_val=$(json_str "$_st_phys")
		fi
		[ -n "$_st_phys" ] && _st_res_avail=$(json_str "$_st_phys")
	fi

	# Brightness
	_st_bri_sup=false
	_st_bri_val=0
	_st_bri_max=$SCREEN_BRIGHTNESS_DEFAULT_MAX
	if _screen_settings_available; then
		_st_bri_sup=true
		_st_bv=$(settings get system screen_brightness 2>/dev/null | tr -d '\r')
		case "$_st_bv" in
		'' | *[!0-9]*) _st_bri_val=0 ;;
		*) _st_bri_val=$_st_bv ;;
		esac
	elif _screen_brightness_node >/dev/null; then
		_st_bri_sup=true
		_st_bnode=$(_screen_brightness_node)
		_st_bv=$(read_node "$_st_bnode")
		case "$_st_bv" in
		'' | *[!0-9]*) _st_bri_val=0 ;;
		*) _st_bri_val=$_st_bv ;;
		esac
	fi
	_st_bri_max=$(_screen_brightness_max)

	reply true 0 "$(printf '{"supported":true,"refresh":{"supported":%s,"value":%s,"available":%s},"resolution":{"supported":%s,"value":%s,"available":%s},"brightness":{"supported":%s,"value":%s,"max":%s}}' \
		"$_st_refresh_sup" "$_st_refresh_val" "$_st_refresh_avail" \
		"$_st_res_sup" "$_st_res_val" "$_st_res_avail" \
		"$_st_bri_sup" "$_st_bri_val" "$_st_bri_max")" ""
}

act_screen_set_refresh() {
	_sr_rate=$(arg rate)
	validate_int_range "$_sr_rate" 24 240 rate

	if ! _screen_settings_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	run_cmd settings put system peak_refresh_rate "$_sr_rate" || :
	run_cmd settings put system min_refresh_rate "$_sr_rate" || :

	reply true 0 "$(printf '{"rate":%s,"dryRun":%s}' "$_sr_rate" "$(_screen_dryrun_bool)")" ""
}

act_screen_set_resolution() {
	# EXTREME (§9.8): requires the persisted extremeConfirmed flag AND per-call
	# confirm:1. require_extreme emits code 60 and exits if either is missing.
	require_extreme

	_srz_w=$(arg width)
	_srz_h=$(arg height)
	validate_int_range "$_srz_w" 240 4320 width
	validate_int_range "$_srz_h" 240 4320 height

	if ! _screen_wm_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	# Both are validated integers; the WxH token is assembled from validated ints only.
	_srz_size="${_srz_w}x${_srz_h}"
	run_cmd wm size "$_srz_size" || :

	reply true 0 "$(printf '{"width":%s,"height":%s,"dryRun":%s}' \
		"$_srz_w" "$_srz_h" "$(_screen_dryrun_bool)")" ""
}

act_screen_set_brightness() {
	_sbr_value=$(arg value)
	validate_int_range "$_sbr_value" 0 255 value

	if _screen_settings_available; then
		run_cmd settings put system screen_brightness_mode 0 || :
		run_cmd settings put system screen_brightness "$_sbr_value" || :
		if ! dryrun; then
			_sbr_got=$(settings get system screen_brightness 2>/dev/null | tr -d '\r')
			if [ "$_sbr_got" != "$_sbr_value" ]; then
				reply false 45 '{}' "brightness read-back mismatch"
			fi
		fi
		reply true 0 "$(printf '{"value":%s,"via":"settings","dryRun":%s}' \
			"$_sbr_value" "$(_screen_dryrun_bool)")" ""
	fi

	_sbr_node=$(_screen_brightness_node) || reply true 44 '{"supported":false,"skipped":true}' ""

	_sbr_rc=0
	write_node "$_sbr_node" "$_sbr_value" || _sbr_rc=$?
	case "$_sbr_rc" in
	0) : ;;
	43) reply false 43 '{}' "brightness node not on allowlist" ;;
	44) reply true 44 '{"supported":false,"skipped":true}' "" ;;
	*) reply false 45 '{}' "brightness write failed" ;;
	esac
	if ! dryrun; then
		_sbr_got=$(read_node "$_sbr_node")
		if [ "$_sbr_got" != "$_sbr_value" ]; then
			reply false 45 '{}' "brightness read-back mismatch"
		fi
	fi

	reply true 0 "$(printf '{"value":%s,"via":"sysfs","dryRun":%s}' \
		"$_sbr_value" "$(_screen_dryrun_bool)")" ""
}

act_screen_reset() {
	if ! _screen_settings_available && ! _screen_wm_available; then
		reply true 44 '{"supported":false,"skipped":true}' ""
	fi

	if _screen_wm_available; then
		run_cmd wm size reset || :
	fi
	if _screen_settings_available; then
		run_cmd settings delete system peak_refresh_rate || :
		run_cmd settings delete system min_refresh_rate || :
		run_cmd settings put system screen_brightness_mode 1 || :
	fi

	reply true 0 "$(printf '{"reset":true,"dryRun":%s}' "$(_screen_dryrun_bool)")" ""
}
