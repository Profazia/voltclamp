# shellcheck shell=sh
# nodes.sh — the single audited sysfs writer (THREAT-MODEL M5/B2/S7).
#
# ALL sysfs writes in VoltClamp go through write_node(). It:
#   1. gates the VALUE to a safe charset,
#   2. resolves a logical id OR path to a relative path under VC_SYSFS_ROOT,
#   3. lexically canonicalises it and rejects any parent traversal (`..`),
#   4. confirms it matches the hardcoded DENY-BY-DEFAULT node-glob allowlist,
#   5. requires it to be an existing, writable regular file,
#   6. then writes.
# No path component is ever taken raw from UI/profile input: domain handlers
# build paths from their own hardcoded templates + numeric-validated indices,
# and write_node re-checks the result independently. Adding a writable node
# requires editing the allowlist below — never runtime discovery (S7).
#
# read_node() is side-effect-free and NOT allowlist-gated (reads can't harm the
# device); it is still confined under VC_SYSFS_ROOT and rejects traversal.

# --- path helpers -------------------------------------------------------------

# node_canon <rel> — lexically canonicalise a relative path: reject any `..`,
# collapse repeated slashes, strip a leading `./` or `/`. Prints the result;
# non-zero on reject.
node_canon() {
	case $1 in
		''|*..*) return 1 ;;
	esac
	_ncan=$(printf '%s' "$1" | tr -s '/')
	_ncan=${_ncan#./}
	_ncan=${_ncan#/}
	[ -n "$_ncan" ] || return 1
	printf '%s' "$_ncan"
}

# _glob_first <pattern>... — resolve hardcoded (never input-derived) glob
# patterns to the first existing path; prints its path relative to
# VC_SYSFS_ROOT. Globbing is enabled only for this controlled expansion.
_glob_first() {
	set +f
	for _gf_pat in "$@"; do
		for _gf_p in "$VC_SYSFS_ROOT"/$_gf_pat; do
			if [ -e "$_gf_p" ]; then
				set -f
				printf '%s' "${_gf_p#"$VC_SYSFS_ROOT"/}"
				return 0
			fi
		done
	done
	set -f
	return 1
}

# _node_index <string> — echo it back only if it is a short numeric index.
_node_index() {
	case $1 in
		''|*[!0-9]*) return 1 ;;
	esac
	[ "${#1}" -le 3 ] || return 1
	printf '%s' "$1"
}

# node_resolve <logical> — map a logical node id to a concrete path relative to
# VC_SYSFS_ROOT (detecting GKI vs legacy / kgsl vs devfreq layout at runtime).
# Prints the relative path; non-zero + empty if the node does not exist.
node_resolve() {
	case $1 in
		cpu.policy*.max)   _ni=${1#cpu.policy}; _ni=${_ni%.max}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "devices/system/cpu/cpufreq/policy${_ni}/scaling_max_freq" "devices/system/cpu/cpu${_ni}/cpufreq/scaling_max_freq" ;;
		cpu.policy*.min)   _ni=${1#cpu.policy}; _ni=${_ni%.min}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "devices/system/cpu/cpufreq/policy${_ni}/scaling_min_freq" "devices/system/cpu/cpu${_ni}/cpufreq/scaling_min_freq" ;;
		cpu.policy*.gov)   _ni=${1#cpu.policy}; _ni=${_ni%.gov}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "devices/system/cpu/cpufreq/policy${_ni}/scaling_governor" "devices/system/cpu/cpu${_ni}/cpufreq/scaling_governor" ;;
		cpu.policy*.avail_freq) _ni=${1#cpu.policy}; _ni=${_ni%.avail_freq}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "devices/system/cpu/cpufreq/policy${_ni}/scaling_available_frequencies" "devices/system/cpu/cpu${_ni}/cpufreq/scaling_available_frequencies" ;;
		cpu.policy*.avail_gov) _ni=${1#cpu.policy}; _ni=${_ni%.avail_gov}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "devices/system/cpu/cpufreq/policy${_ni}/scaling_available_governors" "devices/system/cpu/cpu${_ni}/cpufreq/scaling_available_governors" ;;
		cpu.cpu*.online)   _ni=${1#cpu.cpu}; _ni=${_ni%.online}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "devices/system/cpu/cpu${_ni}/online" ;;
		gpu.max)   _glob_first "class/kgsl/kgsl-3d0/devfreq/max_freq" "class/devfreq/*.gpu/max_freq" "class/devfreq/*kgsl-3d0/max_freq" "class/devfreq/*.gpu@*/max_freq" "class/kgsl/kgsl-3d0/max_gpuclk" ;;
		gpu.min)   _glob_first "class/kgsl/kgsl-3d0/devfreq/min_freq" "class/devfreq/*.gpu/min_freq" "class/devfreq/*kgsl-3d0/min_freq" "class/devfreq/*.gpu@*/min_freq" ;;
		gpu.gov)   _glob_first "class/kgsl/kgsl-3d0/devfreq/governor" "class/devfreq/*.gpu/governor" "class/devfreq/*kgsl-3d0/governor" "class/devfreq/*.gpu@*/governor" ;;
		gpu.avail_freq) _glob_first "class/kgsl/kgsl-3d0/devfreq/available_frequencies" "class/devfreq/*.gpu/available_frequencies" "class/devfreq/*kgsl-3d0/available_frequencies" "class/devfreq/*.gpu@*/available_frequencies" "class/kgsl/kgsl-3d0/gpu_available_frequencies" ;;
		gpu.avail_gov)  _glob_first "class/kgsl/kgsl-3d0/devfreq/available_governors" "class/devfreq/*.gpu/available_governors" "class/devfreq/*kgsl-3d0/available_governors" "class/devfreq/*.gpu@*/available_governors" ;;
		thermal.zone*.mode) _ni=${1#thermal.zone}; _ni=${_ni%.mode}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "class/thermal/thermal_zone${_ni}/mode" "devices/virtual/thermal/thermal_zone${_ni}/mode" ;;
		thermal.zone*.temp) _ni=${1#thermal.zone}; _ni=${_ni%.temp}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "class/thermal/thermal_zone${_ni}/temp" "devices/virtual/thermal/thermal_zone${_ni}/temp" ;;
		thermal.cooling*.cur_state) _ni=${1#thermal.cooling}; _ni=${_ni%.cur_state}; _ni=$(_node_index "$_ni") || return 1
			_glob_first "class/thermal/cooling_device${_ni}/cur_state" ;;
		battery.current_now) _glob_first "class/power_supply/battery/current_now" "class/power_supply/bms/current_now" ;;
		battery.temp)        _glob_first "class/power_supply/battery/temp" "class/power_supply/bms/temp" ;;
		battery.voltage_now) _glob_first "class/power_supply/battery/voltage_now" "class/power_supply/bms/voltage_now" ;;
		battery.capacity)    _glob_first "class/power_supply/battery/capacity" ;;
		battery.health)      _glob_first "class/power_supply/battery/health" ;;
		battery.status)      _glob_first "class/power_supply/battery/status" ;;
		power.wake_lock)     _glob_first "power/wake_lock" ;;
		power.wake_unlock)   _glob_first "power/wake_unlock" ;;
		screen.brightness)   _glob_first "class/backlight/*/brightness" "class/leds/lcd-backlight/brightness" ;;
		screen.brightness_max) _glob_first "class/backlight/*/max_brightness" "class/leds/lcd-backlight/max_brightness" ;;
		*) return 1 ;;
	esac
}

# --- the deny-by-default write allowlist (S7) ---------------------------------
# A resolved relative path must match one of these globs to be writable.
_node_allowlisted() {
	case $1 in
		devices/system/cpu/cpufreq/policy[0-9]*/scaling_max_freq) return 0 ;;
		devices/system/cpu/cpufreq/policy[0-9]*/scaling_min_freq) return 0 ;;
		devices/system/cpu/cpufreq/policy[0-9]*/scaling_governor) return 0 ;;
		devices/system/cpu/cpu[0-9]*/cpufreq/scaling_max_freq) return 0 ;;
		devices/system/cpu/cpu[0-9]*/cpufreq/scaling_min_freq) return 0 ;;
		devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor) return 0 ;;
		devices/system/cpu/cpu[0-9]*/online) return 0 ;;
		class/kgsl/kgsl-3d0/devfreq/max_freq) return 0 ;;
		class/kgsl/kgsl-3d0/devfreq/min_freq) return 0 ;;
		class/kgsl/kgsl-3d0/devfreq/governor) return 0 ;;
		class/kgsl/kgsl-3d0/max_gpuclk) return 0 ;;
		class/devfreq/*.gpu/max_freq) return 0 ;;
		class/devfreq/*.gpu/min_freq) return 0 ;;
		class/devfreq/*.gpu/governor) return 0 ;;
		class/devfreq/*kgsl-3d0/max_freq) return 0 ;;
		class/devfreq/*kgsl-3d0/min_freq) return 0 ;;
		class/devfreq/*kgsl-3d0/governor) return 0 ;;
		class/devfreq/*.gpu@*/max_freq) return 0 ;;
		class/devfreq/*.gpu@*/min_freq) return 0 ;;
		class/devfreq/*.gpu@*/governor) return 0 ;;
		class/power_supply/*/charge_control_limit) return 0 ;;
		class/power_supply/*/charge_control_limit_max) return 0 ;;
		class/power_supply/*/constant_charge_current_max) return 0 ;;
		class/power_supply/*/input_current_limit) return 0 ;;
		class/power_supply/*/input_suspend) return 0 ;;
		class/power_supply/*/charging_enabled) return 0 ;;
		class/power_supply/*/battery_charging_enabled) return 0 ;;
		class/power_supply/*/charge_stop_level) return 0 ;;
		class/power_supply/*/charge_stop_threshold) return 0 ;;
		class/power_supply/*/op_disable_charge) return 0 ;;
		class/power_supply/*/batt_slate_mode) return 0 ;;
		class/thermal/thermal_zone[0-9]*/mode) return 0 ;;
		class/thermal/cooling_device[0-9]*/cur_state) return 0 ;;
		devices/virtual/thermal/thermal_zone[0-9]*/mode) return 0 ;;
		class/backlight/*/brightness) return 0 ;;
		class/leds/lcd-backlight/brightness) return 0 ;;
		power/wake_lock) return 0 ;;
		power/wake_unlock) return 0 ;;
		*) return 1 ;;
	esac
}

# _node_to_rel <arg> — arg with a '/' is a path (relative to root, or absolute
# already under root); otherwise it's a logical id resolved by node_resolve.
_node_to_rel() {
	case $1 in
		*/*)
			_ntr=$1
			case $_ntr in
				"$VC_SYSFS_ROOT"/*) _ntr=${_ntr#"$VC_SYSFS_ROOT"/} ;;
				/*) return 1 ;;
			esac
			printf '%s' "$_ntr"
			;;
		*)
			node_resolve "$1"
			;;
	esac
}

# write_node <logical_or_path> <value> — the audited writer.
write_node() {
	case ${2-} in
		''|*[!A-Za-z0-9_.:+-]*) return 1 ;;
	esac
	_len_between "$2" 1 64 || return 1
	_wn_rel=$(_node_to_rel "$1") || return 1
	[ -n "$_wn_rel" ] || return 1
	_wn_rel=$(node_canon "$_wn_rel") || return 1
	_node_allowlisted "$_wn_rel" || return 1
	_wn_full="$VC_SYSFS_ROOT/$_wn_rel"
	[ -f "$_wn_full" ] || return 1
	[ -w "$_wn_full" ] || return 1
	printf '%s' "$2" >"$_wn_full" 2>/dev/null || return 1
	return 0
}

# read_node <logical_or_path> — print node contents; non-zero if absent/unreadable.
read_node() {
	_rn_rel=$(_node_to_rel "$1") || return 1
	[ -n "$_rn_rel" ] || return 1
	_rn_rel=$(node_canon "$_rn_rel") || return 1
	_rn_full="$VC_SYSFS_ROOT/$_rn_rel"
	[ -f "$_rn_full" ] || return 1
	[ -r "$_rn_full" ] || return 1
	cat "$_rn_full" 2>/dev/null || return 1
}
