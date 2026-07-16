# shellcheck shell=sh
# json.sh — the UI<->shell JSON seam (CONTRACTS §3).
#
# Every `vc` invocation prints exactly ONE JSON object on stdout:
#   success: {"ok":true,"data":<value>}
#   failure: {"ok":false,"errno":N,"error":"<code>","message":"<human>"}
# errno doubles as the process exit code. The UI keys off ok/errno and NEVER
# parses human prose, so error `code`s are stable machine tokens (§3).

# json_str <raw> — emit <raw> as a safely-escaped, double-quoted JSON string.
# Handles backslash, quote, and all control characters so untrusted values
# (error context, node contents) can never break out of the string.
json_str() {
	printf '%s' "${1-}" | awk '
		BEGIN { RS = "\1"; ORS = ""; printf "\"" }
		{
			s = $0
			gsub(/\\/, "\\\\", s)
			gsub(/"/, "\\\"", s)
			gsub(/\t/, "\\t", s)
			gsub(/\r/, "\\r", s)
			gsub(/\n/, "\\n", s)
			gsub(/[\000-\037]/, " ", s)
			printf "%s", s
		}
		END { printf "\"" }
	'
}

# json_kv <key> <json_value> — emit "key":<value> (caller wraps in {}).
# The value is raw JSON already; the key is escaped.
json_kv() {
	printf '%s:%s' "$(json_str "$1")" "$2"
}

# json_ok [json_data] — emit the success envelope. <json_data> is raw JSON
# (object/array/scalar); defaults to null. Returns 0.
json_ok() {
	VC_EMITTED=1
	printf '{"ok":true,"data":%s}\n' "${1:-null}"
	return 0
}

# json_err <errno> <code> <message> — emit the failure envelope and EXIT with
# <errno>. This terminates the process (fail-closed); callers rely on it to
# abort a write pipeline with ZERO side effects already having occurred.
json_err() {
	_je_errno=$1
	case ${_je_errno} in
		''|*[!0-9]*) _je_errno=1 ;;
	esac
	[ "${_je_errno}" -ne 0 ] || _je_errno=1
	VC_EMITTED=1
	printf '{"ok":false,"errno":%s,"error":%s,"message":%s}\n' \
		"${_je_errno}" "$(json_str "${2:-internal}")" "$(json_str "${3:-error}")"
	exit "${_je_errno}"
}

# --- strict JSON parsing (M2/M12) ---------------------------------------------
# Structured payloads (profiles, automation config) are parsed strictly and are
# NEVER sourced/eval'd. Preferred parser is the vendored jq (selected by arch);
# a busybox-awk mini-parser is the guaranteed fallback for the controlled FLAT
# profile schema {"version":1,"name":"..","settings":{"k":"v",...}}.

# _jq_bin — resolve a usable jq: VC_JQ_BIN override, then the vendored arch
# binary, then jq on PATH. Prints the path; non-zero if none is usable.
_jq_bin() {
	if [ -n "${VC_JQ_BIN:-}" ] && [ -x "${VC_JQ_BIN}" ]; then
		printf '%s' "${VC_JQ_BIN}"
		return 0
	fi
	case $(uname -m 2>/dev/null || printf 'unknown') in
		aarch64|arm64) _jqb="${VC_VENDORDIR}/jq-aarch64" ;;
		arm*|armv7*|armv8l) _jqb="${VC_VENDORDIR}/jq-arm" ;;
		*) _jqb="${VC_VENDORDIR}/jq-aarch64" ;;
	esac
	if [ -x "${_jqb}" ]; then
		printf '%s' "${_jqb}"
		return 0
	fi
	if command -v jq >/dev/null 2>&1; then
		printf 'jq'
		return 0
	fi
	return 1
}

# json_wellformed — read a JSON document on stdin; return 0 iff it is valid
# JSON. Uses jq when available (strict); otherwise defers to the awk parser
# (which is itself strict for the flat schema), so this always returns 0 with
# no jq and the awk parser does the real gating.
json_wellformed() {
	_jw=$(_jq_bin 2>/dev/null) || return 0
	printf '%s' "$1" | "${_jw}" -e . >/dev/null 2>&1
}

# json_flat_parse — read the flat profile/automation JSON on stdin and emit
# strict tab-separated records on stdout:
#     version\t<value>
#     name\t<value>
#     setting\t<key>\t<value>
# Returns non-zero on any malformed input, unknown top-level key, or a
# setting key/value containing a control character (fail closed). No eval,
# no source — pure lexical scan.
json_flat_parse() {
	awk '
		{ doc = doc $0 "\n" }
		END {
			s = doc; len = length(s); pos = 1; perr = 0
			parse_top()
			skipws()
			if (perr || pos <= len) { exit 1 }
		}
		function skipws(   c) {
			while (pos <= len) {
				c = substr(s, pos, 1)
				if (c == " " || c == "\t" || c == "\n" || c == "\r") pos++
				else break
			}
		}
		function pstr(   out, ch, e) {
			if (substr(s, pos, 1) != "\"") { perr = 1; return "" }
			pos++
			out = ""
			while (pos <= len) {
				ch = substr(s, pos, 1); pos++
				if (ch == "\\") {
					e = substr(s, pos, 1); pos++
					if (e == "n") out = out "\n"
					else if (e == "t") out = out "\t"
					else if (e == "r") out = out "\r"
					else if (e == "b") out = out "\b"
					else if (e == "f") out = out "\f"
					else if (e == "/") out = out "/"
					else if (e == "\"") out = out "\""
					else if (e == "\\") out = out "\\"
					else if (e == "u") { out = out "?"; pos += 4 }
					else { perr = 1; return "" }
				} else if (ch == "\"") {
					return out
				} else {
					out = out ch
				}
			}
			perr = 1; return ""
		}
		function pnum(   start, ch) {
			start = pos
			while (pos <= len) {
				ch = substr(s, pos, 1)
				if (ch ~ /[-+0-9.eE]/) pos++
				else break
			}
			if (pos == start) { perr = 1; return "" }
			return substr(s, start, pos - start)
		}
		function pval(   ch) {
			skipws()
			ch = substr(s, pos, 1)
			if (ch == "\"") return pstr()
			if (ch ~ /[-0-9]/) return pnum()
			if (substr(s, pos, 4) == "true")  { pos += 4; return "true" }
			if (substr(s, pos, 5) == "false") { pos += 5; return "false" }
			if (substr(s, pos, 4) == "null")  { pos += 4; return "null" }
			perr = 1; return ""
		}
		function psettings(   k, v, ch) {
			skipws()
			if (substr(s, pos, 1) != "{") { perr = 1; return }
			pos++
			skipws()
			if (substr(s, pos, 1) == "}") { pos++; return }
			while (pos <= len) {
				skipws()
				k = pstr(); if (perr) return
				skipws()
				if (substr(s, pos, 1) != ":") { perr = 1; return }
				pos++
				v = pval(); if (perr) return
				if (k ~ /[\t\n\r]/ || v ~ /[\t\n\r]/) { perr = 1; return }
				printf "setting\t%s\t%s\n", k, v
				skipws()
				ch = substr(s, pos, 1)
				if (ch == ",") { pos++; continue }
				if (ch == "}") { pos++; return }
				perr = 1; return
			}
			perr = 1
		}
		function parse_top(   k, v, ch) {
			skipws()
			if (substr(s, pos, 1) != "{") { perr = 1; return }
			pos++
			skipws()
			if (substr(s, pos, 1) == "}") { pos++; return }
			while (pos <= len) {
				skipws()
				k = pstr(); if (perr) return
				skipws()
				if (substr(s, pos, 1) != ":") { perr = 1; return }
				pos++
				if (k == "settings") { psettings(); if (perr) return }
				else if (k == "version" || k == "name") {
					v = pval(); if (perr) return
					if (v ~ /[\t\n\r]/) { perr = 1; return }
					printf "%s\t%s\n", k, v
				} else { perr = 1; return }
				skipws()
				ch = substr(s, pos, 1)
				if (ch == ",") { pos++; continue }
				if (ch == "}") { pos++; return }
				perr = 1; return
			}
			perr = 1
		}
	'
}
