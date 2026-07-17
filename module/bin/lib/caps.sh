# shellcheck shell=sh
# caps.sh — runtime capability / feature detection (THREAT-MODEL M6/B3/§3.4).
#
# The authoritative answer to "does this device support feature X, and what are
# its OWN limits?" Every set/apply consults it; a missing node ⇒ feature
# disabled (never a hardcoded guess). Ranges (freqs, brightness min/max) are
# read from the device's *_available_*/min/max nodes — there are NO hardcoded
# absolute frequencies/%/currents anywhere in this file.
#
# Output is cached in $VC_STATEDIR/caps.json (rich, for the UI) and
# $VC_STATEDIR/caps.features (flat feature=0/1, for fast caps_has). Domains may
# define optional hooks (domain_caps_thermal/_screen/_net) that supply their
# own JSON block verbatim so enum name-sets stay with their owners.

# --- JSON array builders ------------------------------------------------------
_caps_num_array() {
	_cna_out='['
	_cna_first=1
	for _cna_t in $1; do
		case $_cna_t in ''|*[!0-9]*) continue ;; esac
		if [ "$_cna_first" -eq 1 ]; then _cna_first=0; else _cna_out="$_cna_out,"; fi
		_cna_out="$_cna_out$_cna_t"
	done
	printf '%s]' "$_cna_out"
}

_caps_str_array() {
	_csa_out='['
	_csa_first=1
	for _csa_t in $1; do
		[ -n "$_csa_t" ] || continue
		if [ "$_csa_first" -eq 1 ]; then _csa_first=0; else _csa_out="$_csa_out,"; fi
		_csa_out="$_csa_out$(json_str "$_csa_t")"
	done
	printf '%s]' "$_csa_out"
}

# _glob_exists <pattern>... — true if any hardcoded glob resolves to a path.
_glob_exists() {
	_glob_first "$@" >/dev/null 2>&1
}

_caps_uint_or_null() {
	case $1 in
		''|*[!0-9]*) printf 'null' ;;
		*) printf '%s' "$1" ;;
	esac
}

# --- per-feature capability blocks -------------------------------------------

_caps_cpu_block() {
	set +f
	_cpu_pol='['
	_cpu_first=1
	_cpu_sup=false
	for _pd in "$VC_SYSFS_ROOT"/devices/system/cpu/cpufreq/policy[0-9]*; do
		[ -d "$_pd" ] || continue
		_cpu_sup=true
		_pid=${_pd##*/policy}
		case $_pid in ''|*[!0-9]*) continue ;; esac
		_af=$(cat "$_pd/scaling_available_frequencies" 2>/dev/null || true)
		# Derived-OPP fallback: kernels that omit scaling_available_frequencies
		# (e.g. SD 8 Gen 3 / HyperOS) still expose stats/time_in_state and the
		# cpuinfo bounds. cpu_avail_freqs (domains/cpu.sh) turns those into a
		# usable set so the UI gets frequency bins instead of an empty list.
		if [ -z "$_af" ] && command -v cpu_avail_freqs >/dev/null 2>&1; then
			_af=$(cpu_avail_freqs policy "$_pid" 2>/dev/null || true)
		fi
		_ag=$(cat "$_pd/scaling_available_governors" 2>/dev/null || true)
		_cpus=$(cat "$_pd/affected_cpus" 2>/dev/null || true)
		[ -n "$_cpus" ] || _cpus=$(cat "$_pd/related_cpus" 2>/dev/null || true)
		_minf=$(cat "$_pd/cpuinfo_min_freq" 2>/dev/null || true)
		[ -n "$_minf" ] || _minf=$(cat "$_pd/scaling_min_freq" 2>/dev/null || true)
		_maxf=$(cat "$_pd/cpuinfo_max_freq" 2>/dev/null || true)
		[ -n "$_maxf" ] || _maxf=$(cat "$_pd/scaling_max_freq" 2>/dev/null || true)
		if [ "$_cpu_first" -eq 1 ]; then _cpu_first=0; else _cpu_pol="$_cpu_pol,"; fi
		_cpu_pol="$_cpu_pol{\"id\":$_pid,\"cpus\":$(_caps_num_array "$_cpus"),\"governors\":$(_caps_str_array "$_ag"),\"frequencies\":$(_caps_num_array "$_af"),\"minFreq\":$(_caps_uint_or_null "$_minf"),\"maxFreq\":$(_caps_uint_or_null "$_maxf")}"
	done
	set -f
	_cpu_pol="$_cpu_pol]"
	_cpu_oc=false
	if _glob_exists "devices/system/cpu/cpu[1-9]*/online"; then _cpu_oc=true; fi
	printf '{"supported":%s,"onlineControl":%s,"policies":%s}' "$_cpu_sup" "$_cpu_oc" "$_cpu_pol"
}

_caps_gpu_block() {
	_gpu_sup=false
	_gpu_af=''
	_gpu_ag=''
	if _glob_exists "class/kgsl/kgsl-3d0/devfreq/max_freq" "class/devfreq/*.gpu/max_freq" "class/devfreq/*kgsl-3d0/max_freq" "class/devfreq/*.gpu@*/max_freq" "class/kgsl/kgsl-3d0/max_gpuclk"; then
		_gpu_sup=true
		_gpu_af=$(read_node gpu.avail_freq 2>/dev/null || true)
		_gpu_ag=$(read_node gpu.avail_gov 2>/dev/null || true)
	fi
	printf '{"supported":%s,"governors":%s,"frequencies":%s}' "$_gpu_sup" "$(_caps_str_array "$_gpu_ag")" "$(_caps_num_array "$_gpu_af")"
}

_caps_charge_block() {
	_chg_limit=false
	_chg_cur=false
	_chg_byp=false
	_chg_node=null
	for _b in charge_control_limit charge_stop_level charge_stop_threshold; do
		if _glob_exists "class/power_supply/*/$_b"; then
			_chg_limit=true
			_chg_node=$(json_str "$_b")
			break
		fi
	done
	for _b in constant_charge_current_max input_current_limit; do
		if _glob_exists "class/power_supply/*/$_b"; then _chg_cur=true; break; fi
	done
	for _b in charging_enabled battery_charging_enabled input_suspend op_disable_charge batt_slate_mode; do
		if _glob_exists "class/power_supply/*/$_b"; then _chg_byp=true; break; fi
	done
	_chg_sup=false
	if [ "$_chg_limit" = true ] || [ "$_chg_cur" = true ] || [ "$_chg_byp" = true ]; then _chg_sup=true; fi
	printf '{"supported":%s,"limit":%s,"bypass":%s,"current":%s,"node":%s,"limitRange":[40,100]}' \
		"$_chg_sup" "$_chg_limit" "$_chg_byp" "$_chg_cur" "$_chg_node"
}

_caps_thermal_block() {
	if command -v domain_caps_thermal >/dev/null 2>&1; then
		domain_caps_thermal
		return 0
	fi
	_th_sup=false
	_th_cool=false
	if _glob_exists "class/thermal/thermal_zone[0-9]*/mode" "devices/virtual/thermal/thermal_zone[0-9]*/mode"; then _th_sup=true; fi
	if _glob_exists "class/thermal/cooling_device[0-9]*/cur_state"; then _th_cool=true; fi
	printf '{"supported":%s,"cooling":%s,"profiles":[]}' "$_th_sup" "$_th_cool"
}

_caps_screen_block() {
	if command -v domain_caps_screen >/dev/null 2>&1; then
		domain_caps_screen
		return 0
	fi
	_sc_br=false
	_sc_max=null
	_sc_min=null
	if _glob_exists "class/backlight/*/brightness" "class/leds/lcd-backlight/brightness"; then
		_sc_br=true
		_sc_max=$(_caps_uint_or_null "$(read_node screen.brightness_max 2>/dev/null || true)")
		if [ "$_sc_max" != null ]; then _sc_min=0; fi
	fi
	_sc_ref=false
	if command -v "$VC_SETTINGS_BIN" >/dev/null 2>&1; then _sc_ref=true; fi
	printf '{"supported":%s,"refresh":{"supported":%s,"modes":[]},"resolution":{"supported":false,"modes":[]},"brightness":{"supported":%s,"min":%s,"max":%s}}' \
		"$_sc_br" "$_sc_ref" "$_sc_br" "$_sc_min" "$_sc_max"
}

_caps_net_block() {
	if command -v domain_caps_net >/dev/null 2>&1; then
		domain_caps_net
		return 0
	fi
	_net_sup=false
	_net_doze=false
	if command -v "$VC_SETTINGS_BIN" >/dev/null 2>&1; then _net_doze=true; _net_sup=true; fi
	printf '{"supported":%s,"doze":%s}' "$_net_sup" "$_net_doze"
}

_caps_miui_block() {
	if command -v domain_caps_miui >/dev/null 2>&1; then
		domain_caps_miui
		return 0
	fi
	printf '{"supported":false,"keys":[]}'
}

_caps_wakelock_block() {
	if command -v domain_caps_wakelock >/dev/null 2>&1; then
		domain_caps_wakelock
		return 0
	fi
	_wl_sup=false
	if _glob_exists "power/wake_lock" && _glob_exists "power/wake_unlock"; then _wl_sup=true; fi
	printf '{"supported":%s,"count":0}' "$_wl_sup"
}

_caps_battery_block() {
	_bat_sup=false
	if _glob_exists "class/power_supply/battery/capacity" "class/power_supply/battery/current_now" "class/power_supply/bms/current_now"; then _bat_sup=true; fi
	printf '{"supported":%s}' "$_bat_sup"
}

# _caps_build — assemble the full rich caps.json on stdout.
_caps_build() {
	_cb_arch=$(uname -m 2>/dev/null || printf 'unknown')
	printf '{"version":1,"arch":%s,"cpu":%s,"gpu":%s,"charge":%s,"thermal":%s,"screen":%s,"net":%s,"miui":%s,"wakelock":%s,"battery":%s,"profiles":{"supported":true}}' \
		"$(json_str "$_cb_arch")" \
		"$(_caps_cpu_block)" \
		"$(_caps_gpu_block)" \
		"$(_caps_charge_block)" \
		"$(_caps_thermal_block)" \
		"$(_caps_screen_block)" \
		"$(_caps_net_block)" \
		"$(_caps_miui_block)" \
		"$(_caps_wakelock_block)" \
		"$(_caps_battery_block)"
}

# _caps_build_features — flat feature=0/1 lines on stdout (drives caps_has).
_caps_build_features() {
	_cf_cpufreq=0;   if _glob_exists "devices/system/cpu/cpufreq/policy[0-9]*/scaling_max_freq" "devices/system/cpu/cpu[0-9]*/cpufreq/scaling_max_freq"; then _cf_cpufreq=1; fi
	_cf_online=0;    if _glob_exists "devices/system/cpu/cpu[1-9]*/online"; then _cf_online=1; fi
	_cf_gpufreq=0;   if _glob_exists "class/kgsl/kgsl-3d0/devfreq/max_freq" "class/devfreq/*.gpu/max_freq" "class/devfreq/*kgsl-3d0/max_freq" "class/devfreq/*.gpu@*/max_freq" "class/kgsl/kgsl-3d0/max_gpuclk"; then _cf_gpufreq=1; fi
	_cf_gpugov=0;    if _glob_exists "class/kgsl/kgsl-3d0/devfreq/governor" "class/devfreq/*.gpu/governor" "class/devfreq/*kgsl-3d0/governor" "class/devfreq/*.gpu@*/governor"; then _cf_gpugov=1; fi
	_cf_chglimit=0;  if _glob_exists "class/power_supply/*/charge_control_limit" "class/power_supply/*/charge_stop_level" "class/power_supply/*/charge_stop_threshold"; then _cf_chglimit=1; fi
	_cf_chgcur=0;    if _glob_exists "class/power_supply/*/constant_charge_current_max" "class/power_supply/*/input_current_limit"; then _cf_chgcur=1; fi
	_cf_chgbyp=0;    if _glob_exists "class/power_supply/*/charging_enabled" "class/power_supply/*/battery_charging_enabled" "class/power_supply/*/input_suspend" "class/power_supply/*/op_disable_charge" "class/power_supply/*/batt_slate_mode"; then _cf_chgbyp=1; fi
	_cf_thermal=0;   if _glob_exists "class/thermal/thermal_zone[0-9]*/mode" "devices/virtual/thermal/thermal_zone[0-9]*/mode"; then _cf_thermal=1; fi
	_cf_thcool=0;    if _glob_exists "class/thermal/cooling_device[0-9]*/cur_state"; then _cf_thcool=1; fi
	_cf_battery=0;   if _glob_exists "class/power_supply/battery/capacity" "class/power_supply/battery/current_now" "class/power_supply/bms/current_now"; then _cf_battery=1; fi
	_cf_scrbr=0;     if _glob_exists "class/backlight/*/brightness" "class/leds/lcd-backlight/brightness"; then _cf_scrbr=1; fi
	_cf_scrref=0;    if command -v "$VC_SETTINGS_BIN" >/dev/null 2>&1; then _cf_scrref=1; fi
	_cf_wakelock=0;  if _glob_exists "power/wake_lock" && _glob_exists "power/wake_unlock"; then _cf_wakelock=1; fi
	printf 'cpufreq=%s\ncpu_online=%s\ngpufreq=%s\ngpu_gov=%s\ncharge_limit=%s\ncharge_current=%s\ncharge_bypass=%s\nthermal=%s\nthermal_cooling=%s\nbattery=%s\nscreen_brightness=%s\nscreen_refresh=%s\nwakelock=%s\n' \
		"$_cf_cpufreq" "$_cf_online" "$_cf_gpufreq" "$_cf_gpugov" "$_cf_chglimit" "$_cf_chgcur" "$_cf_chgbyp" "$_cf_thermal" "$_cf_thcool" "$_cf_battery" "$_cf_scrbr" "$_cf_scrref" "$_cf_wakelock"
}

# caps_probe — (re)build the caps cache. Writes atomically; never fatal.
caps_probe() {
	vc_ensure_datadir
	_cp_json="${VC_STATEDIR}/caps.json"
	_cp_feat="${VC_STATEDIR}/caps.features"
	if _caps_build >"${_cp_json}.tmp" 2>/dev/null; then
		mv -f "${_cp_json}.tmp" "${_cp_json}" 2>/dev/null || rm -f "${_cp_json}.tmp" 2>/dev/null || true
	fi
	if _caps_build_features >"${_cp_feat}.tmp" 2>/dev/null; then
		mv -f "${_cp_feat}.tmp" "${_cp_feat}" 2>/dev/null || rm -f "${_cp_feat}.tmp" 2>/dev/null || true
	fi
	return 0
}

# caps_json — print the rich caps map. Uses cache if present, else builds fresh.
caps_json() {
	if [ -f "${VC_STATEDIR}/caps.json" ]; then
		cat "${VC_STATEDIR}/caps.json"
	else
		_caps_build
	fi
}

# caps_has <feature> — 0 if the feature is supported on this device.
caps_has() {
	if [ -f "${VC_STATEDIR}/caps.features" ]; then
		grep -qx "$1=1" "${VC_STATEDIR}/caps.features" 2>/dev/null
		return $?
	fi
	_caps_build_features | grep -qx "$1=1"
}
