#!/bin/sh
# VoltClamp — unified test harness (BE_1 / CORE).
#
# Proves the SAFETY + VALIDATION logic of the real `vc` dispatcher end-to-end,
# since we cannot flash a device. Three layers:
#   1. vc-dispatch cases — drive the REAL module/bin/vc against tests/fake-sysfs
#      with VC_SYSFS_ROOT / VC_DATADIR overrides (injection, arity, profiles,
#      telemetry, panic-reset, apply-boot fail-safe, validators).
#   2. lib-level cases — write_node allowlist + validators, via the existing
#      tests/harness/run-domain.sh mini-dispatcher.
#   3. Delegated suites — BE_2's tests/safety/ and BE_3's tests/soft/ (each is
#      self-contained; we run them and fold their pass/fail into the summary).
#
# This driver is NOT `set -e`: it must continue past a failed assertion so the
# full report prints. Exit 0 iff every case + delegated suite is green.
#
#   Usage:  sh tests/run.sh
#   Exit:   0 = all green, non-zero = at least one failure.

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)

VC="$ROOT/module/bin/vc"
FAKE_SRC="$ROOT/tests/fake-sysfs"
RUN_DOMAIN="$ROOT/tests/harness/run-domain.sh"

# --- isolated, writable working tree (never mutate the committed fixture) -----
WORK=$(mktemp -d 2>/dev/null || echo "/tmp/vc-run.$$")
SYS="$WORK/sys"
DATA="$WORK/data"
STUB="$WORK/stub"
mkdir -p "$SYS" "$DATA" "$STUB"
cp -a "$FAKE_SRC/." "$SYS/" 2>/dev/null || cp -R "$FAKE_SRC/." "$SYS/"

# Stub the android tools pkg-name/app/net validation reaches for, on PATH.
cat > "$STUB/pm" <<'EOF'
#!/bin/sh
[ "$1 $2" = "list packages" ] && printf 'package:com.example.app\npackage:com.android.chrome\n'
exit 0
EOF
cat > "$STUB/am" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$STUB/dumpsys" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "$STUB/pm" "$STUB/am" "$STUB/dumpsys"
PATH="$STUB:$PATH"

export VC_SYSFS_ROOT="$SYS"
export VC_DATADIR="$DATA"
export VC_MODDIR="$ROOT/module"
export VC_LIBDIR="$ROOT/module/bin/lib"
export VC_DOMAINDIR="$ROOT/module/bin/domains"
export PATH

# The vendored jq is built for ARM (the target device). On a non-ARM test host
# it cannot execute, so point lib/json.sh's resolver (`_jq_bin`, which honours
# VC_JQ_BIN first) at a runnable host jq when one is present. On-device this var
# is unset and the correct-arch vendored binary is used. `vc`'s own stock-restore
# already falls back to pure awk, so this only helps the jq-dependent seams
# (automation config validation) run on the host.
if command -v jq >/dev/null 2>&1; then
	VC_JQ_BIN=$(command -v jq)
	export VC_JQ_BIN
fi

PASS=0
FAIL=0

cleanup() { rm -rf "$WORK" 2>/dev/null || true; }
trap cleanup EXIT

ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n     -> %s\n' "$1" "$2"; }

# --- run helpers --------------------------------------------------------------
# VC <args...>          : run the real vc, capture OUT + RC.
# VC_BODY <json> <args> : run vc with a VC_BODY_JSON body.
# VC_STDIN <json> <args>: run vc feeding <json> on stdin.
# We invoke through an explicit `sh` so the harness is portable to a non-Android
# host (the `#!/system/bin/sh` shebang only resolves on-device). On-device the
# shebang + exec bit make `vc` directly executable exactly as service.sh calls it.
VC()       { OUT=$(sh "$VC" "$@" 2>&1); RC=$?; }
VC_BODY()  { _b=$1; shift; OUT=$(VC_BODY_JSON="$_b" sh "$VC" "$@" 2>&1); RC=$?; }
VC_STDIN() { _b=$1; shift; OUT=$(printf '%s' "$_b" | sh "$VC" "$@" 2>&1); RC=$?; }
LIB()      { OUT=$(sh "$RUN_DOMAIN" "$@" 2>&1); RC=$?; }

# --- assertions ---------------------------------------------------------------
expect_ok()   { if [ "$RC" -eq 0 ]; then ok "$1"; else bad "$1" "rc=$RC out=$OUT"; fi; }
expect_fail() { if [ "$RC" -ne 0 ]; then ok "$1"; else bad "$1" "expected failure but rc=0: $OUT"; fi; }
expect_rc()   { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1" "rc=$RC (want $2): $OUT"; fi; }
expect_has()  { case "$OUT" in *"$2"*) ok "$1" ;; *) bad "$1" "output lacks '$2': $OUT" ;; esac; }
expect_no()   { case "$OUT" in *"$2"*) bad "$1" "output UNEXPECTEDLY has '$2': $OUT" ;; *) ok "$1" ;; esac; }
expect_file()   { if [ -f "$2" ]; then ok "$1"; else bad "$1" "missing file $2"; fi; }
expect_nofile() { if [ ! -f "$2" ]; then ok "$1"; else bad "$1" "unexpected file $2"; fi; }

# JSON well-formedness (host python3 if present; else a light envelope check).
json_ok_shape() {
	if command -v python3 >/dev/null 2>&1; then
		if printf '%s' "$OUT" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then
			ok "$1"
		else
			bad "$1" "not valid JSON: $OUT"
		fi
	else
		case "$OUT" in
			'{"ok":'*'}') ok "$1" ;;
			*) bad "$1" "not an envelope: $OUT" ;;
		esac
	fi
}

# Fingerprint every file's content under a tree (order-stable) to prove a
# read-only path performed ZERO writes.
fingerprint() {
	find "$1" -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r _f; do
		printf '%s:' "$_f"; cksum < "$_f"
	done | cksum
}

nodeval() { cat "$SYS/$1" 2>/dev/null | tr -d '\n'; }

echo "=========================================================="
echo " VoltClamp — vc dispatch + safety/validation harness"
echo "=========================================================="

# =============================================================================
echo "-- 1. contract / dispatch surface --"
# =============================================================================
VC --api
expect_ok "--api returns ok"
expect_has "--api returns contract 1" '"contract":1'

VC bogus-subcommand
expect_rc "unknown subcommand rejected (errno 2)" 2
expect_has "unknown subcommand -> bad_subcommand" '"error":"bad_subcommand"'

# unknown subcommand must have ZERO side effects
FP_BEFORE=$(fingerprint "$SYS")
VC totally-not-a-command foo bar
VC set
VC get
FP_AFTER=$(fingerprint "$SYS")
if [ "$FP_BEFORE" = "$FP_AFTER" ]; then ok "rejected commands performed ZERO sysfs writes"; else bad "zero-writes" "sysfs changed after rejected commands"; fi

# =============================================================================
echo "-- 2. arity enforcement --"
# =============================================================================
VC get
expect_has "get with 0 args -> bad_arity" '"error":"bad_arity"'
VC get cpu extra
expect_has "get with 2 args -> bad_arity" '"error":"bad_arity"'
VC set cpu.maxfreq
expect_has "set with 1 arg -> bad_arity" '"error":"bad_arity"'
VC set a b c
expect_has "set with 3 args -> bad_arity" '"error":"bad_arity"'
VC telemetry now
expect_has "telemetry with an arg -> bad_arity" '"error":"bad_arity"'
VC caps x
expect_has "caps with an arg -> bad_arity" '"error":"bad_arity"'

# =============================================================================
echo "-- 3. injection / hostile-value rejection (§2.3, B1) --"
# =============================================================================
VC set cpu.maxfreq "1804800; rm -rf /"
expect_has "semicolon in value rejected" '"error":"bad_arg"'
VC set cpu.maxfreq "1804800|cat"
expect_has "pipe in value rejected" '"error":"bad_arg"'
# shellcheck disable=SC2016  # the literal $(...) IS the hostile value under test
VC set cpu.maxfreq '$(reboot)'
expect_has "command-subst in value rejected" '"error":"bad_arg"'
# shellcheck disable=SC2016  # the literal backticks ARE the hostile value under test
VC set cpu.maxfreq '`id`'
expect_has "backtick in value rejected" '"error":"bad_arg"'
VC set cpu.maxfreq "1804800 evil"
expect_has "space in value rejected" '"error":"bad_arg"'
VC set "cpu.maxfreq;evil" 1804800
expect_has "unknown/hostile key rejected" '"error":"bad_arg"'

# no write reached sysfs on any of the above
if [ "$(nodeval devices/system/cpu/cpufreq/policy0/scaling_max_freq)" = "1804800" ]; then
	ok "hostile set values performed ZERO writes"
else
	bad "hostile-no-write" "policy0 max changed: $(nodeval devices/system/cpu/cpufreq/policy0/scaling_max_freq)"
fi

# =============================================================================
echo "-- 4. per-type validators accept valid + reject hostile (§2.3) --"
# =============================================================================
# uint-clamped: snap to the fake node's available set
VC set cpu.maxfreq 1000000
expect_ok "cpu.maxfreq 1000000 accepted (snaps in-set)"
expect_has "  snapped result is applied" '"applied":true'
if [ "$(nodeval devices/system/cpu/cpufreq/policy0/scaling_max_freq)" = "1017600" ]; then
	ok "  snapped to the nearest ALLOWED freq (1017600)"
else
	bad "snap" "policy0 max = $(nodeval devices/system/cpu/cpufreq/policy0/scaling_max_freq) (want 1017600)"
fi
VC set cpu.maxfreq abc
expect_has "non-uint freq rejected" '"error":"bad_arg"'

# out-of-range uint (charge %) — hard bounds 40..100
VC set charge.limit 30
expect_has "charge.limit 30 (<40) rejected" '"error":"out_of_range"'
VC set charge.limit 150
expect_has "charge.limit 150 (>100) rejected" '"error":"out_of_range"'
VC set charge.limit 80
expect_ok "charge.limit 80 accepted"

# enum: wrong domain / wrong doze state
VC get bogus
expect_has "get: wrong enum domain rejected" '"error":"bad_arg"'
VC doze maybe
expect_has "doze: wrong enum state rejected" '"error":"bad_arg"'

# safe-name: path traversal in a profile name
VC apply-profile "../../etc/passwd"
expect_has "apply-profile traversal name rejected" '"error":"bad_arg"'
VC delete-profile "foo/bar"
expect_has "delete-profile separator name rejected" '"error":"bad_arg"'
VC save-profile ".."
expect_has "save-profile '..' rejected" '"error":"bad_arg"'

# pkg-name: metacharacter + not-installed rejected; installed accepted
VC app freeze "com.evil;rm"
expect_has "app: hostile pkg-name rejected" '"error":"bad_arg"'
VC app freeze "com.not.installed"
expect_has "app: non-installed pkg rejected" '"error":"bad_arg"'
VC app freeze "com.example.app"
expect_ok "app: installed pkg accepted"
VC net restrict "not a pkg"
expect_has "net: malformed pkg rejected" '"error":"bad_arg"'

# wxh: bad shape rejected
VC set screen.resolution "1x2"
expect_has "screen.resolution bad wxh rejected" '"error":"bad_arg"'
VC set screen.resolution "10x20x30"
expect_has "screen.resolution triple-wxh rejected" '"error":"bad_arg"'

# =============================================================================
echo "-- 5. write_node deny-by-default allowlist (M5/B2) --"
# =============================================================================
LIB write_node "class/evil/pwn" 1
expect_fail "write_node refuses a non-allowlisted path"
expect_nofile "  no file created for the denied path" "$SYS/class/evil/pwn"
LIB write_node "devices/system/cpu/cpufreq/policy0/scaling_max_freq" "1017600; rm"
expect_fail "write_node refuses a value with a metacharacter"

# =============================================================================
echo "-- 6. profiles: strict parse, re-validate, reject-whole, dual transport --"
# =============================================================================
# valid via stdin
VC_STDIN '{"version":1,"settings":{"cpu.maxfreq":"1804800","cpu.governor":"performance"}}' save-profile viastdin
expect_ok "save-profile via STDIN persists"
expect_file "  viastdin.json persisted" "$DATA/profiles/viastdin.json"

# valid via VC_BODY_JSON
VC_BODY '{"version":1,"settings":{"charge.limit":"80"}}' save-profile viaenv
expect_ok "save-profile via VC_BODY_JSON persists"
expect_file "  viaenv.json persisted" "$DATA/profiles/viaenv.json"

# malformed via VC_BODY_JSON -> parse_error + ZERO persisted
VC_BODY '{"version":1,"settings":{' save-profile brokenenv
expect_has "malformed body (env) -> parse_error" '"error":"parse_error"'
expect_nofile "  brokenenv.json NOT persisted" "$DATA/profiles/brokenenv.json"

# malformed via stdin -> parse_error + ZERO persisted
VC_STDIN '{"version":1,"settings":{"cpu.maxfreq":}}' save-profile brokenstdin
expect_has "malformed body (stdin) -> parse_error" '"error":"parse_error"'
expect_nofile "  brokenstdin.json NOT persisted" "$DATA/profiles/brokenstdin.json"

# a profile with a hostile/unknown key is rejected WHOLE, zero persisted
VC_BODY '{"version":1,"settings":{"cpu.maxfreq":"1804800","evil.key":"1"}}' save-profile hostilekey
expect_has "profile with unknown key rejected whole" '"error":"bad_arg"'
expect_nofile "  hostilekey.json NOT persisted" "$DATA/profiles/hostilekey.json"

# a profile with a hostile VALUE is rejected whole
VC_BODY '{"version":1,"settings":{"cpu.maxfreq":"1804800; reboot"}}' save-profile hostileval
expect_has "profile with hostile value rejected whole" '"error":"bad_arg"'
expect_nofile "  hostileval.json NOT persisted" "$DATA/profiles/hostileval.json"

# list-profiles reflects only the valid saves
VC list-profiles
expect_ok "list-profiles ok"
expect_has "  lists viaenv" 'viaenv'
expect_has "  lists viastdin" 'viastdin'
expect_no  "  does NOT list broken/hostile profiles" 'broken'

# apply + active pointer + get profile
VC apply-profile viastdin
expect_ok "apply-profile viastdin ok"
VC get profile
expect_has "get profile shows active=viastdin" '"active":"viastdin"'

# =============================================================================
echo "-- 7. apply-boot fail-safe + guarded-key strip (M13/§6) --"
# =============================================================================
VC_BODY '{"version":1,"settings":{"cpu.governor":"performance","charge.bypass":"1","thermal.profile":"performance"}}' save-profile guarded
expect_ok "save guarded profile"
mkdir -p "$DATA/state" "$DATA/profiles"
# activate it WITHOUT an interactive apply so we test apply-boot in isolation
printf 'guarded\n' > "$DATA/state/active-profile"
printf '0\n' > "$SYS/class/power_supply/battery/input_suspend"
printf 'enabled\n' > "$SYS/class/thermal/thermal_zone0/mode"
VC apply-boot
expect_ok "apply-boot runs"
expect_has "  charge.bypass + thermal.profile guarded (2)" '"guarded":2'
if [ "$(nodeval class/power_supply/battery/input_suspend)" = "0" ]; then ok "  charge.bypass NOT auto-applied at boot"; else bad "boot-bypass" "input_suspend=$(nodeval class/power_supply/battery/input_suspend)"; fi
if [ "$(nodeval class/thermal/thermal_zone0/mode)" = "enabled" ]; then ok "  thermal-relax NOT auto-applied at boot"; else bad "boot-thermal" "zone0=$(nodeval class/thermal/thermal_zone0/mode)"; fi

# crash sentinel: a leftover applying flag -> skip apply, restore stock, count up
mkdir -p "$DATA/state"; : > "$DATA/state/applying"
VC apply-boot
expect_has "crash-sentinel -> skipped (fail-safe)" '"reason":"crash-sentinel"'
expect_nofile "  applying sentinel cleared after fail-safe" "$DATA/state/applying"

# corrupt active profile -> stock no-op, never abort
printf 'corrupt\n' > "$DATA/state/active-profile"
printf '{"version":1,"settings":{' > "$DATA/profiles/corrupt.json"
VC apply-boot
expect_has "corrupt active profile -> stock no-op" '"applyBoot":"noop"'

# =============================================================================
echo "-- 8. read paths are side-effect-free (S3) --"
# =============================================================================
# `vc caps` is a PROBE/BUILD command (CONTRACTS §caps.sh: it re-builds the map),
# so warm the cache ONCE before fingerprinting — thereafter the read paths below
# must be side-effect-free. The pure-read caps accessor is `vc get caps`.
VC caps
json_ok_shape "caps emits well-formed JSON (probe/build)"
# fresh isolated tree for a clean fingerprint (cache now warm)
FP1=$(fingerprint "$SYS")
DATA_FILES1=$(find "$DATA" -type f 2>/dev/null | LC_ALL=C sort)
VC telemetry
expect_ok "telemetry ok"
json_ok_shape "telemetry emits well-formed JSON"
expect_has "  telemetry has battery block" '"battery"'
VC get caps
json_ok_shape "get caps emits well-formed JSON (cached read)"
VC drain
expect_ok "drain ok (read-only)"
VC get all
json_ok_shape "get all emits well-formed JSON"
FP2=$(fingerprint "$SYS")
DATA_FILES2=$(find "$DATA" -type f 2>/dev/null | LC_ALL=C sort)
if [ "$FP1" = "$FP2" ]; then ok "read paths wrote NOTHING to sysfs"; else bad "read-sideeffect" "sysfs changed after reads"; fi
if [ "$DATA_FILES1" = "$DATA_FILES2" ]; then ok "read paths created no new data files"; else bad "read-datadir" "datadir file set changed after reads"; fi

# =============================================================================
echo "-- 9. panic-reset restores captured stock defaults (M14) --"
# =============================================================================
mkdir -p "$DATA/state"
printf '%s' '{"version":1,"captured_at":1,"nodes":[{"id":"devices/system/cpu/cpufreq/policy0/scaling_max_freq","value":"1804800","domain":"cpu","kind":"sysfs"},{"id":"class/power_supply/battery/charge_control_limit","value":"100","domain":"charge","kind":"sysfs"}]}' > "$DATA/state/stock-defaults.json"
printf '1017600\n' > "$SYS/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
printf '55\n' > "$SYS/class/power_supply/battery/charge_control_limit"
VC panic-reset
expect_ok "panic-reset ok"
expect_has "  reports restored nodes" '"restored":2'
if [ "$(nodeval devices/system/cpu/cpufreq/policy0/scaling_max_freq)" = "1804800" ]; then ok "  cpu maxfreq restored to stock"; else bad "restore-cpu" "$(nodeval devices/system/cpu/cpufreq/policy0/scaling_max_freq)"; fi
if [ "$(nodeval class/power_supply/battery/charge_control_limit)" = "100" ]; then ok "  charge limit restored to stock"; else bad "restore-chg" "$(nodeval class/power_supply/battery/charge_control_limit)"; fi
expect_nofile "  auto-apply disabled (active pointer cleared)" "$DATA/state/active-profile"

# =============================================================================
echo "-- 9b. device adaptation: SD 8 Gen 3 / HyperOS (POCO F7 Pro) layout --"
# Regression for the real-device gap: this SoC exposes the GPU devfreq node as
# class/devfreq/<addr>.qcom,kgsl-3d0 (NOT *.gpu / kgsl-3d0/devfreq) and OMITS
# scaling_available_frequencies (only stats/time_in_state + cpuinfo bounds).
# The idealized fake-sysfs fixture has neither quirk, so these cases build a
# dedicated tree and drive the REAL vc against it.
# =============================================================================
F7SYS="$WORK/f7-sys"; F7DATA="$WORK/f7-data"
mkdir -p "$F7SYS" "$F7DATA"

# CPU: GKI policies WITHOUT scaling_available_frequencies; time_in_state present.
for _p in 0 4 7; do
	_d="$F7SYS/devices/system/cpu/cpufreq/policy$_p"
	mkdir -p "$_d/stats"
	printf '300000\n'  > "$_d/scaling_min_freq"
	printf '3300000\n' > "$_d/scaling_max_freq"
	printf '300000\n'  > "$_d/cpuinfo_min_freq"
	printf '3300000\n' > "$_d/cpuinfo_max_freq"
	printf '1804800\n' > "$_d/scaling_cur_freq"
	printf 'walt\n'    > "$_d/scaling_governor"
	printf 'walt performance powersave\n' > "$_d/scaling_available_governors"
	printf '300000 21\n1017600 12\n1804800 9\n2803200 4\n3300000 2\n' > "$_d/stats/time_in_state"
	# deliberately NO scaling_available_frequencies
done
for _c in 0 1 2 3 4 5 6 7; do
	mkdir -p "$F7SYS/devices/system/cpu/cpu$_c"
	[ "$_c" = 0 ] || printf '1\n' > "$F7SYS/devices/system/cpu/cpu$_c/online"
done
# GPU: Qualcomm/Adreno devfreq dir name with the ".qcom,kgsl-3d0" suffix.
_g="$F7SYS/class/devfreq/3d6a000.qcom,kgsl-3d0"
mkdir -p "$_g"
printf '719000000\n' > "$_g/max_freq"
printf '220000000\n' > "$_g/min_freq"
printf 'msm-adreno-tz\n' > "$_g/governor"
printf '719000000 610000000 443000000 220000000\n' > "$_g/available_frequencies"
printf 'msm-adreno-tz performance powersave\n'      > "$_g/available_governors"
printf '443000000\n' > "$_g/cur_freq"
# Battery + a charge limit node so those domains stay green too.
mkdir -p "$F7SYS/class/power_supply/battery"
printf '84\n' > "$F7SYS/class/power_supply/battery/capacity"
printf '100\n' > "$F7SYS/class/power_supply/battery/charge_control_limit"

F7() { OUT=$(VC_SYSFS_ROOT="$F7SYS" VC_DATADIR="$F7DATA" sh "$VC" "$@" 2>&1); RC=$?; }

F7 caps
expect_ok "F7Pro: caps ok"
json_ok_shape "F7Pro: caps well-formed"
expect_has "F7Pro: GPU detected via *.qcom,kgsl-3d0" '"gpu":{"supported":true'
expect_has "F7Pro: CPU detected" '"cpu":{"supported":true'
# CPU freq bins derived from time_in_state (no scaling_available_frequencies).
expect_has "F7Pro: CPU freq bins derived from time_in_state" '"frequencies":[300000'

F7 get cpu
expect_ok "F7Pro: get cpu ok"
expect_has "F7Pro: get cpu exposes derived availFreqs" '"availFreqs":[300000'

F7 get gpu
expect_ok "F7Pro: get gpu ok"
expect_has "F7Pro: get gpu reports supported" '"supported":true'

# A max-freq SET must snap into the derived set and actually write (GKI policy).
F7 set cpu.maxfreq 1900000
expect_ok "F7Pro: cpu.maxfreq snaps to a derived OPP and writes"
if [ "$(cat "$F7SYS/devices/system/cpu/cpufreq/policy0/scaling_max_freq" | tr -d '\n')" = "1804800" ]; then
	ok "F7Pro: cpu.maxfreq snapped to nearest OPP (1804800)"
else
	bad "F7Pro-cpu-snap" "policy0 max = $(cat "$F7SYS/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
fi

# A GPU max-freq SET must resolve the qcom devfreq path and write.
F7 set gpu.maxfreq 600000000
expect_ok "F7Pro: gpu.maxfreq resolves qcom devfreq path and writes"
if [ "$(cat "$_g/max_freq" | tr -d '\n')" = "610000000" ]; then
	ok "F7Pro: gpu.maxfreq snapped to nearest OPP (610000000)"
else
	bad "F7Pro-gpu-snap" "gpu max = $(cat "$_g/max_freq")"
fi

# =============================================================================
echo "-- 10. delegated suites (BE_2 safety, BE_3 soft) --"
# =============================================================================
run_suite() {
	_name=$1; _path=$2
	if [ -f "$_path" ]; then
		printf '  ....  running %s\n' "$_name"
		if sh "$_path" > "$WORK/$_name.log" 2>&1; then
			ok "$_name suite green"
		else
			bad "$_name suite" "see output below"
			sed 's/^/        /' "$WORK/$_name.log" | tail -n 40
		fi
	else
		printf '  SKIP  %s not present (%s)\n' "$_name" "$_path"
	fi
}
run_suite safety "$ROOT/tests/safety/test_safety.sh"
run_suite soft   "$ROOT/tests/soft/test_soft.sh"

echo "=========================================================="
echo " RESULT: $PASS passed, $FAIL failed"
echo "=========================================================="
[ "$FAIL" -eq 0 ]
