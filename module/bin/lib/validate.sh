# shellcheck shell=sh
# validate.sh — per-argument type validators (THREAT-MODEL §2.3, M4).
#
# Every validator returns 0 (valid) or non-zero (invalid). On invalid the caller
# MUST fail closed — emit json_err and perform ZERO writes. Validators NEVER
# write, NEVER eval, NEVER source. They are always called in a condition
# context (`if validate ...; then`) so `set -e` is suspended for their body.
#
# The dispatcher `validate <type> <value> [args...]` fans out to the concrete
# checks below. Clamp helpers (clamp_uint, snap_to_set) print the adjusted
# value on stdout; the caller decides snap-vs-reject.

# --- primitive matchers (pure sh, no subshells) -------------------------------

# _len_between <str> <min> <max> — length within [min,max].
_len_between() {
	[ "${#1}" -ge "$2" ] || return 1
	[ "${#1}" -le "$3" ] || return 1
	return 0
}

# _is_uint <value> — ^[0-9]{1,10}$ (rejects empty, non-digit, overflow-length).
_is_uint() {
	case $1 in
		''|*[!0-9]*) return 1 ;;
	esac
	_len_between "$1" 1 10
}

# --- §2.3 type validators -----------------------------------------------------

# enum: value must equal one member of the hardcoded set passed as args.
_v_enum() {
	_ve_val=$1
	shift
	for _ve_m in "$@"; do
		[ "$_ve_val" = "$_ve_m" ] && return 0
	done
	return 1
}

# enum-from-node: value must appear in the whitespace-split contents of a live
# node (e.g. governor ∈ scaling_available_governors). <node> is a logical id or
# path passed to read_node. Fail closed if the node can't be read.
_v_enum_from_node() {
	_vefn_val=$1
	_vefn_node=$2
	_vefn_list=$(read_node "$_vefn_node" 2>/dev/null) || return 1
	[ -n "$_vefn_list" ] || return 1
	for _vefn_m in $_vefn_list; do
		[ "$_vefn_val" = "$_vefn_m" ] && return 0
	done
	return 1
}

# uint-clamped: uint AND within [min,max]. Range comes from the caller (which
# discovered it from the node); this checks membership of the range only. Snap
# to a discrete set is a separate step (snap_to_set) done by the caller.
_v_uint_clamped() {
	_is_uint "$1" || return 1
	_is_uint "$2" || return 1
	_is_uint "$3" || return 1
	[ "$1" -ge "$2" ] || return 1
	[ "$1" -le "$3" ] || return 1
	return 0
}

# safe-name: ^[A-Za-z0-9_-]{1,32}$ used as a BASENAME only. The charset already
# excludes '/', '.', so traversal ('..', '/etc/x') cannot pass. The profiles-dir
# prefix check is enforced separately by the profile path builder.
_v_safe_name() {
	case $1 in
		''|*[!A-Za-z0-9_-]*) return 1 ;;
		.|..) return 1 ;;
	esac
	_len_between "$1" 1 32
}

# pkg-name: ^[A-Za-z0-9._]{1,128}$ AND present in the live installed-package
# list (VC_PM_BIN). Fail closed if pm is unavailable or the package is unknown.
_v_pkg_name() {
	case $1 in
		''|*[!A-Za-z0-9._]*) return 1 ;;
	esac
	_len_between "$1" 1 128 || return 1
	_vpn_list=$("${VC_PM_BIN}" list packages 2>/dev/null) || return 1
	printf '%s\n' "$_vpn_list" | grep -qxF "package:$1"
}

# wxh: ^[0-9]{3,5}x[0-9]{3,5}$ AND a member of the supported-mode allowlist
# passed as trailing args. Fail closed if no allowlist was supplied.
_v_wxh() {
	_vw_val=$1
	shift
	case $_vw_val in
		*x*x*|x*|*x) return 1 ;;
		*x*) : ;;
		*) return 1 ;;
	esac
	_vw_w=${_vw_val%x*}
	_vw_h=${_vw_val#*x}
	case $_vw_w in ''|*[!0-9]*) return 1 ;; esac
	case $_vw_h in ''|*[!0-9]*) return 1 ;; esac
	_len_between "$_vw_w" 3 5 || return 1
	_len_between "$_vw_h" 3 5 || return 1
	[ "$#" -gt 0 ] || return 1
	for _vw_m in "$@"; do
		[ "$_vw_val" = "$_vw_m" ] && return 0
	done
	return 1
}

# validate <type> <value> [args...] — the public entry point.
validate() {
	_vt=$1
	shift
	case $_vt in
		enum)
			_v_enum "$@"
			;;
		enum-from-node)
			_v_enum_from_node "$1" "$2"
			;;
		uint)
			_is_uint "$1"
			;;
		uint-clamped)
			_v_uint_clamped "$1" "$2" "$3"
			;;
		bool)
			case $1 in 0|1) return 0 ;; *) return 1 ;; esac
			;;
		safe-name)
			_v_safe_name "$1"
			;;
		pkg-name)
			_v_pkg_name "$1"
			;;
		wxh)
			_v_wxh "$@"
			;;
		*)
			return 1
			;;
	esac
}

# clamp_uint <value> <min> <max> — snap a uint into [min,max]. Assumes <value>
# is already a uint. Prints the clamped value.
clamp_uint() {
	_cu_v=$1
	if [ "$_cu_v" -lt "$2" ]; then
		_cu_v=$2
	fi
	if [ "$_cu_v" -gt "$3" ]; then
		_cu_v=$3
	fi
	printf '%s' "$_cu_v"
}

# snap_to_set <value> <space-separated-set> — print the numerically-nearest
# member of the set (ties resolve to the lower member). Non-zero if the set has
# no usable numeric members.
snap_to_set() {
	_ss_v=$1
	_ss_best=''
	_ss_bestd=''
	for _ss_c in $2; do
		case $_ss_c in ''|*[!0-9]*) continue ;; esac
		if [ "$_ss_c" -ge "$_ss_v" ]; then
			_ss_d=$((_ss_c - _ss_v))
		else
			_ss_d=$((_ss_v - _ss_c))
		fi
		if [ -z "$_ss_bestd" ] || [ "$_ss_d" -lt "$_ss_bestd" ]; then
			_ss_bestd=$_ss_d
			_ss_best=$_ss_c
		fi
	done
	[ -n "$_ss_best" ] || return 1
	printf '%s' "$_ss_best"
}
