#!/system/bin/sh
# shellcheck shell=sh
#
# Lint gate — HARD GATE (CONTRACT §10.1).
# Runs the shellcheck linter over EVERY .sh file in the repo (engine, boot, install,
# test). Exits NON-ZERO on any finding. This is a verification gate: it must
# fail loudly so a lint error can never ship.
#
# Usage:  sh test/shellcheck.sh
# Honors: $SHELLCHECK (path to the shellcheck binary, default "shellcheck").
#
# Portable across the CI host (bash/dash) — pure POSIX sh, no bashisms.

set -u

# Resolve repo root as the parent of this script's dir, so the gate works from
# any working directory.
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd)
SHELLCHECK=${SHELLCHECK:-shellcheck}

if ! command -v "$SHELLCHECK" >/dev/null 2>&1; then
    printf 'ERROR: shellcheck binary not found (set the SHELLCHECK env var to its path)\n' >&2
    exit 2
fi

cd "$REPO_ROOT" || exit 2

# Collect every tracked shell script. Skip VCS/build/generated dirs and the
# fixture tree (fixtures are DATA, not scripts).
files=$(find . \
    -type d \( -name .git -o -name node_modules -o -path './test/fixtures' \) -prune \
    -o -type f -name '*.sh' -print | sort)

if [ -z "$files" ]; then
    printf 'ERROR: no .sh files found to lint\n' >&2
    exit 2
fi

count=0
failed=0
for f in $files; do
    count=$((count + 1))
    # Treat the file as POSIX sh; per-file `# shellcheck shell=` directives and
    # shebangs still apply. -x lets shellcheck follow `.`/source into libs.
    if ! "$SHELLCHECK" -s sh -x "$f"; then
        failed=$((failed + 1))
    fi
done

printf '\n'
if [ "$failed" -ne 0 ]; then
    printf 'SHELLCHECK: FAIL — %d of %d file(s) had findings\n' "$failed" "$count" >&2
    exit 1
fi

printf 'SHELLCHECK: PASS — %d file(s) clean\n' "$count"
exit 0
