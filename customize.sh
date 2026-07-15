#!/system/bin/sh
# shellcheck shell=sh
#
# customize.sh — Magisk / KernelSU install-time script (WS6).
#
# Responsibilities:
#   1. COMPATIBILITY GATE — Android API >= 31 (Android 12+), arm64 ABI, and a
#      GKI-2.0-class kernel where positively detectable. Abort with a clear
#      message when the device cannot safely run the module.
#   2. PERMISSIONS (CSO C4) — set AND verify root:root ownership and
#      non-world-writable modes on every module file (scripts 0755, config/
#      0700, config/*.json 0600, snapshots store 0700/0600). If perms cannot be
#      enforced, abort the install (the engine also refuses to run on loose
#      perms — this is the install-side half of the same control).
#   3. Print the liability notice.
#
# Magisk/KernelSU expose: $MODPATH (staged module dir), $API (Android API),
# $ARCH ("arm64"/"arm"/"x64"/"x86"), plus ui_print() and abort(). We guard each
# so the script is testable outside the installer (VOLTCLAMP_SELFTEST=1).
#
# Pure POSIX sh, no bashisms.

# --- output shims (fall back to printf/exit when run outside the installer) --

say() {
    if command -v ui_print >/dev/null 2>&1; then
        ui_print "$1"
    else
        printf '%s\n' "$1"
    fi
}

die() {
    if command -v abort >/dev/null 2>&1; then
        abort "  ! $1"
    fi
    printf '  ! %s\n' "$1" >&2
    exit 1
}

# --- 1. compatibility gate ------------------------------------------------

MIN_API=31          # Android 12
GKI2_MAJOR=5        # GKI 2.0 = kernel 5.10+
GKI2_MINOR=10
HARD_MIN_MAJOR=5    # below 5.4 is definitively too old to be GKI-class
HARD_MIN_MINOR=4

check_api() {
    _api=${API:-0}
    case "$_api" in
        ''|*[!0-9]*)
            say "  ~ Could not read Android API level; continuing cautiously."
            return 0
            ;;
    esac
    if [ "$_api" -lt "$MIN_API" ]; then
        die "Android 12+ (API >= $MIN_API) required; this device is API $_api."
    fi
    say "  - Android API $_api (>= $MIN_API) ....... OK"
}

check_arch() {
    _arch=${ARCH:-}
    if [ -z "$_arch" ]; then
        # Derive from getprop when the installer var is absent.
        _abilist=$(getprop ro.product.cpu.abi 2>/dev/null)
        case "$_abilist" in
            arm64*) _arch=arm64 ;;
            armeabi*) _arch=arm ;;
            x86_64) _arch=x64 ;;
            x86) _arch=x86 ;;
        esac
    fi
    case "$_arch" in
        arm64)
            say "  - CPU architecture arm64 ............... OK"
            ;;
        arm|x86|x64|x86_64)
            die "arm64 devices only; detected '$_arch'. Aborting to avoid unsafe writes."
            ;;
        *)
            die "Unable to confirm arm64 architecture (got '${_arch:-unknown}'). Aborting."
            ;;
    esac
}

# Parse major/minor from `uname -r` (e.g. 5.15.78-android13 -> 5 15).
check_kernel() {
    _kr=$(uname -r 2>/dev/null)
    _maj=$(printf '%s' "$_kr" | cut -d. -f1)
    _min=$(printf '%s' "$_kr" | cut -d. -f2)
    case "$_maj$_min" in
        ''|*[!0-9]*)
            say "  ~ Kernel version unparseable ('$_kr'); skipping GKI check."
            return 0
            ;;
    esac
    case "$_min" in ''|*[!0-9]*) _min=0 ;; esac

    # Definitively too old to be GKI-class -> hard abort.
    if [ "$_maj" -lt "$HARD_MIN_MAJOR" ] || \
       { [ "$_maj" -eq "$HARD_MIN_MAJOR" ] && [ "$_min" -lt "$HARD_MIN_MINOR" ]; }; then
        die "Kernel $_kr is too old for this module (needs >= ${GKI2_MAJOR}.${GKI2_MINOR}, GKI 2.0)."
    fi

    # GKI 2.0 class (5.10+) -> ideal.
    if [ "$_maj" -gt "$GKI2_MAJOR" ] || \
       { [ "$_maj" -eq "$GKI2_MAJOR" ] && [ "$_min" -ge "$GKI2_MINOR" ]; }; then
        case "$_kr" in
            *android*|*gki*) say "  - GKI 2.0-class kernel ($_kr) ......... OK" ;;
            *) say "  - Kernel $_kr (>= ${GKI2_MAJOR}.${GKI2_MINOR}); GKI tag absent, proceeding." ;;
        esac
        return 0
    fi

    # 5.4–5.9: usable but pre-GKI-2.0. Warn, do not abort — the engine
    # probe-and-skips any node that is missing on this kernel.
    say "  ~ Kernel $_kr is pre-GKI-2.0; some nodes may be absent (they are skipped safely)."
}

# --- 2. permissions (CSO C4): set + verify --------------------------------

# True if the file's world-writable (o+w) bit is set.
is_world_writable() {
    _mode=$(stat -c '%a' "$1" 2>/dev/null) || return 1
    case "$_mode" in
        *[2367]) return 0 ;;   # last octal digit has the o+w bit
        *) return 1 ;;
    esac
}

owner_is_root() {
    _uid=$(stat -c '%u' "$1" 2>/dev/null) || return 1
    [ "$_uid" = "0" ]
}

running_as_root() {
    [ "$(id -u 2>/dev/null)" = "0" ]
}

set_perms() {
    _root=$1

    # Ownership: everything root:root. The installer always runs as uid 0, so a
    # failure there is fatal; off-device self-tests (non-root) only warn.
    if ! chown -R 0:0 "$_root" 2>/dev/null; then
        if running_as_root; then
            die "Could not set root:root ownership on module files."
        fi
        say "  ~ Not running as root; skipped chown (ownership verified only on-device)."
    fi

    # Directories traversable (0755), all scripts executable (0755).
    find "$_root" -type d -exec chmod 0755 {} + 2>/dev/null
    find "$_root" -type f -name '*.sh' -exec chmod 0755 {} + 2>/dev/null
    [ -f "$_root/customize.sh" ] && chmod 0755 "$_root/customize.sh" 2>/dev/null

    # Non-script regular files default to 0644 (world-readable, not writable).
    find "$_root" -type f ! -name '*.sh' -exec chmod 0644 {} + 2>/dev/null

    # Config is root-only.
    if [ -d "$_root/config" ]; then
        chmod 0700 "$_root/config" 2>/dev/null
        # Every JSON (settings + profiles) 0600.
        find "$_root/config" -type f -name '*.json' -exec chmod 0600 {} + 2>/dev/null
        # Snapshot store 0700 dir / 0600 files.
        mkdir -p "$_root/config/snapshots" 2>/dev/null
        chmod 0700 "$_root/config/snapshots" 2>/dev/null
        find "$_root/config/snapshots" -type f -exec chmod 0600 {} + 2>/dev/null
    fi

    # Log dir root-only.
    mkdir -p "$_root/log" 2>/dev/null
    chmod 0700 "$_root/log" 2>/dev/null
}

verify_perms() {
    _root=$1
    _bad=0

    # No module file may be world-writable, and all must be root-owned.
    # Feed find output via here-doc so the loop runs in THIS shell (a pipe
    # would put _bad in a subshell and lose the failure state).
    while IFS= read -r _f; do
        [ -n "$_f" ] || continue
        if is_world_writable "$_f"; then
            say "  ! world-writable file: ${_f#"$_root"/}"
            _bad=1
        fi
        if running_as_root && ! owner_is_root "$_f"; then
            say "  ! non-root-owned file: ${_f#"$_root"/}"
            _bad=1
        fi
    done <<EOF
$(find "$_root" -type f 2>/dev/null)
EOF

    # Config JSONs must be exactly 0600, config/ exactly 0700.
    if [ -d "$_root/config" ]; then
        while IFS= read -r _j; do
            [ -n "$_j" ] || continue
            _m=$(stat -c '%a' "$_j" 2>/dev/null)
            if [ "$_m" != "600" ]; then
                say "  ! config JSON not 0600 (is $_m): ${_j#"$_root"/}"
                _bad=1
            fi
        done <<EOF
$(find "$_root/config" -type f -name '*.json' 2>/dev/null)
EOF
        _cm=$(stat -c '%a' "$_root/config" 2>/dev/null)
        [ "$_cm" = "700" ] || { say "  ! config/ not 0700 (is $_cm)"; _bad=1; }
    fi

    [ "$_bad" -eq 0 ] || die "Permission verification FAILED — refusing to install with loose perms (CSO C4)."
    say "  - Ownership root:root + non-world-writable verified ... OK"
}

# --- 3. liability notice --------------------------------------------------

print_liability() {
    say " "
    say "=================== LIABILITY NOTICE ==================="
    say " This module is verified for STRUCTURE and SAFETY, but is"
    say " NOT field-tested on your specific device. Hardware writes"
    say " (charging, thermal, CPU/GPU limits) can degrade battery"
    say " health or cause instability. You accept the risk."
    say " "
    say " Recovery: create an empty file /sdcard/.voltclamp_safe"
    say " and reboot to neuter all risky writes on the next boot."
    say "======================================================="
    say " "
}

# --- main -----------------------------------------------------------------

main() {
    _modroot=${MODPATH:-.}

    say " "
    say "  VoltClamp — battery saver (root)"
    say "  Running compatibility + safety checks..."
    say " "

    check_api
    check_arch
    check_kernel

    say " "
    say "  Applying + verifying file permissions (CSO C4)..."
    set_perms "$_modroot"
    verify_perms "$_modroot"

    print_liability

    say "  Install checks passed. Reboot to activate."
}

# VOLTCLAMP_SELFTEST=1 sources this file for unit-testing the helpers without
# running the installer flow.
[ "${VOLTCLAMP_SELFTEST:-0}" = "1" ] || main
