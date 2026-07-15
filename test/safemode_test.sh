#!/system/bin/sh
# shellcheck shell=sh
#
# safemode_test.sh — bootloop-escape gate (CSO control C3).
#
# Proves the escape mechanism WS6 owns and WS5's boot scripts honor:
#   * an escape file /sdcard/.<modid>_safe (and its fallback) activates safe
#     mode with reason "escape-file";
#   * a Magisk disable/remove flag activates safe mode;
#   * arm/disarm are idempotent;
#   * MODID resolves from module.prop (never hardcoded);
#   * the C3 scenario: a persisted bad EXTREME value + a boot pass DISARMS it
#     (via WS5 service.sh) — proven when service.sh is present, skipped cleanly
#     otherwise.
#
# Fully device-free: escape-file base dirs are redirected to a temp dir via
# $SAFEMODE_SDCARD / $SAFEMODE_STORAGE. Pure POSIX sh.

set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=test/lib.sh
. "$SCRIPT_DIR/lib.sh"
REPO=$(lib_repo_root "$SCRIPT_DIR")

SAFE_SH="$REPO/engine/lib/safemode.sh"
if [ ! -f "$SAFE_SH" ]; then
    printf 'SAFEMODE: SKIPPED — engine/lib/safemode.sh not present.\n'
    exit 0
fi

WORK=$(mktemp -d) || { printf 'SAFEMODE: ERROR making workdir\n' >&2; exit 2; }
cleanup() { [ -n "${WORK:-}" ] && rm -rf "$WORK"; }
trap cleanup EXIT INT TERM

printf 'SAFEMODE / bootloop-escape gate (C3)\n\n'

# Build a fake module dir with a module.prop so MODID resolves from disk.
MODDIR="$WORK/module"
mkdir -p "$MODDIR"
printf 'id=voltclamp\nname=VoltClamp\nversion=v1\n' > "$MODDIR/module.prop"

# Redirect the escape-file base dirs into the workdir.
SD="$WORK/sdcard"; STO="$WORK/storage"
mkdir -p "$SD" "$STO"
export MODDIR SAFEMODE_SDCARD="$SD" SAFEMODE_STORAGE="$STO"

# shellcheck source=engine/lib/safemode.sh
. "$SAFE_SH"

# MODID resolves from module.prop.
t_assert_eq voltclamp "$(safemode_modid)" 'MODID resolved from module.prop'
t_assert_eq "$SD/.voltclamp_safe" "$(safemode_escape_file)" 'escape-file path uses resolved modid'

# Clean slate -> inactive.
t_assert_eq none "$(safe_mode_reason)" 'no escape file -> reason none'
if safe_mode_active; then t_fail 'safe_mode_active true with clean slate'; else t_pass 'safe_mode_active false with clean slate'; fi

# Escape file present -> active.
: > "$SD/.voltclamp_safe"
t_assert_eq escape-file "$(safe_mode_reason)" 'escape file present -> reason escape-file'
if safe_mode_active; then t_pass 'safe_mode_active true with escape file'; else t_fail 'safe_mode_active false despite escape file'; fi
rm -f "$SD/.voltclamp_safe"

# Fallback path present -> active.
: > "$STO/.voltclamp_safe"
t_assert_eq escape-file "$(safe_mode_reason)" 'fallback escape file -> reason escape-file'
rm -f "$STO/.voltclamp_safe"

# Magisk disable flag -> active.
: > "$MODDIR/disable"
t_assert_eq module-disabled "$(safe_mode_reason)" 'disable flag -> reason module-disabled'
rm -f "$MODDIR/disable"

# Magisk remove flag -> active.
: > "$MODDIR/remove"
t_assert_eq module-remove "$(safe_mode_reason)" 'remove flag -> reason module-remove'
rm -f "$MODDIR/remove"

# arm / disarm are idempotent.
safemode_arm bootloop-suspected
if safe_mode_active; then t_pass 'safemode_arm activates safe mode'; else t_fail 'safemode_arm did not activate'; fi
safemode_disarm; safemode_disarm
if safe_mode_active; then t_fail 'safemode_disarm left safe mode active'; else t_pass 'safemode_disarm (idempotent) clears safe mode'; fi

# ---- C3 scenario: bad extreme value persisted + boot pass disarms it ----
printf '\n[C3] persist bad extreme value -> boot pass -> risky apply skipped\n'
SERVICE="$REPO/service.sh"
if [ ! -f "$SERVICE" ]; then
    printf '  SKIP  service.sh not present — boot-disarm assertion deferred to CTO gate\n'
    t_summary "SAFEMODE"
    exit $?
fi

# A self-contained module dir with a REAL copy of the engine (not a symlink, so
# WS5's MODDIR self-resolution stays inside our isolated dir).
BOOTMOD=$(make_testmod "$REPO")
# Seed settings with a still-armed pendingCommit (simulates a previous boot that
# applied a risky value but never committed -> suspected bootloop).
cat > "$BOOTMOD/config/settings.json" <<'JSON'
{ "version": 1, "activeProfile": "extreme", "extremeConfirmed": true,
  "schedule": { "enabled": false, "rules": [] },
  "overrides": { "pendingCommit": { "profile": "extreme", "ts": 1 } } }
JSON

VOLTCLAMP_TEST=1 MODDIR="$BOOTMOD" SYSFS_ROOT="$REPO/test/fixtures/sysroot" DRYRUN=1 \
    sh "$SERVICE" >/dev/null 2>&1

if lib_have_jq; then
    PC=$(jq -r '.overrides.pendingCommit // "gone"' "$BOOTMOD/config/settings.json" 2>/dev/null)
    EC=$(jq -r '.extremeConfirmed' "$BOOTMOD/config/settings.json" 2>/dev/null)
    t_assert_eq gone "$PC" 'stale pendingCommit cleared by boot pass'
    t_assert_eq false "$EC" 'extremeConfirmed reset to false by boot pass'
else
    printf '  SKIP  jq unavailable — cannot assert settings.json disarm\n'
fi

rm -rf "$BOOTMOD"
t_summary "SAFEMODE"
