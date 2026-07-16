# shellcheck shell=sh
# VoltClamp — drain domain: per-app battery attribution from batterystats.
#
# Sourced by `vc` AFTER lib/. FUNCTION DEFINITIONS ONLY — no top-level side effects.
#
# Handler (wired to the `drain` case; BE_1 wraps the fragment in json_ok):
#   domain_get_drain   -> prints a JSON ARRAY fragment, sorted DESC by mahEstimate:
#                         [{"pkg":"...","uid":N,"drainPct":P,"mahEstimate":M}, ...]
#
# STRICTLY read-only / side-effect-free (like telemetry): no writes, no logging.
# Parses `dumpsys batterystats --charged` (falls back to `dumpsys batterystats`).
# batterystats format varies across Android versions, so parsing is defensive and
# degrades gracefully to an empty array `[]` when unavailable/unparseable.

# Runs dumpsys with a wall-clock cap so a slow/hung service can't block the caller.
drain_dumpsys() (
  if command -v timeout >/dev/null 2>&1; then
    timeout 25 "${VC_DUMPSYS_BIN:-dumpsys}" "$@" 2>/dev/null
  else
    "${VC_DUMPSYS_BIN:-dumpsys}" "$@" 2>/dev/null
  fi
)

# Prints raw batterystats text (prefers --charged), or empty if unavailable.
drain_raw() (
  if ! command -v "${VC_DUMPSYS_BIN:-dumpsys}" >/dev/null 2>&1; then
    exit 0
  fi
  _out=$(drain_dumpsys batterystats --charged) || _out=""
  if [ -z "$_out" ]; then
    _out=$(drain_dumpsys batterystats) || _out=""
  fi
  printf '%s' "$_out"
)

# Prints the uid map lines ("package:X uid:N"), or empty.
drain_pkgmap() (
  _m=$("${VC_CMD_BIN:-cmd}" package list packages -U 2>/dev/null) || _m=""
  if [ -z "$_m" ]; then
    _m=$("${VC_PM_BIN:-pm}" list packages -U 2>/dev/null) || _m=""
  fi
  printf '%s' "$_m"
)

# Parses (map, raw) -> JSON array fragment.
drain_parse() (
  _map=$1
  _raw=$2
  {
    printf '%s\n' "$_map" | sed 's/^/MAP /'
    printf '%s\n' "$_raw"
  } | awk '
      BEGIN { inest = 0; total = 0; sum = 0; n = 0 }
      /^MAP / {
        line = $0; sub(/^MAP /, "", line)
        pk = ""; u = ""
        if (match(line, /package:[A-Za-z0-9._]+/)) pk = substr(line, RSTART + 8, RLENGTH - 8)
        if (match(line, /[Uu][Ii][Dd]:[0-9]+/))    u  = substr(line, RSTART + 4, RLENGTH - 4)
        if (u != "" && pk != "") map[u] = pk
        next
      }
      /Estimated power use/ { inest = 1; next }
      inest && /^[ \t]*$/   { inest = 0; next }
      inest == 1 {
        if (match($0, /Computed drain: [0-9.]+/)) {
          s = substr($0, RSTART, RLENGTH); sub(/Computed drain: /, "", s); total = s + 0
        }
        if (toupper($1) == "UID") {
          id = $2; sub(/:$/, "", id)
          mah = $3 + 0
          if (mah > 0) {
            uidnum = -1
            if (id ~ /^u[0-9]+a[0-9]+$/) {
              usr = id; sub(/^u/, "", usr); sub(/a.*/, "", usr)
              app = id; sub(/^u[0-9]+a/, "", app)
              uidnum = usr * 100000 + 10000 + app
            } else if (id ~ /^[0-9]+$/) {
              uidnum = id + 0
            }
            if (uidnum >= 0) { n++; A_uid[n] = uidnum; A_mah[n] = mah; sum += mah }
          }
        }
      }
      END {
        if (total <= 0) total = sum
        if (total <= 0) total = 1
        for (i = 1; i <= n; i++) {
          u = A_uid[i]
          pk = (u in map) ? map[u] : ("uid:" u)
          printf "%.1f\t%d\t%s\t%.1f\n", A_mah[i], u, pk, 100 * A_mah[i] / total
        }
      }
    ' \
    | sort -rn \
    | awk -F'\t' '
        BEGIN { printf "["; f = 1 }
        NF >= 4 {
          if (!f) printf ","
          printf "{\"pkg\":\"%s\",\"uid\":%d,\"drainPct\":%s,\"mahEstimate\":%s}", $3, $2, $4, $1
          f = 0
        }
        END { printf "]" }
      '
)

domain_get_drain() {
  _raw=$(drain_raw)
  if [ -z "$_raw" ]; then
    printf '[]'
    return 0
  fi
  _map=$(drain_pkgmap)
  _out=$(drain_parse "$_map" "$_raw") || _out=""
  if [ -z "$_out" ]; then
    printf '[]'
  else
    printf '%s' "$_out"
  fi
  return 0
}
