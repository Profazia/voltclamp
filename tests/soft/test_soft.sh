#!/bin/sh
# VoltClamp — SOFT-domain tests (BE_3): screen / net+doze / app / wakelock / miui /
# drain / automation, plus the vc-autod disable-flag behaviour.
#
# Runs each case as a fresh `set -euf` process through tests/soft/run-soft.sh
# (the dispatch stand-in) against a fake-sysfs tree + stubbed android tools on
# per-test env overrides. Proves the acceptance criteria:
#   - pkg validation rejects non-installed packages
#   - brightness/refresh/resolution clamp/validate correctly
#   - MIUI thermal_profile bounded to 0..3 (rejects out-of-range, no write)
#   - drain parser handles a sample batterystats fixture
#   - vc-autod respects the disable flag (exits, reaps pidfile)
#
# Run:  sh tests/soft/test_soft.sh    Exit: 0 all green, 1 on any failure.

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
RUNNER="$ROOT/tests/soft/run-soft.sh"
AUTOD="$ROOT/module/bin/vc-autod"

FAKE=$(mktemp -d 2>/dev/null || echo "/tmp/vc-fake.$$")
DATA=$(mktemp -d 2>/dev/null || echo "/tmp/vc-data.$$")
BIN="$DATA/fakebin"
mkdir -p "$BIN"

VC_LIBDIR="$ROOT/module/bin/lib"
VC_DOMAINDIR="$ROOT/module/bin/domains"
VC_SYSFS_ROOT="$FAKE"
VC_DATADIR="$DATA"
VC_MODDIR="$ROOT/module"
export VC_LIBDIR VC_DOMAINDIR VC_SYSFS_ROOT VC_DATADIR VC_MODDIR

VC_PM_BIN="$BIN/pm"
VC_AM_BIN="$BIN/am"
VC_SETTINGS_BIN="$BIN/settings"
VC_DUMPSYS_BIN="$BIN/dumpsys"
VC_CMD_BIN="$BIN/cmd"
VC_WM_BIN="$BIN/wm"
VC_GETPROP_BIN="$BIN/getprop"
VC_IPTABLES_BIN="$BIN/iptables"
VC_IP6TABLES_BIN="$BIN/ip6tables"
export VC_PM_BIN VC_AM_BIN VC_SETTINGS_BIN VC_DUMPSYS_BIN VC_CMD_BIN VC_WM_BIN VC_GETPROP_BIN VC_IPTABLES_BIN VC_IP6TABLES_BIN

PASS=0
FAIL=0
DPID=""

cleanup() {
  [ -n "$DPID" ] && kill "$DPID" 2>/dev/null
  rm -rf "$FAKE" "$DATA" 2>/dev/null
  return 0
}
trap cleanup EXIT

mkfake() { cat > "$BIN/$1"; chmod +x "$BIN/$1"; }
mkf() { _p="$FAKE/$1"; mkdir -p "$(dirname "$_p")"; printf '%s' "$2" > "$_p"; }
nodeval() { cat "$FAKE/$1" 2>/dev/null | tr -d '\n'; }

RUN() { OUT=$(sh "$RUNNER" "$@" 2>&1); RC=$?; }
RUN_IN() { _in=$1; shift; OUT=$(printf '%s' "$_in" | sh "$RUNNER" "$@" 2>&1); RC=$?; }

ok()     { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()    { FAIL=$((FAIL+1)); printf '  FAIL  %s\n     -> %s\n' "$1" "$2"; }
e_ok()   { if [ "$RC" -eq 0 ]; then ok "$1"; else bad "$1" "rc=$RC out=$OUT"; fi; }
e_fail() { if [ "$RC" -ne 0 ]; then ok "$1"; else bad "$1" "expected failure, rc=0 out=$OUT"; fi; }
e_out()  { case "$OUT" in *"$2"*) ok "$1" ;; *) bad "$1" "want '$2' in: $OUT" ;; esac; }
e_node() { _v=$(nodeval "$2"); if [ "$_v" = "$3" ]; then ok "$1"; else bad "$1" "node $2='$_v' want '$3'"; fi; }
e_file() { if [ -e "$2" ]; then ok "$1"; else bad "$1" "missing $2"; fi; }
e_nofile(){ if [ ! -e "$2" ]; then ok "$1"; else bad "$1" "unexpected $2"; fi; }
e_gone() { if kill -0 "$2" 2>/dev/null; then bad "$1" "process $2 still alive"; else ok "$1"; fi; }

# --- stubs ------------------------------------------------------------------
mkfake pm <<'EOF'
#!/bin/sh
if [ "$1" = list ] && [ "$2" = packages ]; then
  if [ "$3" = -U ]; then
    printf 'package:com.example.app uid:10123\n'
    printf 'package:com.android.systemui uid:10045\n'
  else
    printf 'package:com.example.app\n'
    printf 'package:com.android.systemui\n'
  fi
fi
exit 0
EOF

mkfake am <<'EOF'
#!/bin/sh
exit 0
EOF

mkfake settings <<'EOF'
#!/bin/sh
if [ "$1" = get ]; then
  case "$3" in
    peak_refresh_rate|min_refresh_rate) printf '120\n' ;;
    thermal_profile|speed_mode|power_center_5g_save_mode) printf '0\n' ;;
    *) printf 'null\n' ;;
  esac
fi
exit 0
EOF

mkfake dumpsys <<'EOF'
#!/bin/sh
case "$1" in
  display)
    cat <<'D'
Display Devices: size=1
  supportedModes [
    {id=1, width=1080, height=2400, fps=120.000}
    {id=2, width=1080, height=2400, fps=60.000}
    {id=3, width=720, height=1600, fps=60.000}]
D
    ;;
  deviceidle)
    if [ "$2" = get ]; then printf 'ACTIVE\n'; fi
    ;;
  battery)
    cat <<'B'
Current Battery Service state:
  AC powered: false
  USB powered: false
  Wireless powered: false
B
    ;;
  batterystats)
    cat <<'BS'
Statistics since last charge:
  Estimated power use (mAh):
    Capacity: 4000, Computed drain: 100, actual drain: 90-110
    Uid u0a123: 45.0 ( cpu=30.0 wifi=15.0 )
    Uid u0a55: 30.0 ( cpu=30.0 )
    Uid 1000: 25.0 ( cpu=25.0 )
    Idle: 5.0

  Screen: 12.0
BS
    ;;
  power)
    cat <<'P'
POWER MANAGER (dumpsys power)
  mWakefulness=Awake
  Display Power: state=ON
P
    ;;
esac
exit 0
EOF

mkfake cmd <<'EOF'
#!/bin/sh
if [ "$1" = package ] && [ "$2" = list ] && [ "$3" = packages ]; then
  printf 'package:com.example.app uid:10123\n'
  printf 'package:com.android.systemui uid:10045\n'
  exit 0
fi
if [ "$1" = netpolicy ]; then
  case "$2" in
    list) printf '10123\n' ;;
  esac
  exit 0
fi
exit 0
EOF

mkfake wm <<'EOF'
#!/bin/sh
if [ "$1" = size ]; then printf 'Physical size: 1080x2400\n'; fi
exit 0
EOF

mkfake getprop <<'EOF'
#!/bin/sh
case "$1" in
  ro.miui.ui.version.name) printf 'V816\n' ;;
  *) printf '\n' ;;
esac
exit 0
EOF

mkfake iptables <<'EOF'
#!/bin/sh
exit 0
EOF
cp "$BIN/iptables" "$BIN/ip6tables"

mkfake vc <<'EOF'
#!/bin/sh
exit 0
EOF

# --- fake sysfs + profiles --------------------------------------------------
mkf class/backlight/panel0/brightness 100
mkf class/backlight/panel0/max_brightness 255
mkf power/wake_lock "PowerManagerService.Display wlan_rx"
mkf power/wake_unlock ""
mkdir -p "$DATA/profiles"
printf '%s' '{"version":1,"name":"night","settings":{"screen.brightness":"40"}}' > "$DATA/profiles/night.json"

# Build the caps cache once (mirrors install-time probe).
RUN caps
e_ok  "caps probe succeeds" 
e_out "caps reports screen brightness supported" '"brightness":{"supported":true'

echo "== screen =="
RUN set screen.brightness 120
e_ok   "brightness 120 accepted"
e_node "brightness node written 120" class/backlight/panel0/brightness 120

RUN set screen.brightness abc
e_fail "brightness abc rejected"
e_out  "brightness abc -> bad_arg" '"error":"bad_arg"'

RUN set screen.brightness 999999
e_ok   "brightness 999999 clamps"
e_node "brightness clamped to max 255" class/backlight/panel0/brightness 255

RUN set screen.brightness 0
e_ok   "brightness 0 clamps"
e_node "brightness clamped up to min 1" class/backlight/panel0/brightness 1

RUN set screen.brightness "; rm -rf /"
e_fail "brightness injection rejected"
e_node "injection left node unchanged" class/backlight/panel0/brightness 1

RUN set screen.refresh 120
e_ok   "refresh 120 accepted (supported)"
RUN set screen.refresh 75
e_fail "refresh 75 rejected (unsupported mode)"
e_out  "refresh 75 -> out_of_range" '"error":"out_of_range"'
RUN set screen.refresh abc
e_fail "refresh abc rejected"

RUN set screen.resolution 1080x2400
e_ok   "resolution 1080x2400 accepted"
RUN set screen.resolution 9999x9999
e_fail "resolution 9999x9999 rejected (not a panel mode)"
e_out  "resolution 9999x9999 -> out_of_range" '"error":"out_of_range"'
RUN set screen.resolution 1080
e_fail "resolution 1080 rejected (bad shape)"

RUN get screen
e_ok  "get screen ok"
e_out "get screen has brightness value" '"brightness":{"available":true,"value":1'

echo "== net + doze =="
RUN net restrict com.example.app
e_ok   "net restrict installed pkg"
RUN net restrict com.not.installed
e_fail "net restrict rejects non-installed pkg"
e_out  "non-installed -> bad_arg" '"error":"bad_arg"'
RUN net allow com.example.app
e_ok   "net allow installed pkg"
RUN doze on
e_ok   "doze on"
RUN doze off
e_ok   "doze off"
RUN doze sideways
e_fail "doze bad state rejected"
RUN get net
e_out "get net reports mechanism" '"mechanism":"netpolicy"'

echo "== app =="
RUN app freeze com.example.app
e_ok   "app freeze installed pkg"
RUN app freeze com.android.systemui
e_fail "app freeze protected pkg refused"
e_out  "protected -> bad_arg" '"error":"bad_arg"'
RUN app freeze com.not.installed
e_fail "app freeze non-installed pkg refused"
RUN app unfreeze com.example.app
e_ok   "app unfreeze installed pkg"

echo "== wakelock =="
RUN get wakelock
e_ok   "get wakelock ok"
e_out  "wakelock list has detected name" '"name":"PowerManagerService.Display"'
e_out  "detected wakelock active" '"active":true'
RUN wakelock block PowerManagerService.Display
e_ok   "wakelock block known name"
e_node "block wrote name to wake_unlock" power/wake_unlock PowerManagerService.Display
RUN get wakelock
e_out  "blocked marker reflected" '"blocked":true'
RUN wakelock block nonexistent_lock
e_fail "wakelock block unknown name refused"
e_out  "unknown wakelock -> unsupported" '"error":"unsupported"'
RUN wakelock block "bad;name"
e_fail "wakelock name with metachar refused"

echo "== miui =="
RUN set miui.thermal_profile 2
e_ok   "miui thermal_profile 2 accepted"
RUN set miui.thermal_profile 4
e_fail "miui thermal_profile 4 rejected (>3)"
e_out  "thermal_profile 4 -> out_of_range" '"error":"out_of_range"'
RUN set miui.thermal_profile abc
e_fail "miui thermal_profile abc rejected"
RUN set miui.thermal_profile "0; rm"
e_fail "miui thermal_profile injection rejected"
RUN set miui.bogus 1
e_fail "miui unknown subkey rejected"
e_out  "unknown miui key -> bad_arg" '"error":"bad_arg"'
RUN get miui
e_ok   "get miui ok"
e_out  "get miui detected" '"thermal_profile":{"available":true'

echo "== drain =="
RUN drain
e_ok   "drain ok"
e_out  "drain top entry is highest mah pkg" '{"pkg":"com.example.app","uid":10123,"drainPct":45.0,"mahEstimate":45.0}'
e_out  "drain maps unknown uid to synthetic label" '"pkg":"uid:1000"'
OUT=$(VC_DUMPSYS_BIN="$BIN/nope" sh "$RUNNER" drain 2>&1); RC=$?
e_ok   "drain degrades when dumpsys missing"
e_out  "drain empty array when unavailable" '"data":[]'

echo "== automation =="
RUN_IN '{"enabled":true,"schedules":[{"id":"s1","profile":"night","time":"23:00","days":["mon","tue"]}],"triggers":[{"id":"t1","event":"screen-off","delaySec":30,"profile":"night"}]}' automation-set
e_ok   "automation-set valid config"
e_file "automation.json written" "$DATA/automation.json"
RUN automation-get
e_out  "automation-get returns saved config" '"night"'
RUN_IN '{"schedules":[{"id":"s2","profile":"missing","time":"08:00"}]}' automation-set
e_fail "automation-set rejects unknown profile"
e_out  "unknown profile -> bad_arg" '"error":"bad_arg"'
RUN_IN '{"schedules":[{"id":"s3","profile":"night","time":"25:99"}]}' automation-set
e_fail "automation-set rejects bad time"
e_out  "bad time -> parse_error" '"error":"parse_error"'
RUN_IN '{"triggers":[{"id":"t9","event":"boom","delaySec":1,"profile":"night"}]}' automation-set
e_fail "automation-set rejects bad event"

echo "== vc-autod disable flag =="
# A) disable flag present at start -> immediate no-op exit, no pidfile.
: > "$DATA/DISABLE"
OUT=$(VC_BIN="$BIN/vc" VC_AUTOD_INTERVAL=2 timeout 6 sh "$AUTOD" 2>&1); RC=$?
e_ok    "autod exits 0 when disabled at start"
e_nofile "autod wrote no pidfile when disabled" "$DATA/state/autod.pid"
rm -f "$DATA/DISABLE"

# B) disable flag appears mid-loop -> daemon exits and reaps its pidfile.
VC_BIN="$BIN/vc" VC_AUTOD_INTERVAL=2 sh "$AUTOD" &
DPID=$!
sleep 3
e_file  "autod wrote pidfile while running" "$DATA/state/autod.pid"
: > "$DATA/DISABLE"
sleep 4
e_gone  "autod exited after disable flag set" "$DPID"
e_nofile "autod removed its pidfile on exit" "$DATA/state/autod.pid"
DPID=""
rm -f "$DATA/DISABLE"

printf '\n  %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
