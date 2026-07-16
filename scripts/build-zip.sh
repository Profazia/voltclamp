#!/usr/bin/env sh
# =============================================================================
# VoltClamp — build-zip.sh
# Assemble the flashable Magisk/KernelSU module zip.
#
# Pipeline (fail-fast — any step failing aborts the whole build):
#   1. Build the WebUI (web/) so module/webroot is fresh.
#   2. Stage the CONTENTS of module/ at the ZIP ROOT (module.prop + boot scripts
#      + bin/ + webroot/) — NOT nested under a module/ folder.
#   3. Add the canonical Magisk-module-template installer stub under
#      META-INF/com/google/android/ so the zip flashes in Magisk, in the
#      KernelSU manager, and via MMRL / WebUI-X.
#   4. Fix modes: scripts + vc + vc-autod + vendor/jq-* = 0755; lib/ + domains/
#      + module.prop + webroot + updater-script = 0644.
#   5. Emit dist/voltclamp-v<version>.zip (version read from module.prop).
#   6. Print a SHA-256 checksum and self-verify the archive layout.
#
# Idempotent: a stale staging tree and a previous zip are removed each run.
# Portable POSIX sh; shellcheck-clean (shellcheck -s sh scripts/build-zip.sh).
# =============================================================================

set -eu

# --- Resolve the repository root from this script's location -----------------
# Works whether invoked as `sh scripts/build-zip.sh` from the repo root or by
# absolute path. We deliberately avoid $0 dirname games that break under `sh`
# by requiring the well-known repo markers to be present.
unset CDPATH
SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd -P)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd -P)
cd "$REPO_ROOT"

MODULE_DIR="$REPO_ROOT/module"
WEB_DIR="$REPO_ROOT/web"
DIST_DIR="$REPO_ROOT/dist"
STAGE_DIR="$REPO_ROOT/build/zip-stage"
PROP="$MODULE_DIR/module.prop"

log()  { printf '[build-zip] %s\n' "$*"; }
die()  { printf '[build-zip] ERROR: %s\n' "$*" >&2; exit 1; }

# --- Preconditions -----------------------------------------------------------
[ -f "$PROP" ]                || die "module.prop not found at $PROP"
[ -d "$WEB_DIR" ]             || die "web/ not found at $WEB_DIR"
[ -x "$MODULE_DIR/bin/vc" ] || [ -f "$MODULE_DIR/bin/vc" ] \
                             || die "module/bin/vc missing — nothing to package"
command -v zip       >/dev/null 2>&1 || die "the 'zip' tool is required"
command -v npm       >/dev/null 2>&1 || die "npm is required to build the WebUI"

# Prefer sha256sum; fall back to shasum -a 256 (BSD/macOS).
if command -v sha256sum >/dev/null 2>&1; then
  sha256() { sha256sum "$1"; }
elif command -v shasum >/dev/null 2>&1; then
  sha256() { shasum -a 256 "$1"; }
else
  die "no sha256 tool found (need sha256sum or shasum)"
fi

# --- Version (strip a single optional leading 'v' so v1.0.0 -> 1.0.0) --------
VERSION_RAW=$(sed -n 's/^version=//p' "$PROP" | head -n1 | tr -d ' \r')
[ -n "$VERSION_RAW" ] || die "could not read 'version=' from module.prop"
VERSION_NUM=${VERSION_RAW#v}
ZIP_NAME="voltclamp-v${VERSION_NUM}.zip"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
log "packaging VoltClamp version '$VERSION_RAW' -> $ZIP_NAME"

# --- 1. Build the WebUI (fresh webroot) --------------------------------------
log "building WebUI (cd web && npm run build)"
( cd "$WEB_DIR" && npm run build )
[ -f "$MODULE_DIR/webroot/index.html" ] \
  || die "web build did not produce module/webroot/index.html"

# --- 2. Clean, idempotent staging tree ---------------------------------------
log "staging module contents at zip root"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

# Copy the CONTENTS of module/ (not the module/ dir itself) to the stage root.
# The trailing '/.' copies directory contents including nested trees.
cp -R "$MODULE_DIR/." "$STAGE_DIR/"

# Drop anything that must never ship inside a root module's webroot/bundle.
find "$STAGE_DIR" -name '.DS_Store' -type f -delete 2>/dev/null || true
find "$STAGE_DIR" -name '*.map' -type f -delete 2>/dev/null || true

# --- 3. Installer stub (canonical Magisk module template) --------------------
# update-binary sources Magisk's util_functions.sh and calls install_module,
# which extracts the archive to MODPATH, runs customize.sh, and applies perms.
# KernelSU's manager and MMRL/WebUI-X honour the same template.
META_DIR="$STAGE_DIR/META-INF/com/google/android"
mkdir -p "$META_DIR"

cat > "$META_DIR/update-binary" <<'UPDATE_BINARY'
#!/sbin/sh

#################
# Initialization
#################

umask 022

# echo before loading util_functions
ui_print() { echo "$1"; }

require_new_magisk() {
  ui_print "*******************************"
  ui_print " Please install Magisk v20.4+! "
  ui_print "*******************************"
  exit 1
}

#########################
# Load util_functions.sh
#########################

OUTFD=$2
ZIPFILE=$3

mount /data 2>/dev/null

[ -f /data/adb/magisk/util_functions.sh ] || require_new_magisk
. /data/adb/magisk/util_functions.sh
[ "$MAGISK_VER_CODE" -lt 20400 ] && require_new_magisk

install_module
exit 0
UPDATE_BINARY

# updater-script is the one-line #MAGISK marker (the template requires it).
printf '#MAGISK\n' > "$META_DIR/updater-script"

# --- 4. Permissions ----------------------------------------------------------
# Baseline: every dir 0755, every file 0644. Then flip the executables to 0755.
log "applying file modes"
find "$STAGE_DIR" -type d -exec chmod 0755 {} +
find "$STAGE_DIR" -type f -exec chmod 0644 {} +

# Boot scripts (run by the installer / boot stages).
for s in customize.sh service.sh post-fs-data.sh uninstall.sh; do
  [ -f "$STAGE_DIR/$s" ] && chmod 0755 "$STAGE_DIR/$s"
done

# The CLI + daemon.
[ -f "$STAGE_DIR/bin/vc" ]      && chmod 0755 "$STAGE_DIR/bin/vc"
[ -f "$STAGE_DIR/bin/vc-autod" ] && chmod 0755 "$STAGE_DIR/bin/vc-autod"

# Vendored jq binaries (per-arch static ELF).
for jqb in "$STAGE_DIR"/bin/vendor/jq-*; do
  [ -f "$jqb" ] && chmod 0755 "$jqb"
done

# The installer stub must be executable.
chmod 0755 "$META_DIR/update-binary"

# lib/ + domains/ are SOURCED, never executed -> stay 0644 (set by the baseline
# find above). module.prop, updater-script, webroot/* also stay 0644.

# --- 5. Build the zip (contents at root, deterministic-ish) ------------------
log "creating $ZIP_PATH"
mkdir -p "$DIST_DIR"
rm -f "$ZIP_PATH"
(
  cd "$STAGE_DIR"
  # -X: drop extra attributes (uid/gid, extra timestamps) — unix perm bits are
  # kept in the external attributes, which Magisk/KernelSU read. -r recurse,
  # -y store symlinks as-is (there are none, but explicit is safer).
  zip -X -r -y "$ZIP_PATH" . >/dev/null
)
[ -f "$ZIP_PATH" ] || die "zip was not created"

# --- 6. Self-verify layout + checksum ----------------------------------------
log "verifying archive layout"
LISTING=$(unzip -Z1 "$ZIP_PATH")
printf '%s\n' "$LISTING" | grep -qx 'module.prop' \
  || die "module.prop is not at the zip root (layout is wrong)"
printf '%s\n' "$LISTING" | grep -qx 'META-INF/com/google/android/update-binary' \
  || die "installer stub META-INF/.../update-binary missing"
printf '%s\n' "$LISTING" | grep -qx 'META-INF/com/google/android/updater-script' \
  || die "updater-script missing"
printf '%s\n' "$LISTING" | grep -qx 'bin/vc' \
  || die "bin/vc missing from archive"
printf '%s\n' "$LISTING" | grep -qx 'webroot/index.html' \
  || die "webroot/index.html missing from archive"

log "OK — flashable module built:"
printf '\n'
SUM_LINE=$(sha256 "$ZIP_PATH")
SIZE=$(wc -c < "$ZIP_PATH" | tr -d ' ')
printf '  file    : %s\n' "$ZIP_PATH"
printf '  size    : %s bytes\n' "$SIZE"
printf '  sha256  : %s\n' "$(printf '%s' "$SUM_LINE" | awk '{print $1}')"
printf '\n'
log "done"
