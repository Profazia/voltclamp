# shellcheck shell=sh
# log.sh — size-capped local audit log (S1/S2).
#
# Every write (`set`, `apply-*`, `panic-reset`) and every notable non-write
# event is appended to $VC_STATEDIR/audit.log for repudiation defence and
# post-incident forensics. The file is owner-only (umask 077) and never leaves
# the device. Logging is best-effort: a read-only /data must never crash a
# command, so failures here are swallowed.

VC_AUDIT_MAX_BYTES=262144
VC_AUDIT_KEEP_LINES=1500

_log_now() {
	date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || printf 'unknown-time'
}

_log_cap() {
	_lc_file=$1
	[ -f "${_lc_file}" ] || return 0
	_lc_size=$(wc -c <"${_lc_file}" 2>/dev/null || printf '0')
	case ${_lc_size} in
		''|*[!0-9]*) return 0 ;;
	esac
	if [ "${_lc_size}" -gt "${VC_AUDIT_MAX_BYTES}" ]; then
		if tail -n "${VC_AUDIT_KEEP_LINES}" "${_lc_file}" >"${_lc_file}.tmp" 2>/dev/null; then
			mv -f "${_lc_file}.tmp" "${_lc_file}" 2>/dev/null || rm -f "${_lc_file}.tmp" 2>/dev/null || true
		fi
	fi
	return 0
}

_log_append() {
	vc_ensure_datadir
	_la_file="${VC_STATEDIR}/audit.log"
	printf '%s\n' "$1" >>"${_la_file}" 2>/dev/null || return 0
	_log_cap "${_la_file}"
	return 0
}

# log_write <key> <old> <new> — record a state-changing write (old -> new).
log_write() {
	_log_append "$(_log_now)	WRITE	${1-}	${2-}	->	${3-}"
	return 0
}

# log_event <event> <detail> — record a non-write event (panic-reset,
# apply-boot, boot-fail, watchdog restore, ...).
log_event() {
	_log_append "$(_log_now)	EVENT	${1-}	${2-}"
	return 0
}
