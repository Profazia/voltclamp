#!/system/bin/sh
# shellcheck shell=sh
#
# snapshot.sh — snapshot / revert engine (CONTRACT §9.6, CSO control C6).
# WS6 owns this file.
#
# Guarantee: BEFORE the engine writes any hardware node, the node's CURRENT
# (stock) value is captured, keyed by action + node, under a root-only store.
# revert restores captured values byte-for-byte, so a device can always be
# returned to the exact state that preceded a module write. A snapshot is
# captured ONCE per action+node — a second write does NOT overwrite the stored
# original, so the stored value is always the true pre-module (stock) value.
#
# Sourced by WS1's common.sh::write_node (capture-before-write) AND runnable as
# a CLI by uninstall.sh and the test harness:
#
#   Functions (when sourced):
#     snapshot <action> <node>     capture node's current value under <action>
#     snapshot_capture <node>      capture using $SNAP_ACTION (or $ACTION_ID)
#     revert <action>              restore every node captured under <action>
#     revert_all                   restore every captured node, clear the store
#     snapshot_clear <action>      drop <action>'s snapshots without restoring
#
#   CLI (when executed):  sh snapshot.sh <snapshot|revert|revert_all|...> [args]
#
# Store layout ($SNAPDIR, default $MODDIR/config/snapshots, mode 0700):
#   <key>.meta   two lines: action=<id> / node=<abs path>   (mode 0600)
#   <key>.value  exact raw bytes of the node at capture time (mode 0600)
# Two files keep the value byte-exact (no header parsing corrupts it).
#
# Error contract: on capture/restore failure the functions return non-zero so
# the caller can surface CONTRACT §6 code 46 (snapshot/revert failure).
#
# Pure POSIX sh (dash/mksh/toybox-ash compatible), no bashisms.

# --- store location -------------------------------------------------------

snap_dir() {
    if [ -n "${SNAPDIR:-}" ]; then
        printf '%s' "$SNAPDIR"
    else
        printf '%s/config/snapshots' "${MODDIR:-.}"
    fi
}

# Create the store with root-only perms. Returns non-zero if it can't.
snap_ensure_dir() {
    _sd=$(snap_dir)
    if [ ! -d "$_sd" ]; then
        mkdir -p "$_sd" 2>/dev/null || return 1
    fi
    chmod 0700 "$_sd" 2>/dev/null
    return 0
}

# --- internal helpers -----------------------------------------------------

# Physical path of a canonical node. Keys/metadata use the CANONICAL path
# (SYSFS_ROOT-independent, so a snapshot survives a root change); only the
# actual open/read/write prepends $SYSFS_ROOT — matching common.sh::write_node.
snap_real_path() {
    printf '%s%s' "${SYSFS_ROOT:-}" "$1"
}

# Deterministic, filesystem-safe key for an (action,node) pair.
# Action is sanitised for readability; a CRC of the node disambiguates so two
# distinct nodes never collide to the same key.
snap_key() {
    _act=$(printf '%s' "$1" | sed 's/[^A-Za-z0-9._-]/_/g')
    _crc=$(printf '%s' "$2" | cksum | cut -d' ' -f1)
    printf '%s.%s' "$_act" "$_crc"
}

snap_log() {
    # $1 level, $2 msg — mirror to stderr; append to engine log if present.
    printf '[snapshot] %s: %s\n' "$1" "$2" >&2
    _logdir="${MODDIR:-}/log"
    if [ -n "${MODDIR:-}" ] && [ -d "$_logdir" ]; then
        printf '[snapshot] %s: %s\n' "$1" "$2" >> "$_logdir/engine.log" 2>/dev/null || true
    fi
}

# --- capture --------------------------------------------------------------

# snapshot <action> <node>
# Captures <node>'s current value under <action>, once. No-op (success) if the
# node is already captured or the node is absent/unreadable (nothing to revert).
snapshot() {
    _action=$1
    _node=$2
    if [ -z "$_action" ] || [ -z "$_node" ]; then
        snap_log ERROR "snapshot needs <action> <node>"
        return 1
    fi
    _real=$(snap_real_path "$_node")
    # Nothing to capture if the node does not exist / is unreadable — a later
    # write to it would also fail, so this is not a snapshot failure.
    if [ ! -e "$_real" ] || [ ! -r "$_real" ]; then
        snap_log WARN "node absent/unreadable, nothing to snapshot: (redacted)"
        return 0
    fi
    if ! snap_ensure_dir; then
        snap_log ERROR "cannot create snapshot store"
        return 1
    fi
    _sd=$(snap_dir)
    _key=$(snap_key "$_action" "$_node")
    _meta="$_sd/$_key.meta"
    _val="$_sd/$_key.value"

    # Capture ONCE: preserve the first (stock) value across repeated writes.
    if [ -f "$_val" ] && [ -f "$_meta" ]; then
        snap_log DEBUG "already captured, preserving original"
        return 0
    fi

    if ! cat "$_real" > "$_val" 2>/dev/null; then
        rm -f "$_val" 2>/dev/null
        snap_log ERROR "failed reading node value for snapshot"
        return 1
    fi
    {
        printf 'action=%s\n' "$_action"
        printf 'node=%s\n' "$_node"
    } > "$_meta" 2>/dev/null || {
        rm -f "$_val" "$_meta" 2>/dev/null
        snap_log ERROR "failed writing snapshot metadata"
        return 1
    }
    chmod 0600 "$_meta" "$_val" 2>/dev/null
    return 0
}

# snapshot_capture <node> — action taken from $SNAP_ACTION, else $ACTION_ID.
# Lets common.sh::write_node capture without threading the action id through
# the signature, if that is how WS1 prefers to wire the hook.
snapshot_capture() {
    _a=${SNAP_ACTION:-${ACTION_ID:-}}
    if [ -z "$_a" ]; then
        snap_log ERROR "snapshot_capture: no SNAP_ACTION/ACTION_ID in scope"
        return 1
    fi
    snapshot "$_a" "$1"
}

# --- restore --------------------------------------------------------------

# Restore one snapshot given its .meta path. Removes both files on success.
snap_restore_one() {
    _meta=$1
    [ -f "$_meta" ] || return 0
    _val=${_meta%.meta}.value
    _node=$(sed -n 's/^node=//p' "$_meta" 2>/dev/null | head -n1)
    if [ -z "$_node" ] || [ ! -f "$_val" ]; then
        snap_log ERROR "corrupt snapshot, cannot restore"
        return 1
    fi
    _real=$(snap_real_path "$_node")
    if [ ! -w "$_real" ] && [ ! -w "$(dirname "$_real")" ]; then
        # Node vanished (e.g. offlined cluster) — cannot restore. Report.
        snap_log ERROR "target node not writable, restore skipped"
        return 1
    fi
    if ! cat "$_val" > "$_real" 2>/dev/null; then
        snap_log ERROR "restore write failed"
        return 1
    fi
    rm -f "$_meta" "$_val" 2>/dev/null
    return 0
}

# revert <action> — restore every node captured under <action>.
revert() {
    _action=$1
    if [ -z "$_action" ]; then
        snap_log ERROR "revert needs <action>"
        return 1
    fi
    _sd=$(snap_dir)
    [ -d "$_sd" ] || return 0
    _rc=0
    for _meta in "$_sd"/*.meta; do
        [ -f "$_meta" ] || continue
        _a=$(sed -n 's/^action=//p' "$_meta" 2>/dev/null | head -n1)
        [ "$_a" = "$_action" ] || continue
        snap_restore_one "$_meta" || _rc=1
    done
    return "$_rc"
}

# revert_all — restore every captured node, then clear the store.
revert_all() {
    _sd=$(snap_dir)
    [ -d "$_sd" ] || return 0
    _rc=0
    for _meta in "$_sd"/*.meta; do
        [ -f "$_meta" ] || continue
        snap_restore_one "$_meta" || _rc=1
    done
    # Best-effort sweep of any orphaned value files.
    for _orphan in "$_sd"/*.value; do
        [ -f "$_orphan" ] || continue
        rm -f "$_orphan" 2>/dev/null
    done
    return "$_rc"
}

# snapshot_clear <action> — drop an action's snapshots WITHOUT restoring
# (used after a value has been committed as the new stable baseline).
snapshot_clear() {
    _action=$1
    [ -n "$_action" ] || return 1
    _sd=$(snap_dir)
    [ -d "$_sd" ] || return 0
    for _meta in "$_sd"/*.meta; do
        [ -f "$_meta" ] || continue
        _a=$(sed -n 's/^action=//p' "$_meta" 2>/dev/null | head -n1)
        [ "$_a" = "$_action" ] || continue
        rm -f "$_meta" "${_meta%.meta}.value" 2>/dev/null
    done
    return 0
}

# --- CLI (only when executed directly, never when sourced) ----------------

snap_cli() {
    _cmd=$1
    [ "$#" -gt 0 ] && shift
    case "$_cmd" in
        snapshot)    snapshot "$@" ;;
        revert)      revert "$@" ;;
        revert_all|revert-all) revert_all ;;
        clear)       snapshot_clear "$@" ;;
        *)
            printf 'usage: snapshot.sh {snapshot <action> <node>|revert <action>|revert_all|clear <action>}\n' >&2
            return 2
            ;;
    esac
}

case "$0" in
    */snapshot.sh|snapshot.sh)
        snap_cli "$@"
        exit $?
        ;;
esac
