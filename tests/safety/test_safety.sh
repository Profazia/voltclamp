#!/bin/sh
# VoltClamp — SAFETY-CRITICAL domain tests (BE_2).
#
# Exercises every §3 invariant against a fake-sysfs tree through the real lib/
# (BE_1) + my domain handlers, via the mini-dispatcher (each call is a fresh
# `set -euf` process, exactly like a real `vc` invocation). Asserts the CSO's
# adversarial cases: cpu0/last-CPU offline REFUSED, out-of-range freq
# REJECTED/snapped, inverted min/max handled, charge %<40/>100 rejected, battery
# fault aborts, bypass off-by-default + polarity + watchdog revert, thermal floor
# cannot be bypassed / not-all-zones-disabled, panic-reset restores stock.
#
# Run:  sh tests/safety/test_safety.sh
# Exit: 0 all green, 1 if any assertion failed.

# This driver is NOT set -e (it must continue past a failed assertion).
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)

RUNNER="$ROOT/tests/harness/run-domain.sh"
FAKE=$(mktemp -d 2>/dev/null || echo /tmp/vc-fakesys.$$)
DATA=$(mktemp -d 2>/dev/null || echo /tmp/vc-data.$$)

VC_LIBDIR="$ROOT/module/bin/lib"
VC_DOMAINDIR="$ROOT/module/bin/domains"
VC_SYSFS_ROOT="$FAKE"
VC_DATADIR="$DATA"
VC_MODDIR="$ROOT/module"
export VC_LIBDIR VC_DOMAINDIR VC_SYSFS_ROOT VC_DATADIR VC_MODDIR

PASS=0
FAIL=0

cleanup() { rm -rf "$FAKE" "$DATA" 2>/dev/null; }
trap cleanup EXIT

mkf() { # mkf <relpath> <contents>
  _p="$FAKE/$1"
  mkdir -p "$(dirname "$_p")"
  printf '%s\n' "$2" > "$_p"
}

nodeval() { cat "$FAKE/$1" 2>/dev/null | tr -d '\n'; }

RUN() { OUT=$(sh "$RUNNER" "$@" 2>&1); RC=$?; }

ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n     -> %s\n' "$1" "$2"; }

expect_rc_ok()   { if [ "$RC" -eq 0 ]; then ok "$1"; else bad "$1" "rc=$RC out=$OUT"; fi; }
expect_rc_fail() { if [ "$RC" -ne 0 ]; then ok "$1"; else bad "$1" "expected failure, rc=0 out=$OUT"; fi; }
expect_out()     { case "$OUT" in *"$2"*) ok "$1" ;; *) bad "$1" "out lacks '$2': $OUT" ;; esac; }
expect_node()    { _v=$(nodeval "$2"); if [ "$_v" = "$3" ]; then ok "$1"; else bad "$1" "node $2='$_v' expected '$3'"; fi; }
expect_file()    { if [ -f "$2" ]; then ok "$1"; else bad "$1" "missing file $2"; fi; }
expect_nofile()  { if [ ! -f "$2" ]; then ok "$1"; else bad "$1" "unexpected file $2"; fi; }

build_fake() {
  # --- CPU: two policies (little policy0, big policy4) ---
  for pol in policy0 policy4; do
    base="devices/system/cpu/cpufreq/$pol"
    mkf "$base/scaling_governor" schedutil
  done
  mkf "devices/system/cpu/cpufreq/policy0/scaling_available_frequencies" "300000 600000 1200000 1804800"
  mkf "devices/system/cpu/cpufreq/policy0/scaling_available_governors" "schedutil performance powersave"
  mkf "devices/system/cpu/cpufreq/policy0/scaling_min_freq" 300000
  mkf "devices/system/cpu/cpufreq/policy0/scaling_max_freq" 1804800
  mkf "devices/system/cpu/cpufreq/policy0/scaling_cur_freq" 600000
  mkf "devices/system/cpu/cpufreq/policy0/affected_cpus" "0 1 2 3"
  mkf "devices/system/cpu/cpufreq/policy0/cpuinfo_min_freq" 300000
  mkf "devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq" 1804800
  mkf "devices/system/cpu/cpufreq/policy4/scaling_available_frequencies" "710400 1400000 2400000"
  mkf "devices/system/cpu/cpufreq/policy4/scaling_available_governors" "schedutil performance powersave"
  mkf "devices/system/cpu/cpufreq/policy4/scaling_min_freq" 710400
  mkf "devices/system/cpu/cpufreq/policy4/scaling_max_freq" 2400000
  mkf "devices/system/cpu/cpufreq/policy4/scaling_cur_freq" 1400000
  mkf "devices/system/cpu/cpufreq/policy4/affected_cpus" "4 5 6 7"
  mkf "devices/system/cpu/cpufreq/policy4/cpuinfo_min_freq" 710400
  mkf "devices/system/cpu/cpufreq/policy4/cpuinfo_max_freq" 2400000
  n=0
  while [ "$n" -le 7 ]; do
    mkf "devices/system/cpu/cpu$n/online" 1
    n=$((n+1))
  done

  # --- GPU: kgsl ---
  gb="class/kgsl/kgsl-3d0/devfreq"
  mkf "$gb/max_freq" 585000000
  mkf "$gb/min_freq" 257000000
  mkf "$gb/governor" msm-adreno-tz
  mkf "$gb/available_frequencies" "257000000 390000000 585000000"
  mkf "$gb/available_governors" "msm-adreno-tz performance powersave"
  mkf "$gb/cur_freq" 390000000

  # --- Charge: battery supply ---
  cb="class/power_supply/battery"
  mkf "$cb/charge_control_limit" 100
  mkf "$cb/charge_control_limit_max" 100
  mkf "$cb/input_suspend" 0
  mkf "$cb/charging_enabled" 1
  mkf "$cb/temp" 300
  mkf "$cb/capacity" 80
  mkf "$cb/status" Charging
  mkf "$cb/health" Good
  mkf "$cb/current_now" -450000
  mkf "$cb/voltage_now" 4100000

  # --- Thermal: cpu/gpu (relaxable) + skin/battery (critical) ---
  mkf "class/thermal/thermal_zone0/type" cpu-0-0
  mkf "class/thermal/thermal_zone0/mode" enabled
  mkf "class/thermal/thermal_zone0/temp" 45000
  mkf "class/thermal/thermal_zone1/type" gpuss-0
  mkf "class/thermal/thermal_zone1/mode" enabled
  mkf "class/thermal/thermal_zone1/temp" 44000
  mkf "class/thermal/thermal_zone2/type" skin-therm
  mkf "class/thermal/thermal_zone2/mode" enabled
  mkf "class/thermal/thermal_zone2/temp" 38000
  mkf "class/thermal/thermal_zone3/type" battery
  mkf "class/thermal/thermal_zone3/mode" enabled
  mkf "class/thermal/thermal_zone3/temp" 30000
  mkf "class/thermal/cooling_device0/cur_state" 0
}

echo "== VoltClamp safety tests =="
build_fake
RUN caps_probe
echo "-- capability probe: rc=$RC"

echo "-- CPU invariants (M7) --"
RUN domain_set_cpu cpu.online.0 0
expect_rc_fail "cpu0 offline REFUSED"
expect_out     "cpu0 offline error code out_of_range" out_of_range

# last-CPU floor: take cpu1..7 offline (only cpu0 online), then refuse further
n=1; while [ "$n" -le 7 ]; do printf '0\n' > "$FAKE/devices/system/cpu/cpu$n/online"; n=$((n+1)); done
RUN domain_set_cpu cpu.online.1 0
expect_rc_fail "last online CPU offline REFUSED (floor>=1)"
# restore all online
n=1; while [ "$n" -le 7 ]; do printf '1\n' > "$FAKE/devices/system/cpu/cpu$n/online"; n=$((n+1)); done

RUN domain_set_cpu cpu.online.7 0
expect_rc_ok  "offline a non-last CPU allowed"
expect_node   "cpu7 went offline" "devices/system/cpu/cpu7/online" 0
printf '1\n' > "$FAKE/devices/system/cpu/cpu7/online"

RUN domain_set_cpu cpu.maxfreq abc
expect_rc_fail "garbage freq REJECTED (not uint)"

RUN domain_set_cpu cpu.maxfreq 1000000
expect_rc_ok "maxfreq snaps within available set"
expect_node  "policy0 max snapped to 1200000" "devices/system/cpu/cpufreq/policy0/scaling_max_freq" 1200000
expect_node  "policy4 max snapped to 710400"  "devices/system/cpu/cpufreq/policy4/scaling_max_freq" 710400

RUN domain_set_cpu cpu.minfreq 1804800
expect_rc_ok "minfreq above max -> reordered, no inversion"
expect_node  "policy0 max raised to 1804800" "devices/system/cpu/cpufreq/policy0/scaling_max_freq" 1804800
expect_node  "policy0 min set to 1804800"    "devices/system/cpu/cpufreq/policy0/scaling_min_freq" 1804800

RUN domain_set_cpu cpu.governor performance
expect_rc_ok "valid governor accepted"
expect_node  "policy0 governor=performance" "devices/system/cpu/cpufreq/policy0/scaling_governor" performance

RUN domain_set_cpu cpu.governor bogusgov
expect_rc_fail "invalid governor REJECTED"

echo "-- Charge invariants (M8) --"
RUN domain_set_charge charge.limit 30
expect_rc_fail "charge limit <40 REJECTED"
RUN domain_set_charge charge.limit 150
expect_rc_fail "charge limit >100 REJECTED"
RUN domain_set_charge charge.limit 80
expect_rc_ok "charge limit 80 accepted"
expect_node  "charge_control_limit=80" "class/power_supply/battery/charge_control_limit" 80

printf '500\n' > "$FAKE/class/power_supply/battery/temp"   # 50.0 C
RUN domain_set_charge charge.limit 85
expect_rc_fail "charge write ABORTED on hot battery"
expect_out     "battery_fault surfaced" battery_fault
printf '300\n' > "$FAKE/class/power_supply/battery/temp"

RUN domain_set_charge charge.bypass 1
expect_rc_ok "bypass explicit enable ok"
expect_node  "input_suspend=1 (direct polarity)" "class/power_supply/battery/input_suspend" 1
expect_file "bypass watchdog armed" "$DATA/state/watchdog.d/charge-bypass"

RUN domain_set_charge charge.bypass 0
expect_rc_ok "bypass disable ok"
expect_node  "input_suspend=0" "class/power_supply/battery/input_suspend" 0
expect_nofile "bypass watchdog disarmed" "$DATA/state/watchdog.d/charge-bypass"

# polarity: no input_suspend -> falls to charging_enabled (INVERTED)
mv "$FAKE/class/power_supply/battery/input_suspend" "$FAKE/class/power_supply/battery/.input_suspend.hidden"
printf '1\n' > "$FAKE/class/power_supply/battery/charging_enabled"
RUN domain_set_charge charge.bypass 1
expect_rc_ok "bypass via charging_enabled ok"
expect_node  "charging_enabled=0 (inverted polarity = bypass ON)" "class/power_supply/battery/charging_enabled" 0
RUN domain_set_charge charge.bypass 0
expect_node  "charging_enabled=1 (charging re-enabled)" "class/power_supply/battery/charging_enabled" 1
mv "$FAKE/class/power_supply/battery/.input_suspend.hidden" "$FAKE/class/power_supply/battery/input_suspend"

echo "-- Thermal invariants (M9) --"
RUN domain_set_thermal thermal.profile disabled
expect_rc_fail "no 'disabled' profile — floor cannot be bypassed"
RUN domain_set_thermal thermal.profile off
expect_rc_fail "no 'off' profile"

RUN domain_set_thermal thermal.profile performance
expect_rc_ok "performance profile applied"
expect_node  "cpu zone relaxed (disabled)"  "class/thermal/thermal_zone0/mode" disabled
expect_node  "gpu zone relaxed (disabled)"  "class/thermal/thermal_zone1/mode" disabled
expect_node  "SKIN zone stays ENABLED (floor)"    "class/thermal/thermal_zone2/mode" enabled
expect_node  "BATTERY zone stays ENABLED (floor)" "class/thermal/thermal_zone3/mode" enabled
expect_file "thermal watchdog armed" "$DATA/state/watchdog.d/thermal"

# watchdog: push a relaxed zone over trip; tick must restore protective throttling
printf '90000\n' > "$FAKE/class/thermal/thermal_zone0/temp"   # 90 C > 85 C trip
RUN domain_watchdog_tick
expect_rc_ok "watchdog tick ran"
expect_node  "cpu zone RE-ENABLED after trip" "class/thermal/thermal_zone0/mode" enabled
expect_node  "gpu zone RE-ENABLED after trip" "class/thermal/thermal_zone1/mode" enabled
expect_nofile "thermal watchdog cleared after restore" "$DATA/state/watchdog.d/thermal"
printf '45000\n' > "$FAKE/class/thermal/thermal_zone0/temp"

RUN domain_set_thermal thermal.profile balanced
expect_rc_ok "balanced restore applied"

# charge-bypass watchdog deadline revert
printf '1\n' > "$FAKE/class/power_supply/battery/input_suspend"
mkdir -p "$DATA/state/watchdog.d"
{ echo "type charge-bypass"; echo "node class/power_supply/battery/input_suspend"; echo "basename input_suspend"; echo "deadline 100"; } > "$DATA/state/watchdog.d/charge-bypass"
RUN domain_watchdog_tick
expect_node "charge bypass auto-reverted at deadline" "class/power_supply/battery/input_suspend" 0
expect_nofile "expired bypass descriptor cleared" "$DATA/state/watchdog.d/charge-bypass"

echo "-- Panic-reset hooks (M14) --"
printf 'disabled\n' > "$FAKE/class/thermal/thermal_zone0/mode"
RUN domain_panic_reset_thermal
expect_node "panic re-enables thermal zone" "class/thermal/thermal_zone0/mode" enabled
printf '1\n' > "$FAKE/class/power_supply/battery/input_suspend"
RUN domain_panic_reset_charge
expect_node "panic clears charge bypass" "class/power_supply/battery/input_suspend" 0
printf '0\n' > "$FAKE/devices/system/cpu/cpu5/online"
RUN domain_panic_reset_cpu
expect_node "panic re-onlines CPU" "devices/system/cpu/cpu5/online" 1

echo "-- GET readers --"
RUN domain_get_cpu
expect_out "get cpu supported" '"supported":true'
expect_out "get cpu has policies" '"policies"'
RUN domain_get_charge
expect_out "get charge battery tempDeciC" 'tempDeciC'
RUN domain_get_thermal
expect_out "get thermal floorEnforced" '"floorEnforced":true'
RUN domain_get_gpu
expect_out "get gpu supported" '"supported":true'

echo
echo "== RESULT: $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
