#!/system/bin/sh
# voltclamp — service.sh (WS5)
# LATE boot stage (late_start / post-boot). Orchestrates the safe re-application of the
# user's active profile and, when enabled, starts the scheduler daemon.
#
# Ordering & safety (CONTRACT §8, CSO C2/C3):
#   1. Resolve MODDIR, wait for sys.boot_completed — risky writes happen ONLY after the
#      framework is up (applying cpufreq/devfreq/framework tweaks early races drivers).
#   2. Honor the escape file / module-disable (safe mode) — neuter ALL writes if present.
#   3. Validate settings.json (WS1 validate_settings_file) before trusting any persisted value.
#   4. Clean-boot handshake: a setting is "confirmed" only after ONE clean boot. Before an
#      EXTREME profile is auto-applied we ARM overrides.pendingCommit; we CLEAR it only after
#      a successful apply + settle. If a pendingCommit is still present at the START of this
#      boot, the previous boot never committed (suspected instability) → DISARM extreme and
#      apply safe writes only. This is the self-triggering-bootloop guard.
#   5. Apply the active profile through engine/apply.sh (which re-validates every value via
#      dispatch — the keystone control).
#   6. Start the scheduler ONLY if schedule.enabled (the designated cut feature; off by
#      default ships a clean, dead-code-free path).
set -u

# --- resolve MODDIR (Magisk usually exports it; fall back to our own path) -------------
if [ -z "${MODDIR:-}" ]; then
  case "$0" in
    */*) MODDIR=$(cd "${0%/*}" && pwd) ;;
    *)   MODDIR=$(cd "$(dirname "$0")" && pwd) ;;
  esac
fi
export MODDIR

# TEST_MODE (WS6 harness): run the handshake/apply logic once, device-free, and NEVER
# background the scheduler. Also short-circuits the real boot-signal wait.
TEST_MODE=${VOLTCLAMP_TEST:-0}
[ "$TEST_MODE" = "1" ] && VOLTCLAMP_SKIP_BOOTWAIT=1

SETTINGS="$MODDIR/config/settings.json"
PROFILE_DIR="$MODDIR/config/profiles"
APPLY="$MODDIR/engine/apply.sh"
DAEMON="$MODDIR/bin/battery_daemon"
LOG_DIR="$MODDIR/log"
mkdir -p "$LOG_DIR" 2>/dev/null || true
LOG="$LOG_DIR/boot.log"
blog() { printf '%s [%s] service: %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '?')" "$1" "$2" >>"$LOG" 2>/dev/null; }

blog INFO "service (late_start) stage start"

# --- atomic settings patch (I own settings.json; same tmp+mv 0600 pattern as WS1) ------
settings_patch() {
  # all args are passed to jq; the settings file is appended automatically.
  _tmp="$SETTINGS.tmp.$$"
  if jq "$@" "$SETTINGS" >"$_tmp" 2>/dev/null; then
    chmod 0600 "$_tmp" 2>/dev/null || true
    if mv -f "$_tmp" "$SETTINGS" 2>/dev/null; then
      return 0
    fi
    # mv across mount fallback: truncate-in-place preserves inode/perms
    if cat "$_tmp" >"$SETTINGS" 2>/dev/null; then rm -f "$_tmp"; return 0; fi
  fi
  rm -f "$_tmp" 2>/dev/null || true
  return 1
}

# --- 1. wait for sys.boot_completed ---------------------------------------------------
BOOT_OK=0
if [ "${VOLTCLAMP_SKIP_BOOTWAIT:-0}" = "1" ]; then
  BOOT_OK=1
  blog WARN "VOLTCLAMP_SKIP_BOOTWAIT set — treating system as booted (test path)"
else
  i=0
  while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
    i=$((i + 1))
    if [ "$i" -ge 150 ]; then break; fi   # ~150 * 2s = 5 min cap
    sleep 2
  done
  [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && BOOT_OK=1
fi
if [ "$BOOT_OK" = "1" ]; then blog INFO "sys.boot_completed observed"; else blog WARN "boot_completed NOT observed within cap"; fi

# --- 2. safe-mode escape hatch --------------------------------------------------------
SAFEMODE_LIB="$MODDIR/engine/lib/safemode.sh"
if [ -f "$SAFEMODE_LIB" ]; then
  # shellcheck source=/dev/null
  . "$SAFEMODE_LIB"
  if command -v safe_mode_active >/dev/null 2>&1 && safe_mode_active; then
    _why=safe-mode
    command -v safe_mode_reason >/dev/null 2>&1 && _why=$(safe_mode_reason 2>/dev/null || echo safe-mode)
    blog WARN "SAFE MODE ($_why) — skipping all profile writes and scheduler this boot"
    exit 0
  fi
fi

# --- 3. validate settings.json before trusting it (WS1) -------------------------------
VALIDATE_LIB="$MODDIR/engine/validate.sh"
if [ -f "$VALIDATE_LIB" ]; then
  # shellcheck source=/dev/null
  . "$VALIDATE_LIB"
  if command -v validate_settings_file >/dev/null 2>&1; then
    if ! validate_settings_file "$SETTINGS" 2>>"$LOG"; then
      blog CRIT "settings.json failed validation — NOT applying any persisted profile this boot"
      exit 0
    fi
  fi
fi
if [ ! -f "$SETTINGS" ]; then
  blog WARN "settings.json missing — nothing to apply"
  exit 0
fi

# --- 4. clean-boot handshake ----------------------------------------------------------
DISARMED=0
PENDING=$(jq -r '.overrides.pendingCommit // empty' "$SETTINGS" 2>/dev/null)
if [ -n "$PENDING" ]; then
  blog WARN "stale overrides.pendingCommit found — previous boot never committed; DISARMING extreme and applying safe writes only"
  settings_patch 'del(.overrides.pendingCommit) | .extremeConfirmed = false' || blog WARN "could not clear pendingCommit"
  DISARMED=1
fi

ACTIVE=$(jq -r '.activeProfile // "balanced"' "$SETTINGS" 2>/dev/null)
[ -n "$ACTIVE" ] && [ "$ACTIVE" != "null" ] || ACTIVE="balanced"
case "$ACTIVE" in *[!a-zA-Z0-9_]*|'') blog WARN "invalid activeProfile; falling back to balanced"; ACTIVE="balanced" ;; esac

PROFILE_FILE="$PROFILE_DIR/$ACTIVE.json"
if [ ! -f "$PROFILE_FILE" ]; then
  blog WARN "active profile '$ACTIVE' not found — falling back to balanced"
  ACTIVE="balanced"; PROFILE_FILE="$PROFILE_DIR/balanced.json"
fi

EXTREME_CONFIRMED=$(jq -r '.extremeConfirmed // false' "$SETTINGS" 2>/dev/null)
PROFILE_EXTREME=false
[ -f "$PROFILE_FILE" ] && PROFILE_EXTREME=$(jq -r '.extreme // false' "$PROFILE_FILE" 2>/dev/null)

# --- 5. apply -------------------------------------------------------------------------
if [ "$BOOT_OK" != "1" ]; then
  blog WARN "boot_completed unconfirmed — skipping late full apply (post-fs-data already set the early-safe subset)"
elif [ ! -f "$APPLY" ]; then
  blog ERROR "engine/apply.sh missing — cannot apply active profile"
else
  if [ "$PROFILE_EXTREME" = "true" ] && [ "$EXTREME_CONFIRMED" = "true" ] && [ "$DISARMED" != "1" ]; then
    # ARM before the risky apply; CLEAR only after success + settle = one clean boot committed.
    TS=$(date +%s 2>/dev/null || echo 0)
    case "$TS" in ''|*[!0-9]*) TS=0 ;; esac
    # shellcheck disable=SC2016  # $p/$t are jq variables bound by --arg/--argjson, not shell
    if settings_patch --arg p "$ACTIVE" --argjson t "$TS" '.overrides.pendingCommit = {profile:$p, ts:$t}'; then
      blog INFO "armed pendingCommit for extreme profile '$ACTIVE'"
    else
      blog WARN "could not arm pendingCommit; proceeding cautiously"
    fi
    if sh "$APPLY" --profile "$ACTIVE" >/dev/null 2>>"$LOG"; then
      sleep "${VOLTCLAMP_COMMIT_DELAY:-8}"
      if settings_patch 'del(.overrides.pendingCommit)'; then
        blog INFO "clean boot committed for extreme profile '$ACTIVE'"
      else
        blog WARN "could not clear pendingCommit after commit"
      fi
    else
      blog WARN "apply of extreme profile '$ACTIVE' reported failures — leaving pendingCommit armed so next boot disarms"
    fi
  else
    if [ "$PROFILE_EXTREME" = "true" ] && [ "$EXTREME_CONFIRMED" != "true" ]; then
      blog INFO "active profile '$ACTIVE' is extreme but not yet confirmed — extreme actions will self-skip (code 60); applying safe subset"
    fi
    if sh "$APPLY" --profile "$ACTIVE" >/dev/null 2>>"$LOG"; then
      blog INFO "applied active profile '$ACTIVE'"
    else
      blog WARN "apply of '$ACTIVE' reported failures (see engine.log)"
    fi
  fi
fi

# --- 6. scheduler (cut feature — only when explicitly enabled) ------------------------
start_scheduler() {
  PIDFILE="$LOG_DIR/scheduler.pid"
  if [ -f "$PIDFILE" ]; then
    _old=$(cat "$PIDFILE" 2>/dev/null)
    if [ -n "$_old" ] && kill -0 "$_old" 2>/dev/null; then
      blog INFO "scheduler already running (pid $_old)"; return 0
    fi
  fi
  if [ ! -f "$DAEMON" ]; then
    blog WARN "bin/battery_daemon missing — scheduler not started"; return 0
  fi
  # Heartbeat supervisor: if MIUI/HyperOS PowerKeeper kills the daemon, restart it.
  (
    while true; do
      sh "$DAEMON" >/dev/null 2>>"$LOG_DIR/scheduler.log"
      sleep 5
    done
  ) &
  echo $! >"$PIDFILE" 2>/dev/null || true
  blog INFO "scheduler supervisor started"
}

if [ "$BOOT_OK" = "1" ]; then
  SCHED_ENABLED=$(jq -r '.schedule.enabled // false' "$SETTINGS" 2>/dev/null)
  if [ "$TEST_MODE" = "1" ]; then
    blog INFO "TEST_MODE — scheduler not started (harness run)"
  elif [ "$SCHED_ENABLED" = "true" ]; then
    blog INFO "schedule.enabled — starting scheduler"
    start_scheduler
  else
    blog INFO "schedule disabled — scheduler not started"
  fi
fi

blog INFO "service stage complete"
exit 0
