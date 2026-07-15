#!/system/bin/sh
# voltclamp — post-fs-data.sh (WS5)
# EARLY boot stage (before the framework, before sys.boot_completed).
#
# Applies ONLY the early/safe subset of the active profile (persistent driver nodes that
# must be set before userspace comes up — charge limit, non-extreme thermal profile). It
# delegates to engine/apply.sh --boot, which enforces the early-safe whitelist and skips
# everything else. Extreme / framework-dependent writes are NEVER touched here.
#
# HARD SAFETY (C3): nothing in this stage may risk a bootloop. Two guards:
#   * the escape file / module-disable check (via engine/lib/safemode.sh, WS6) neuters ALL
#     writes when the user has planted the escape file;
#   * apply.sh --boot only permits nodes proven safe pre-boot.
# Idempotent: re-running produces the same device state.
MODDIR=${MODDIR:-}
if [ -z "$MODDIR" ]; then
  # Magisk exports MODDIR; when absent (manual run) resolve from our own path.
  case "$0" in
    */*) MODDIR=$(cd "${0%/*}" && pwd) ;;
    *)   MODDIR=$(cd "$(dirname "$0")" && pwd) ;;
  esac
fi
export MODDIR

LOG_DIR="$MODDIR/log"
mkdir -p "$LOG_DIR" 2>/dev/null || true
LOG="$LOG_DIR/boot.log"
blog() { printf '%s [%s] post-fs-data: %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '?')" "$1" "$2" >>"$LOG" 2>/dev/null; }

blog INFO "post-fs-data stage start"

# Safe-mode escape hatch (defense-in-depth; apply.sh --boot re-checks too).
SAFEMODE_LIB="$MODDIR/engine/lib/safemode.sh"
if [ -f "$SAFEMODE_LIB" ]; then
  # shellcheck source=/dev/null
  . "$SAFEMODE_LIB"
  if command -v safe_mode_active >/dev/null 2>&1 && safe_mode_active; then
    _why=safe-mode
    command -v safe_mode_reason >/dev/null 2>&1 && _why=$(safe_mode_reason 2>/dev/null || echo safe-mode)
    blog WARN "SAFE MODE ($_why) — skipping all early writes"
    exit 0
  fi
fi

APPLY="$MODDIR/engine/apply.sh"
if [ ! -f "$APPLY" ]; then
  blog ERROR "engine/apply.sh missing — nothing applied"
  exit 0
fi

# Apply only the early-safe subset of the active profile. apply.sh reads activeProfile
# from settings.json itself when no --profile is given. Never fail the boot on our account.
if sh "$APPLY" --boot >/dev/null 2>>"$LOG"; then
  blog INFO "early-safe subset applied"
else
  blog WARN "early-safe apply reported issues (see engine.log) — continuing boot"
fi

exit 0
