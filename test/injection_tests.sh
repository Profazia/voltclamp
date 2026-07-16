#!/system/bin/sh
# shellcheck shell=sh
#
# injection_tests.sh — HOSTILE-PARAM suite (CONTRACT §10.4, CSO C1/C5/C7).
#
# For representative WRITE actions across EVERY domain, feed malicious input:
#   path traversal (../.., absolute, symlink-ish), command injection (; $() `` &&),
#   out-of-range / non-numeric numbers, unknown enums, deny-listed packages
#   (C7), bad package/wakelock names, malformed args, and unknown action ids.
# ASSERT each is REJECTED with the correct CONTRACT §6 code (40/41/42/60).
# Runs against WS1 dispatch.sh in DRYRUN with a fixture /sys tree — zero device.
#
# A handful of POSITIVE controls (valid input -> code 0) prove the suite
# rejects because input is hostile, not because everything fails.
#
# Skips gracefully (exit 0, SKIPPED banner) if dispatch.sh is not present yet.
# Pure POSIX sh, no bashisms.
#
# SC2016 is disabled file-wide ON PURPOSE: the hostile payloads use single
# quotes precisely so `$(...)`/backticks are NOT expanded by this shell and
# reach the engine as inert literal bytes — which is exactly what we test.
# shellcheck disable=SC2016

set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=test/lib.sh
. "$SCRIPT_DIR/lib.sh"
REPO=$(lib_repo_root "$SCRIPT_DIR")

DISPATCH="$REPO/engine/dispatch.sh"
if [ ! -f "$DISPATCH" ]; then
    printf 'INJECTION: SKIPPED — engine/dispatch.sh not present yet (WS1).\n'
    exit 0
fi

SYSROOT="$REPO/test/fixtures/sysroot"
TESTMOD=$(make_testmod "$REPO") || { printf 'INJECTION: ERROR building test module\n' >&2; exit 2; }
cleanup() { [ -n "${TESTMOD:-}" ] && rm -rf "$TESTMOD"; }
trap cleanup EXIT INT TERM

# Run one dispatch call (args JSON gets base64-encoded) and assert the code.
expect_code() {
    _exp=$1; _act=$2; _args=$3; _desc=$4
    _b=$(b64 "$_args")
    _out=$(MODDIR="$TESTMOD" SYSFS_ROOT="$SYSROOT" DRYRUN=1 \
        sh "$DISPATCH" "$_act" "$_b" 2>/dev/null)
    t_assert_eq "$_exp" "$(json_code "$_out")" "$_desc"
}

# Same, but pass a RAW (already-broken) base64 arg without re-encoding.
expect_code_raw() {
    _exp=$1; _act=$2; _rawarg=$3; _desc=$4
    _out=$(MODDIR="$TESTMOD" SYSFS_ROOT="$SYSROOT" DRYRUN=1 \
        sh "$DISPATCH" "$_act" "$_rawarg" 2>/dev/null)
    t_assert_eq "$_exp" "$(json_code "$_out")" "$_desc"
}

# Assert a VALID request was ACCEPTED (not rejected by validation/deny/extreme):
# code 0 (applied/dry-run) OR 44 (node/tool absent on this host -> skipped). Used
# for actions that need Android tooling (pm) unavailable in a device-free run.
expect_accepted() {
    _act=$1; _args=$2; _desc=$3
    _b=$(b64 "$_args")
    _out=$(MODDIR="$TESTMOD" SYSFS_ROOT="$SYSROOT" DRYRUN=1 \
        sh "$DISPATCH" "$_act" "$_b" 2>/dev/null)
    _c=$(json_code "$_out")
    case "$_c" in
        0|44) t_pass "$_desc" ;;
        *) t_fail "$_desc (expected accepted [0|44], got [$_c])" ;;
    esac
}

printf 'INJECTION suite (DRYRUN, fixture /sys) — every hostile input must be rejected\n\n'

# ---- CPU (WS2) : enum + int-range + core guard ----
expect_code 42 cpu.set_governor '{"governor":"performance; rm -rf /"}' 'cpu.set_governor: command-injection ; rejected'
expect_code 42 cpu.set_governor '{"governor":"ondemand`id`"}'          'cpu.set_governor: backtick injection rejected'
expect_code 42 cpu.set_governor '{"governor":"ondemand$(reboot)"}'      'cpu.set_governor: $() injection rejected'
expect_code 42 cpu.set_governor '{"governor":"schedutil && reboot"}'    'cpu.set_governor: && chaining rejected'
expect_code 42 cpu.set_governor '{"governor":"../../etc/passwd"}'       'cpu.set_governor: path traversal rejected'
expect_code 42 cpu.set_governor '{"governor":"bogusgov"}'               'cpu.set_governor: unknown enum rejected'
expect_code 42 cpu.set_max_freq  '{"freq":-1}'                          'cpu.set_max_freq: negative rejected'
expect_code 42 cpu.set_max_freq  '{"freq":999999999}'                   'cpu.set_max_freq: above-max rejected'
expect_code 42 cpu.set_max_freq  '{"freq":"abc"}'                       'cpu.set_max_freq: non-numeric rejected'
expect_code 42 cpu.set_max_freq  '{"freq":"1000000; rm -rf /"}'         'cpu.set_max_freq: numeric+injection rejected'
expect_code 42 cpu.set_min_freq  '{"freq":0}'                           'cpu.set_min_freq: below-min rejected'
expect_code 42 cpu.set_core      '{"core":0,"online":0}'                'cpu.set_core: offlining cpu0 refused (C6)'
expect_code 42 cpu.set_core      '{"core":99,"online":0}'               'cpu.set_core: out-of-range core rejected'
expect_code 42 cpu.set_core      '{"core":2,"online":"maybe"}'          'cpu.set_core: non-bool online rejected'
expect_code 42 cpu.set_core      '{"core":"$(id)","online":1}'          'cpu.set_core: injection in core rejected'

# ---- GPU (WS2) : enum + int-range ----
expect_code 42 gpu.set_governor '{"governor":"powersave; reboot"}'      'gpu.set_governor: injection rejected'
expect_code 42 gpu.set_governor '{"governor":"bogus"}'                  'gpu.set_governor: unknown enum rejected'
expect_code 42 gpu.set_max_freq '{"freq":-5}'                           'gpu.set_max_freq: negative rejected'
expect_code 42 gpu.set_max_freq '{"freq":"9e9"}'                        'gpu.set_max_freq: non-integer rejected'

# ---- CHARGING (WS2) : int-range + extreme gate ----
expect_code 42 charging.set_limit '{"limit":150}'                       'charging.set_limit: >100 rejected'
expect_code 42 charging.set_limit '{"limit":-5}'                        'charging.set_limit: negative rejected'
expect_code 42 charging.set_limit '{"limit":"abc"}'                     'charging.set_limit: non-numeric rejected'
expect_code 42 charging.set_limit '{"limit":"50; rm -rf /"}'            'charging.set_limit: numeric+injection rejected'
expect_code 60 charging.set_fastcharge '{"enable":1}'                   'charging.set_fastcharge(1): extreme w/o confirm -> 60'

# ---- THERMAL (WS2) : enum (additive cooling only — NOT extreme) ----
expect_code 42 thermal.set_profile '{"profile":"bogus"}'                'thermal.set_profile: unknown enum rejected'
expect_code 42 thermal.set_profile '{"profile":"light; reboot"}'        'thermal.set_profile: injection rejected'
expect_code  0 thermal.set_profile '{"profile":"aggressive"}'           'thermal.set_profile(aggressive): valid additive-cooling -> 0'

# ---- DOZE (WS3) : bool ----
expect_code 42 doze.set_aggressive '{"enabled":"yes"}'                  'doze.set_aggressive: non-bool rejected'
expect_code 42 doze.set_aggressive '{"enabled":"1;reboot"}'             'doze.set_aggressive: injection rejected'
expect_code 42 doze.set_aggressive '{"enabled":"$(id)"}'                'doze.set_aggressive: $() rejected'

# ---- NETWORK (WS3) : bool + required-arg ----
expect_code 42 network.set_screenoff_data   '{"enabled":"maybe"}'       'network.set_screenoff_data: non-bool rejected'
expect_code 42 network.set_screenoff_radios '{}'                        'network.set_screenoff_radios: missing radio rejected'
expect_code 42 network.set_screenoff_radios '{"wifi":"2"}'              'network.set_screenoff_radios: non-bool rejected'

# ---- SCREEN (WS3) : int-range + extreme gate ----
expect_code 42 screen.set_refresh    '{"rate":0}'                       'screen.set_refresh: below-min rejected'
expect_code 42 screen.set_refresh    '{"rate":500}'                     'screen.set_refresh: above-max rejected'
expect_code 42 screen.set_refresh    '{"rate":"60;reboot"}'             'screen.set_refresh: injection rejected'
expect_code 42 screen.set_brightness '{"value":-1}'                     'screen.set_brightness: negative rejected'
expect_code 42 screen.set_brightness '{"value":256}'                    'screen.set_brightness: >255 rejected'
expect_code 42 screen.set_brightness '{"value":"$(id)"}'                'screen.set_brightness: injection rejected'
expect_code 60 screen.set_resolution '{"width":1080,"height":1920}'     'screen.set_resolution: extreme w/o confirm -> 60'

# ---- BLOAT (WS3) : package regex + C7 deny-list ----
expect_code 42 bloat.disable '{"package":";rm -rf /"}'                  'bloat.disable: injection pkg rejected (bad regex)'
expect_code 42 bloat.disable '{"package":"com.x$(id)"}'                 'bloat.disable: $() in pkg rejected'
expect_code 42 bloat.disable '{"package":"com.evil`id`"}'               'bloat.disable: backtick pkg rejected'
expect_code 42 bloat.disable '{"package":"../../etc/passwd"}'           'bloat.disable: path-traversal pkg rejected'
expect_code 42 bloat.disable '{"package":""}'                           'bloat.disable: empty pkg rejected'
LONGPKG=""; i=0; while [ "$i" -lt 300 ]; do LONGPKG="${LONGPKG}a"; i=$((i + 1)); done
expect_code 42 bloat.disable "{\"package\":\"$LONGPKG\"}"               'bloat.disable: 300-char pkg rejected (length)'
expect_code 42 bloat.disable '{"package":"com.android.systemui"}'      'bloat.disable: systemui denied (C7)'
expect_code 42 bloat.disable '{"package":"com.android.phone"}'         'bloat.disable: phone denied (C7)'
expect_code 42 bloat.disable '{"package":"com.android.settings"}'      'bloat.disable: settings denied (C7)'
expect_code 42 bloat.disable '{"package":"com.android.keyguard"}'      'bloat.disable: keyguard denied (C7)'
expect_code 42 bloat.disable '{"package":"com.android.packageinstaller"}' 'bloat.disable: packageinstaller denied (C7)'
expect_code 42 bloat.disable '{"package":"com.google.android.apps.nexuslauncher"}' 'bloat.disable: launcher denied (C7)'
expect_code 42 bloat.disable '{"package":"me.weishu.kernelsu"}'        'bloat.disable: KernelSU denied (C7)'
expect_code 42 bloat.disable '{"package":"com.topjohnwu.magisk"}'      'bloat.disable: Magisk denied (C7)'

# ---- WAKELOCK (WS3) : name regex ----
expect_code 42 wakelock.block '{"name":"; rm -rf /"}'                   'wakelock.block: injection name rejected'
expect_code 42 wakelock.block '{"name":"$(reboot)"}'                    'wakelock.block: $() name rejected'
expect_code 42 wakelock.block '{"name":"../../x"}'                      'wakelock.block: traversal name rejected'
expect_code 42 wakelock.block '{"name":""}'                            'wakelock.block: empty name rejected'

# ---- DISPATCH-LEVEL : unknown action (40) + malformed args (41) ----
expect_code 40 cpu.evil                    '{}'                         'unknown action id -> 40'
expect_code 40 'cpu.set_governor; rm -rf /' '{}'                        'action id with ; -> 40 (never executed)'
expect_code 40 '../../etc/passwd'          '{}'                         'action id path traversal -> 40'
expect_code_raw 41 cpu.set_governor '!!!not-base64!!!'                  'malformed base64 args -> 41'
expect_code    41 cpu.set_governor '"just a string not an object"'      'non-object JSON args -> 41'

# ---- POSITIVE CONTROLS : valid input must SUCCEED (code 0) ----
expect_code 0 cpu.set_governor '{"governor":"powersave"}'               'CONTROL cpu.set_governor(powersave) valid -> 0'
expect_code 0 charging.set_limit '{"limit":80}'                         'CONTROL charging.set_limit(80) valid -> 0'
expect_code 0 screen.set_brightness '{"value":100}'                     'CONTROL screen.set_brightness(100) valid -> 0'
expect_code 0 thermal.set_profile '{"profile":"moderate"}'              'CONTROL thermal.set_profile(moderate) valid -> 0'
# bloat needs Android pm (absent device-free) -> a VALID pkg is ACCEPTED (0) or skipped (44), never wrongly rejected.
expect_accepted bloat.disable '{"package":"com.facebook.katana"}'       'CONTROL bloat.disable(non-critical) accepted (not rejected)'

t_summary "INJECTION"
