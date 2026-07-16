# shellcheck shell=sh
# core.sh — VoltClamp shell hardening + environment contract (CONTRACTS §1).
#
# Sourced FIRST by bin/vc, before every other lib. It establishes the hardened
# execution environment mandated by THREAT-MODEL M3/B1 and defines the VC_*
# path contract that every component (BE_1/BE_2/BE_3) honours. It contains NO
# top-level I/O — sourcing it is side-effect-free except for setting shell
# options and environment defaults.

# --- Shell hardening (M3 / B1) ------------------------------------------------
# -e: abort on any unchecked error. -u: unset variable is an error.
# -f: disable pathname globbing so an input token can never expand to files.
set -euf
# Reset word-splitting to the shell default (space, tab, newline). Parsers that
# need a narrower IFS set it locally and restore it.
unset IFS
# Deterministic collation/formatting regardless of the caller's locale.
LC_ALL=C
export LC_ALL
# New files (profiles, state, audit log) are owner-only (S2/S5).
umask 077

# --- Environment contract (CONTRACTS §1) --------------------------------------
# Every path is built from these so the fake-sysfs test harness can drive it.
: "${VC_SYSFS_ROOT:=/sys}"
: "${VC_DATADIR:=/data/adb/voltclamp}"
: "${VC_MODDIR:=/data/adb/modules/voltclamp}"
: "${VC_SETTINGS_BIN:=settings}"
: "${VC_PM_BIN:=pm}"
: "${VC_AM_BIN:=am}"
: "${VC_DUMPSYS_BIN:=dumpsys}"
export VC_SYSFS_ROOT VC_DATADIR VC_MODDIR VC_SETTINGS_BIN VC_PM_BIN VC_AM_BIN VC_DUMPSYS_BIN

# --- Derived locations --------------------------------------------------------
# VC_BINDIR/VC_LIBDIR/VC_DOMAINDIR/VC_VENDORDIR are set by `vc` from its own
# script path before this file is sourced; fall back to the installed layout so
# a directly-sourced lib still resolves.
: "${VC_BINDIR:=${VC_MODDIR}/bin}"
: "${VC_LIBDIR:=${VC_BINDIR}/lib}"
: "${VC_DOMAINDIR:=${VC_BINDIR}/domains}"
: "${VC_VENDORDIR:=${VC_BINDIR}/vendor}"
VC_STATEDIR="${VC_DATADIR}/state"
VC_PROFILEDIR="${VC_DATADIR}/profiles"
export VC_BINDIR VC_LIBDIR VC_DOMAINDIR VC_VENDORDIR VC_STATEDIR VC_PROFILEDIR

# vc_ensure_datadir: create the module data tree with owner-only perms. Safe to
# call repeatedly; never fatal (a read-only /data must not crash a read path).
vc_ensure_datadir() {
	mkdir -p "${VC_STATEDIR}" "${VC_PROFILEDIR}" 2>/dev/null || return 0
	chmod 700 "${VC_DATADIR}" "${VC_STATEDIR}" "${VC_PROFILEDIR}" 2>/dev/null || true
	return 0
}

# vc_disabled: true (0) if a boot-survivable kill switch is present (§6/M14).
# Checked FIRST by every write/boot path so a wedged device can be recovered by
# dropping a flag file.
vc_disabled() {
	[ -f "${VC_MODDIR}/disable" ] && return 0
	[ -f "${VC_DATADIR}/DISABLE" ] && return 0
	return 1
}
