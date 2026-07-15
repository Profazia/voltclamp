#!/system/bin/sh
# shellcheck shell=sh
#
# safemode.sh — bootloop escape mechanism (CSO control C3).
#
# WS6 owns this file. It is SOURCED by WS5's boot scripts (post-fs-data.sh,
# service.sh) and by engine/apply.sh (defense-in-depth). When "safe mode" is
# active, callers MUST skip every risky hardware write and log at WARN.
#
# Safe mode is active when ANY of these is true:
#   * user-plantable escape file  /sdcard/.<modid>_safe
#   * fallback path               /storage/emulated/0/.<modid>_safe
#   * Magisk/KernelSU disable flag $MODDIR/disable
#   * Magisk/KernelSU remove flag  $MODDIR/remove
#
# The escape file gives a user with a possibly-bootlooping device a zero-shell
# recovery path: create an empty file on the (adb/recovery-mountable) sdcard and
# reboot — the module neuters all risky writes on the next boot without needing
# root access or the WebUI.
#
# Public interface (all POSIX sh, no bashisms):
#   safemode_modid            -> echoes the resolved module id
#   safemode_escape_file      -> echoes the primary escape-file path
#   safe_mode_active          -> exit 0 (true) if safe mode active, else 1
#   safe_mode_reason          -> echoes a short reason token, or "none"
#   safemode_arm [reason]     -> create the escape file (arm safe mode)
#   safemode_disarm           -> remove BOTH escape-file paths (disarm)
#   safemode_self_disable     -> create $MODDIR/disable (watchdog kill-switch)
#
# Contract: never hardcode a literal module id. It is resolved from $MODID
# (exported by boot scripts) or parsed from $MODDIR/module.prop.

# --- module id resolution -------------------------------------------------

safemode_modid() {
    if [ -n "${MODID:-}" ]; then
        printf '%s' "$MODID"
        return 0
    fi
    _sm_propfile="${MODDIR:-}/module.prop"
    if [ -n "${MODDIR:-}" ] && [ -r "$_sm_propfile" ]; then
        # id=<value> ; take first match, strip CR, trim.
        _sm_id=$(grep -m1 '^id=' "$_sm_propfile" 2>/dev/null | cut -d= -f2- | tr -d '\r' | tr -d ' ')
        if [ -n "$_sm_id" ]; then
            printf '%s' "$_sm_id"
            return 0
        fi
    fi
    # No safe fallback: without an id we cannot name the escape file. Signal
    # the caller so it can fail loudly rather than guess a wrong id.
    return 1
}

# --- escape-file paths ----------------------------------------------------

# The sdcard base dirs are overridable ONLY for device-free testing via
# $SAFEMODE_SDCARD / $SAFEMODE_STORAGE. On a real device both are unset, so the
# canonical /sdcard paths are used exactly as documented.
safemode_escape_file() {
    _sm_id=$(safemode_modid) || return 1
    printf '%s/.%s_safe' "${SAFEMODE_SDCARD:-/sdcard}" "$_sm_id"
}

safemode_escape_file_fallback() {
    _sm_id=$(safemode_modid) || return 1
    printf '%s/.%s_safe' "${SAFEMODE_STORAGE:-/storage/emulated/0}" "$_sm_id"
}

# --- detection ------------------------------------------------------------

# Echoes a short reason token if safe mode is active, else "none".
safe_mode_reason() {
    _sm_primary=$(safemode_escape_file 2>/dev/null)
    _sm_fallback=$(safemode_escape_file_fallback 2>/dev/null)

    if [ -n "$_sm_primary" ] && [ -e "$_sm_primary" ]; then
        printf 'escape-file'
        return 0
    fi
    if [ -n "$_sm_fallback" ] && [ -e "$_sm_fallback" ]; then
        printf 'escape-file'
        return 0
    fi
    if [ -n "${MODDIR:-}" ] && [ -e "${MODDIR}/remove" ]; then
        printf 'module-remove'
        return 0
    fi
    if [ -n "${MODDIR:-}" ] && [ -e "${MODDIR}/disable" ]; then
        printf 'module-disabled'
        return 0
    fi
    printf 'none'
    return 0
}

# Returns 0 (true) when safe mode is active.
safe_mode_active() {
    [ "$(safe_mode_reason)" != "none" ]
}

# --- actuators ------------------------------------------------------------

# Arm safe mode by creating the escape file. Best-effort: tries the primary
# path, then the fallback. A short reason is written into the file for humans.
safemode_arm() {
    _sm_reason=${1:-manual}
    _sm_id=$(safemode_modid) || return 1
    _sm_primary=$(safemode_escape_file 2>/dev/null) || return 1
    _sm_fallback=$(safemode_escape_file_fallback 2>/dev/null)

    if printf '%s safe-mode armed: %s\n' "$_sm_id" "$_sm_reason" > "$_sm_primary" 2>/dev/null; then
        return 0
    fi
    if [ -n "$_sm_fallback" ] && \
       printf '%s safe-mode armed: %s\n' "$_sm_id" "$_sm_reason" > "$_sm_fallback" 2>/dev/null; then
        return 0
    fi
    return 1
}

# Disarm safe mode by removing BOTH escape-file paths. Idempotent.
safemode_disarm() {
    _sm_primary=$(safemode_escape_file 2>/dev/null)
    _sm_fallback=$(safemode_escape_file_fallback 2>/dev/null)
    [ -n "$_sm_primary" ] && rm -f "$_sm_primary" 2>/dev/null
    [ -n "$_sm_fallback" ] && rm -f "$_sm_fallback" 2>/dev/null
    return 0
}

# Watchdog kill-switch: create the Magisk/KernelSU disable flag so the whole
# module is skipped on the next boot. Used by a boot watchdog when a risky
# apply is suspected of causing an unclean boot.
safemode_self_disable() {
    [ -n "${MODDIR:-}" ] || return 1
    : > "${MODDIR}/disable" 2>/dev/null
}
