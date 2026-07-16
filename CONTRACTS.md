# VoltClamp — Frozen Build Contracts (M0)

**Status: FROZEN.** These signatures are locked before fan-out. Any change goes
through the CTO, never a peer edit. BE_2/BE_3/FE_2 code against what BE_1/FE_1 own
here. When a detail is unclear, `ask_peer` the owner — do not guess across a seam.

Authoritative specs this file references (implement VERBATIM):
- `security/THREAT-MODEL.md` — the 14 MUSTs (M1–M14), §2.3 validators, §2.4/§2.5
  subcommand + key surface, §3 safety invariants. This is the audit checklist.
- `design/voltclamp/tokens.css` — the theme contract (semantic tokens only).

--------------------------------------------------------------------------------
## 1. Environment override contract (testability — honoured EVERYWHERE)

| Env var | Default | Meaning |
|---|---|---|
| `VC_SYSFS_ROOT` | `/sys` | Root of the sysfs tree. Tests set this to `tests/fake-sysfs`. Every node path is built as `${VC_SYSFS_ROOT}/...`. NEVER hardcode `/sys`. |
| `VC_DATADIR` | `/data/adb/voltclamp` | Module data dir: profiles/, state/, audit.log, stock-defaults.json. Tests point this at a tmp dir. |
| `VC_MODDIR` | `/data/adb/modules/voltclamp` | Installed module dir (bin/, webroot/, disable flag). |
| `VC_SETTINGS_BIN` | `settings` | Android `settings` binary (MIUI/HyperOS writes). Tests stub it. |
| `VC_PM_BIN` / `VC_AM_BIN` / `VC_DUMPSYS_BIN` | `pm`/`am`/`dumpsys` | Android tools for app/drain. Tests stub with fakes on PATH. |

All I/O to sysfs / android tools MUST go through these overrides so the fake-sysfs
harness can drive every path.

--------------------------------------------------------------------------------
## 2. `lib/` API (BE_1 owns — BE_2/BE_3 consume; DO NOT reimplement)

Sourced helpers in `module/bin/lib/`. Signatures frozen:

```sh
# --- json.sh -------------------------------------------------------------
# Emit the standard success envelope. <json_data> is a raw JSON value/object.
json_ok <json_data>                 # prints {"ok":true,"data":<json_data>}; returns 0
# Emit the standard failure envelope AND exit non-zero with <errno>.
json_err <errno> <code> <message>   # prints {"ok":false,"errno":N,"error":"code","message":"..."}; exits N
# Build a JSON string value safely (escapes). Use for assembling data.
json_str <raw>                      # prints a quoted, escaped JSON string
json_kv <key> <json_value>          # prints "key":<json_value>  (caller wraps in {})

# --- validate.sh ---------------------------------------------------------
# Validate <value> against <type>. Returns 0 if valid, non-zero if not.
# On invalid, caller MUST json_err and perform ZERO writes (fail closed).
# Types (verbatim THREAT-MODEL §2.3): enum, enum-from-node, uint, uint-clamped,
# bool, safe-name, pkg-name, wxh.
validate <type> <value> [arg...]    # e.g. validate uint "$v"
                                    #      validate enum "$v" cpu gpu charge ...
                                    #      validate enum-from-node "$v" "<node_available_path>"
                                    #      validate safe-name "$name"
# Clamp helpers (return the clamped value on stdout):
clamp_uint <value> <min> <max>      # snaps into [min,max]; caller decides reject-vs-snap
snap_to_set <value> <space-sep-list># nearest member of an allowed set (e.g. freq bins)

# --- nodes.sh ------------------------------------------------------------
# THE single audited writer (M5). Canonicalises target, checks it against the
# hardcoded deny-by-default node-glob allowlist, rejects input-derived paths,
# then writes. Returns non-zero (no write) if path not allowlisted or unwritable.
write_node <logical_or_path> <value>
read_node <logical_or_path>         # prints node contents or non-zero if absent
node_resolve <logical>              # maps a logical node id -> concrete path under VC_SYSFS_ROOT (or empty)

# --- caps.sh -------------------------------------------------------------
# Feature/capability map. Probed once, cached in $VC_DATADIR/state/caps.json.
caps_has <feature>                  # returns 0 if the feature's node(s) exist & are usable
caps_probe                          # (re)builds the caps map; used by `vc caps` and install
caps_json                           # prints the full caps map JSON

# --- log.sh --------------------------------------------------------------
log_write <key> <old> <new>         # append timestamped audit line to $VC_DATADIR/state/audit.log (size-capped)
log_event <event> <detail>          # non-write audit events (panic-reset, apply-boot, boot-fail)

# --- core.sh -------------------------------------------------------------
# Shell hardening header sourced first by `vc`: set -euf; IFS reset;
# LC_ALL=C; umask 077. Defines VC_SYSFS_ROOT/VC_DATADIR/VC_MODDIR defaults.
```

**Domain handler convention (BE_2/BE_3):** each domain file exposes
`domain_get_<name>` (read → JSON fragment) and `domain_set_<name> <key> <value>`
(runs the full write pipeline a–f using the lib API). `vc` dispatch calls these.
Handlers NEVER call raw `echo > /sys/...` — always `write_node`.

--------------------------------------------------------------------------------
## 3. Standard JSON envelope (the UI↔shell seam)

Every `vc` invocation prints exactly one JSON object to stdout:
- Success: `{"ok":true,"data": <object|array|value>}`
- Failure: `{"ok":false,"errno":<int>,"error":"<machine_code>","message":"<human>"}`

`errno` is also the process exit code (0 on success). The UI keys off `ok`/`errno`
and NEVER parses human prose. Machine error codes (stable): `bad_subcommand`,
`bad_arity`, `bad_arg`, `out_of_range`, `unsupported`, `not_allowlisted`,
`parse_error`, `traversal`, `battery_fault`, `disabled`, `internal`.

--------------------------------------------------------------------------------
## 4. `vc` subcommand surface (VERBATIM from THREAT-MODEL §2.4/§2.5)

`get <domain>` · `set <key> <value>` · `apply-profile <name>` ·
`save-profile <name>` (JSON on **stdin**) · `delete-profile <name>` ·
`list-profiles` · `app <freeze|unfreeze|hibernate> <pkg>` ·
`wakelock <block|unblock> <name>` · `net <restrict|allow> <pkg>` ·
`doze <on|off>` · `telemetry` · `telemetry-stream` (1 Hz loop, read-only) ·
`drain` (read-only, per-app battery attribution) · `caps` · `panic-reset` ·
`apply-boot` (internal) · `--api` (prints `{"contract":1}`).

`set <key>` value-type map: see THREAT-MODEL §2.5. Owners:
- BE_2: `cpu.*`, `gpu.*`, `charge.*`, `thermal.*`
- BE_3: `screen.*`, `net`/`doze`, `app`, `wakelock`, MIUI/HyperOS keys, `drain`
- BE_1: dispatch, validators, `caps`, `telemetry*`, profiles, `--api`, `panic-reset` framework
  (BE_2 supplies the node-restore list panic-reset iterates).

--------------------------------------------------------------------------------
## 5. Bridge façade `vc.ts` (FE_1 owns — FE_2 consumes)

`web/src/bridge.ts` is the ONLY file importing `kernelsu`. It uses
`spawn("vc", argv[])` (NEVER `exec(string)`), pre-encodes every dynamic token
`^[A-Za-z0-9._:/-]{1,64}$` (hard-reject else), and exposes a mock bridge when no
host global is present (browser dev / Reviewer), reading `web/src/fixtures/*.json`.

`web/src/vc.ts` typed façade (parses the §3 envelope; throws typed error on `ok:false`):
```ts
vcGet<T>(domain: Domain): Promise<T>
vcSet(key: string, value: string): Promise<void>
vcApplyProfile(name: string): Promise<void>
vcSaveProfile(name: string, body: ProfileBody): Promise<void>   // body → stdin JSON
vcListProfiles(): Promise<string[]>
vcDeleteProfile(name: string): Promise<void>
vcApp(action: "freeze"|"unfreeze"|"hibernate", pkg: string): Promise<void>
vcWakelock(action: "block"|"unblock", name: string): Promise<void>
vcNet(action: "restrict"|"allow", pkg: string): Promise<void>
vcDoze(state: "on"|"off"): Promise<void>
vcPanicReset(): Promise<void>
getCaps(): Promise<Caps>
getDrain(): Promise<DrainEntry[]>
subscribeTelemetry(cb: (s: TelemetrySample) => void): () => void  // spawn stream, poll fallback
listPackages(type: "user"|"system"|"all"): Promise<string[]>
apiVersion(): Promise<number>   // must match expected; else UI degrades safely (S4)
```
Shared TS types (`Caps`, `TelemetrySample`, `DrainEntry`, `ProfileBody`, `Domain`)
live in `web/src/types.ts` (FE_1 owns). FE_2 imports; agree additions via ask_peer.

Fixtures shape (`web/src/fixtures/`): one JSON file per `vc get <domain>` / `caps` /
`telemetry` / `drain`, matching the §3 envelope's `data` payload. FE_1 seeds a
realistic caps + telemetry fixture so FE_2 can build the dashboard offline.

--------------------------------------------------------------------------------
## 6. Boot / daemon seam
- `service.sh` (BE_2) runs `vc apply-boot` then launches `vc-autod` (BE_3) in the
  background. Both check the disable flag FIRST and no-op if present.
- Disable flags (boot-survivable, checked before any write): `$VC_MODDIR/disable`
  and `$VC_DATADIR/DISABLE`.
- Staged-apply flag: `$VC_DATADIR/state/applying` — set before writes in apply-boot,
  cleared on success; if present at next boot → skip auto-apply, restore stock.
