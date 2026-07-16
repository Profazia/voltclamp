#!/bin/sh
# Security Auditor Surface-2 harness: isolated writable fake-sysfs + VC_* env.
# Usage:  . security/harness.sh
ROOT=/home/profazia/Desktop/Projects/voltclamp
VCBIN="$ROOT/module/bin/vc"
FAKE_SRC="$ROOT/tests/fake-sysfs"

WORK=$(mktemp -d)
SYS="$WORK/sys"; DATA="$WORK/data"; STUB="$WORK/stub"
mkdir -p "$SYS" "$DATA" "$STUB"
cp -a "$FAKE_SRC/." "$SYS/"

cat > "$STUB/pm" <<'EOF'
#!/bin/sh
[ "$1 $2" = "list packages" ] && printf 'package:com.example.app\n'
exit 0
EOF
cat > "$STUB/am" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$STUB/dumpsys" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 0755 "$STUB/pm" "$STUB/am" "$STUB/dumpsys"

export VC_SYSFS_ROOT="$SYS"
export VC_DATADIR="$DATA"
export VC_MODDIR="$ROOT/module"
export VC_LIBDIR="$ROOT/module/bin/lib"
export VC_DOMAINDIR="$ROOT/module/bin/domains"
export PATH="$STUB:$PATH"
if command -v jq >/dev/null 2>&1; then export VC_JQ_BIN=$(command -v jq); fi

echo "WORK=$WORK  SYS=$SYS"

VC()  { echo "+ vc $*"; sh "$VCBIN" "$@"; echo " [rc=$?]"; }
CAT() { printf '   node %-68s = ' "$1"; cat "$SYS/$1" 2>/dev/null || echo "<absent/unreadable>"; }
PROBE() { rm -f "$DATA/state/caps.features" "$DATA/state/caps.json" 2>/dev/null; sh "$VCBIN" caps >/dev/null 2>&1 || true; }
