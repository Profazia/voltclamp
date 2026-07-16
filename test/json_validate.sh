#!/system/bin/sh
# shellcheck shell=sh
#
# json_validate.sh — JSON validation gate.
# Every JSON the module ships (persisted config, profiles, WebUI fixtures, test
# fixtures) MUST parse, and the persistence files must match CONTRACT §7 shape:
#   settings.json          -> has .version and .activeProfile
#   profiles/<id>.json     -> has .id and an .actions array
# Exits non-zero on any parse error or shape violation. Skips (exit 0) with a
# clear note if jq is unavailable. Pure POSIX sh.

set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=test/lib.sh
. "$SCRIPT_DIR/lib.sh"
REPO=$(lib_repo_root "$SCRIPT_DIR")

if ! lib_have_jq; then
    printf 'JSON: SKIPPED — jq not available on this host.\n'
    exit 0
fi

printf 'JSON validation (parse + CONTRACT §7 shape)\n\n'

# 1. Every *.json under known roots must parse.
ROOTS="config test/fixtures webroot/js/fixtures"
for _r in $ROOTS; do
    [ -d "$REPO/$_r" ] || continue
    while IFS= read -r _j; do
        [ -n "$_j" ] || continue
        if jq -e '.' "$_j" >/dev/null 2>&1; then
            t_pass "parses: ${_j#"$REPO"/}"
        else
            t_fail "does NOT parse: ${_j#"$REPO"/}"
        fi
    done <<EOF
$(find "$REPO/$_r" -type f -name '*.json' 2>/dev/null | sort)
EOF
done

# 2. settings.json shape (real config only; skip if WS5 hasn't shipped it).
_settings="$REPO/config/settings.json"
if [ -f "$_settings" ]; then
    _v=$(jq -r '.version // empty' "$_settings" 2>/dev/null)
    _ap=$(jq -r '.activeProfile // empty' "$_settings" 2>/dev/null)
    if [ -n "$_v" ]; then t_pass 'settings.json has .version'; else t_fail 'settings.json missing .version'; fi
    if [ -n "$_ap" ]; then t_pass 'settings.json has .activeProfile'; else t_fail 'settings.json missing .activeProfile'; fi
fi

# 3. Every profile has .id and an .actions array.
_pdir="$REPO/config/profiles"
if [ -d "$_pdir" ]; then
    while IFS= read -r _p; do
        [ -n "$_p" ] || continue
        _id=$(jq -r '.id // empty' "$_p" 2>/dev/null)
        _isarr=$(jq -r '(.actions | type) // "missing"' "$_p" 2>/dev/null)
        _name=${_p#"$REPO"/}
        if [ -n "$_id" ]; then t_pass "profile has .id: $_name"; else t_fail "profile missing .id: $_name"; fi
        if [ "$_isarr" = "array" ]; then t_pass "profile .actions is array: $_name"; else t_fail "profile .actions not an array: $_name"; fi
    done <<EOF
$(find "$_pdir" -type f -name '*.json' 2>/dev/null | sort)
EOF
fi

t_summary "JSON"
