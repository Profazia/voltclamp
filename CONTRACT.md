# CONTRACT.md — the seam every workstream builds against

**Status:** FROZEN structural contract. The VALIDATION SPEC section is finalized once the
CSO threat-model lands; its Critical/High controls are folded in before WS1 ships. Do not
invent an exec path, action name, param shape, or file location outside this document.
If you need something not here, raise it via `ask_peer` to the CTO — do not guess.

Module name/brand: **CONFIRMED — VoltClamp**. `$MODID` = `voltclamp`; `module.prop` id =
`voltclamp`; MODDIR = `/data/adb/modules/voltclamp`; escape file = `/sdcard/.voltclamp_safe`.
Read the value from `module.prop` where practical; the literal `voltclamp` is the confirmed id.

---

## 0. Glossary of ownership (exclusive subdirs)
| WS | Owner | Files |
|----|-------|-------|
| WS1 | Skeleton/Bridge/Dispatch | `module.prop`, `engine/dispatch.sh`, `engine/validate.sh`, `engine/lib/common.sh`, `webroot/js/platform.js`, `webroot/js/mock-ksu.js` |
| WS2 | Engine A | `engine/lib/cpu.sh`, `engine/lib/gpu.sh`, `engine/lib/charging.sh`, `engine/lib/thermal.sh` |
| WS3 | Engine B | `engine/lib/doze.sh`, `engine/lib/wakelock.sh`, `engine/lib/network.sh`, `engine/lib/screen.sh`, `engine/lib/bloat.sh` |
| WS4 | WebUI | `webroot/index.html`, `webroot/css/*`, `webroot/js/app*.js` (NOT platform.js/mock-ksu.js) |
| WS5 | Profiles/Scheduler/Boot | `engine/apply.sh`, `config/settings.json`, `config/profiles/*.json`, `service.sh`, `post-fs-data.sh` |
| WS6 | Install/Safety/Test | `customize.sh`, `uninstall.sh`, `engine/lib/snapshot.sh`, `test/*` |

No two engineers write the same file. Cross-file references go through this contract.

---

## 1. Exec protocol (WebUI → engine)

WebUI NEVER builds a shell string. It calls one dispatcher with a fixed action id and a
base64-encoded JSON args object:

```
sh $MODDIR/engine/dispatch.sh <ACTION_ID> <base64(JSON args)>
```

- `$MODDIR` is the module install dir, resolved by the engine itself (WS1), never passed by WebUI.
- `<base64(JSON args)>` is standard base64 of a compact JSON object. Decoding + parsing
  happens ONLY in the engine (WS1 `common.sh::decode_args`). WebUI passes DATA, not commands.
- Response on stdout is a single-line JSON envelope (see §2). Nothing else is written to stdout.
  Logs go to stderr / `$MODDIR/log/engine.log`.

### platform.js contract (WS1)
The browser/WebUI side gets exactly one function:
```js
// resolves to the envelope object (parsed), rejects only on bridge failure
exec(actionId, argsObject) -> Promise<{ok:boolean, code:number, data:any, error:string|null}>
```
`platform.js` internally:
- detects the bridge: KernelSU exposes `ksu.exec`; MMRL/Magisk exposes an equivalent
  (object name + signature confirmed via Researcher — normalize both here so callers never branch);
- base64-encodes `JSON.stringify(argsObject)`;
- invokes the native exec with `sh $MODDIR/engine/dispatch.sh <actionId> <b64>`;
- parses the stdout envelope and resolves it.

### mock-ksu.js contract (WS1)
Drop-in mock installed when no native bridge is present (plain browser). Same `exec()`
signature, returns envelopes from `webroot/js/fixtures/*.json` keyed by ACTION_ID so WS4
renders every panel with zero device. Mock MUST default `DRYRUN=1` semantics (never claims
a real write happened).

---

## 2. Response envelope (all actions, always)
```json
{ "ok": true, "code": 0, "data": { }, "error": null }
```
- `ok`: boolean — validation passed AND action succeeded (or dry-run succeeded).
- `code`: 0 success; non-zero = engine error class (see §6 error codes).
- `data`: action-specific payload (current value, applied value, probe result…).
- `error`: null on success, else a human-safe message (NO raw paths/PII, NO stack).
Helper `common.sh::reply <ok> <code> <data-json> <error>` emits this. Nobody hand-rolls JSON.

---

## 3. dispatch.sh (WS1) — the whitelist
Fixed `case` on ACTION_ID → handler function. Structure:
```sh
case "$ACTION_ID" in
  cpu.get_governors)      act_cpu_get_governors "$@" ;;
  cpu.set_governor)       act_cpu_set_governor "$@" ;;
  ...
  *) reply false 40 '{}' "unknown action" ; exit 0 ;;
esac
```
- Unknown ID → rejected (code 40), never executed.
- dispatch sources `engine/lib/common.sh` then the needed `engine/lib/<domain>.sh`.
- dispatch does NO business logic and NO string interpolation into a shell — it decodes,
  validates the id is in the whitelist, and dispatches.

---

## 4. Handler naming (WS2/WS3) — hard rule
Every action is a shell function:
```
act_<domain>_<action>   in   engine/lib/<domain>.sh
```
- Domains: `cpu gpu charging thermal doze wakelock network screen bloat profile`.
- Each handler: (1) reads args via `common.sh::arg <key>`; (2) validates EVERY arg with
  `common.sh` validators BEFORE any effect; (3) probes node existence, skip-with-clear-data
  if absent; (4) writes via `common.sh::write_node` (allowlist-guarded) — honoring `$DRYRUN`;
  (5) returns via `reply`. No handler calls `eval`, `sh -c "$var"`, or interpolates an
  unvalidated var into a path or command.

### ACTION_ID enum (v1 — freeze)
CPU (WS2): `cpu.get_governors` `cpu.set_governor` `cpu.get_freqs` `cpu.set_max_freq`
`cpu.set_min_freq` `cpu.get_cores` `cpu.set_core` `cpu.status`
GPU (WS2): `gpu.status` `gpu.set_max_freq` `gpu.set_min_freq` `gpu.set_governor`
CHARGING (WS2): `charging.status` `charging.set_limit` `charging.set_fastcharge` `charging.reset`
THERMAL (WS2): `thermal.status` `thermal.set_profile` `thermal.reset`
DOZE (WS3): `doze.status` `doze.set_aggressive` `doze.force_idle` `doze.reset`
WAKELOCK (WS3): `wakelock.list` `wakelock.block` `wakelock.unblock` `wakelock.status`
NETWORK (WS3): `network.status` `network.set_screenoff_data` `network.set_screenoff_radios` `network.reset`
SCREEN (WS3): `screen.status` `screen.set_refresh` `screen.set_resolution` `screen.set_brightness` `screen.reset`
BLOAT (WS3): `bloat.list` `bloat.disable` `bloat.enable` `bloat.status`
PROFILE (WS5): `profile.list` `profile.get_active` `profile.apply` `profile.save` `profile.schedule_get` `profile.schedule_set`
SYSTEM (WS1): `system.probe` (capability probe) `system.settings_get` `system.settings_set`

Params per action are documented inline by each owner in their `.sh` header comment, using the
validators in §5. Additions after freeze require a CTO `ask_peer` sign-off.

---

## 5. common.sh (WS1) — shared helpers everyone calls
```
decode_args <b64>                 # -> exports parsed args; rejects malformed (code 41)
arg <key> [default]               # -> value of a validated arg key
reply <ok> <code> <data-json> <error-str>   # -> emits §2 envelope, exit 0
validate_int_range <val> <min> <max>        # rejects (code 42) if non-numeric or OOB
validate_enum <val> <allowed-space-list>    # rejects (code 42) if not in list
validate_bool <val>                          # 0|1|true|false
node_exists <path>                # 0 if a whitelisted node exists & is writable
read_node <path>                  # allowlist-guarded read; empty+skip if absent
write_node <path> <value>         # ALLOWLIST-GUARDED write; honors $DRYRUN (logs, no-op)
dryrun                            # returns 0 if $DRYRUN set — handlers gate real effects on it
log <level> <msg>                 # -> $MODDIR/log/engine.log (stderr mirror)
```
### Path allowlist (WS1 owns the table; WS2/WS3 register their nodes with WS1 via ask_peer)
`write_node`/`read_node` consult a canonical allowlist of sysfs paths. A path NOT on the
allowlist is refused (code 43) even if an action asks for it. WebUI can never supply a path;
handlers pass only ids/values, and the domain lib maps id→canonical path from a table it owns,
which WS1 aggregates into the allowlist. Candidate paths come from Researcher; probe-and-skip
missing ones. **This is the primary anti-arbitrary-write control.**

---

## 6. Error codes
`0` ok · `40` unknown action · `41` malformed args · `42` invalid/out-of-range param ·
`43` path not on allowlist · `44` node absent on this device (skipped, ok may still be true) ·
`45` write failed · `46` snapshot/revert failure · `50` not root / no bridge ·
`60` extreme action without confirm flag.

---

## 7. Persistence — single source of truth (WS5)
`config/settings.json`:
```json
{ "version": 1, "activeProfile": "balanced", "extremeConfirmed": false,
  "schedule": { "enabled": false, "rules": [] },
  "overrides": {  } }
```
`config/profiles/<id>.json` (ids: `balanced`, `battery`, `extreme`, plus user `custom_*`):
```json
{ "id": "battery", "label": "Battery", "extreme": false,
  "actions": [ { "id": "cpu.set_governor", "args": { "governor": "powersave" } }, ... ] }
```
- Engine (WS5 `apply.sh`) reads a profile and executes each `actions[]` entry THROUGH
  dispatch by ACTION_ID (DRY — never re-implements an action).
- Only the engine reads/writes these files. WebUI reads via `system.settings_get`,
  `profile.list` etc., writes via `profile.save`/`system.settings_set`.

---

## 8. Boot + scheduling (WS5)
- `post-fs-data.sh`: apply only nodes that MUST be set early (charging/thermal). Idempotent.
- `service.sh` (late_start): `apply.sh --profile "$(active profile)"`; then start the
  scheduler daemon IF `schedule.enabled`.
- Scheduler = self-managed loop daemon (pattern confirmed with Researcher). **Cut-line:**
  if portability is hairy, ship on-demand (`profile.apply`) + boot-apply and disable the
  scheduler cleanly (feature flag off, no dead code path). Never let it block release.

---

## 9. Safety invariants (validation spec — CSO Critical/High folds in here)
1. WebUI sends ACTION_ID + structured params ONLY. No shell strings cross the seam.
2. dispatch.sh fixed whitelist; unknown id rejected (code 40).
3. Every param validated at the boundary before ANY effect (§5 validators).
4. No `eval`, no `sh -c "$var"`, no unquoted expansion into a command or path.
5. All sysfs writes go through `write_node` and the path allowlist (code 43 otherwise).
6. **Snapshot before apply, proven revert.** WS6 `snapshot.sh`: before an action writes a
   node, capture its current value keyed by action+node into `config/snapshots/`. `revert`
   restores it. Safety gate REQUIRES a proven round-trip: apply(dry-run)→snapshot captured→
   revert restores original. A paper-only revert fails the gate.
7. `$DRYRUN` honored everywhere `write_node` is used — dry-run emits the exact intended
   command/target and performs NO write.
8. Extreme actions require `extremeConfirmed:true` + per-call `confirm:1` arg, else code 60.
   WebUI shows a hard warning gate AND the user-facing liability disclaimer (wording:
   "verified for structure/safety, NOT field-tested on your device; hardware writes can
   degrade battery or cause instability; you accept the risk").

### 9a. CSO VALIDATION SPEC (Critical/High — mandatory, mapped to owner)

**THE keystone control (applies to WS5 + WS1 + WS6):** the SAME engine validator that guards
a live WebUI action MUST re-validate every persisted value **on read at boot**, before applying.
The boot scripts re-apply stored settings as root every boot with no client involved — that is
a second, unguarded entry into the same root-write engine. One validator, enforced at BOTH the
live-action boundary AND on-read at boot. `apply.sh` (WS5) and boot scripts route every value
through `validate.sh`/`common.sh` validators; a value that fails validation is skipped + logged,
never applied.

| ID | Threat | Control | Owner |
|----|--------|---------|-------|
| C1 | Command injection via any param | Fixed `case` dispatch; params via argv/quoted/`printf %q` ONLY; never concatenated into `sh -c`; no `eval`, no `source` of untrusted data | WS1 (dispatch/common) + WS2/WS3 (handlers) |
| C2 | Persisted-setting injection / self-triggering bootloop | Re-validate persisted values on boot read before apply; settings stored root-only `0600` under `/data/adb/modules/<id>/` (NEVER `/sdcard`); apply risky writes only AFTER `sys.boot_completed`; a setting is "confirmed" only after one clean boot (`extremeConfirmed`/pending-commit flag in settings.json) | WS5 (apply/boot) + WS1 (validator) |
| C3 | No bootloop escape | Boot watchdog + Magisk skip/disable file honored; user-plantable escape file `/sdcard/.<modid>_safe` neuters ALL risky writes next boot; MUST be tested by persisting a bad extreme value + simulating the boot path | WS5 (boot) + WS6 (test) |
| C4 | Local priv-esc via writable module files/config | All scripts + `dispatch.sh` + config root-owned & non-world-writable (scripts `0755`/`0700`, config `0600`); `customize.sh` sets + verifies perms on install; engine REFUSES to run/read if perms are loose | WS6 (install/perms) + WS1 (refuse-on-loose-perms check in common.sh) |
| C5 | Path traversal / arbitrary sysfs write | WebUI never names a path; engine maps ACTION_ID→hardcoded node via domain table; if a param ever parameterizes a path: `realpath` + reject symlinks & `..` + must resolve INSIDE the canonical writable-node allowlist (code 43) | WS1 (allowlist+guard) + WS2/WS3 (id→path tables) |
| C6 | Hardware damage from unbounded writes | Per-node HARD bounds in engine (charge-current ceiling, voltage cap, min online cores ≥1, thermal floor); write sequence = probe(exists/writable) → read-current → bounds-clamp → write → **read-back verify** → auto-revert on mismatch (code 45/46). Hard-bound clamp + read-back verify are DISTINCT steps beyond snapshot/revert | WS2/WS3 (bounds+readback) + WS6 (snapshot/revert) |
| C7 | Disabling safe-critical packages | Server-side deny-list refused regardless of request: `systemui`, phone/telephony, `settings`, `keyguard`, `packageinstaller`, launcher, the root-manager package. Package name must match `^[A-Za-z0-9._]+# CONTRACT.md — the seam every workstream builds against

**Status:** FROZEN structural contract. The VALIDATION SPEC section is finalized once the
CSO threat-model lands; its Critical/High controls are folded in before WS1 ships. Do not
invent an exec path, action name, param shape, or file location outside this document.
If you need something not here, raise it via `ask_peer` to the CTO — do not guess.

Module name/brand: pending Designer (referred to as `$MODID` below — use the value in
`module.prop`, never hardcode a literal elsewhere).

---

## 0. Glossary of ownership (exclusive subdirs)
| WS | Owner | Files |
|----|-------|-------|
| WS1 | Skeleton/Bridge/Dispatch | `module.prop`, `engine/dispatch.sh`, `engine/validate.sh`, `engine/lib/common.sh`, `webroot/js/platform.js`, `webroot/js/mock-ksu.js` |
| WS2 | Engine A | `engine/lib/cpu.sh`, `engine/lib/gpu.sh`, `engine/lib/charging.sh`, `engine/lib/thermal.sh` |
| WS3 | Engine B | `engine/lib/doze.sh`, `engine/lib/wakelock.sh`, `engine/lib/network.sh`, `engine/lib/screen.sh`, `engine/lib/bloat.sh` |
| WS4 | WebUI | `webroot/index.html`, `webroot/css/*`, `webroot/js/app*.js` (NOT platform.js/mock-ksu.js) |
| WS5 | Profiles/Scheduler/Boot | `engine/apply.sh`, `config/settings.json`, `config/profiles/*.json`, `service.sh`, `post-fs-data.sh` |
| WS6 | Install/Safety/Test | `customize.sh`, `uninstall.sh`, `engine/lib/snapshot.sh`, `test/*` |

No two engineers write the same file. Cross-file references go through this contract.

---

## 1. Exec protocol (WebUI → engine)

WebUI NEVER builds a shell string. It calls one dispatcher with a fixed action id and a
base64-encoded JSON args object:

```
sh $MODDIR/engine/dispatch.sh <ACTION_ID> <base64(JSON args)>
```

- `$MODDIR` is the module install dir, resolved by the engine itself (WS1), never passed by WebUI.
- `<base64(JSON args)>` is standard base64 of a compact JSON object. Decoding + parsing
  happens ONLY in the engine (WS1 `common.sh::decode_args`). WebUI passes DATA, not commands.
- Response on stdout is a single-line JSON envelope (see §2). Nothing else is written to stdout.
  Logs go to stderr / `$MODDIR/log/engine.log`.

### platform.js contract (WS1)
The browser/WebUI side gets exactly one function:
```js
// resolves to the envelope object (parsed), rejects only on bridge failure
exec(actionId, argsObject) -> Promise<{ok:boolean, code:number, data:any, error:string|null}>
```
`platform.js` internally:
- detects the bridge: KernelSU exposes `ksu.exec`; MMRL/Magisk exposes an equivalent
  (object name + signature confirmed via Researcher — normalize both here so callers never branch);
- base64-encodes `JSON.stringify(argsObject)`;
- invokes the native exec with `sh $MODDIR/engine/dispatch.sh <actionId> <b64>`;
- parses the stdout envelope and resolves it.

### mock-ksu.js contract (WS1)
Drop-in mock installed when no native bridge is present (plain browser). Same `exec()`
signature, returns envelopes from `webroot/js/fixtures/*.json` keyed by ACTION_ID so WS4
renders every panel with zero device. Mock MUST default `DRYRUN=1` semantics (never claims
a real write happened).

---

## 2. Response envelope (all actions, always)
```json
{ "ok": true, "code": 0, "data": { }, "error": null }
```
- `ok`: boolean — validation passed AND action succeeded (or dry-run succeeded).
- `code`: 0 success; non-zero = engine error class (see §6 error codes).
- `data`: action-specific payload (current value, applied value, probe result…).
- `error`: null on success, else a human-safe message (NO raw paths/PII, NO stack).
Helper `common.sh::reply <ok> <code> <data-json> <error>` emits this. Nobody hand-rolls JSON.

---

## 3. dispatch.sh (WS1) — the whitelist
Fixed `case` on ACTION_ID → handler function. Structure:
```sh
case "$ACTION_ID" in
  cpu.get_governors)      act_cpu_get_governors "$@" ;;
  cpu.set_governor)       act_cpu_set_governor "$@" ;;
  ...
  *) reply false 40 '{}' "unknown action" ; exit 0 ;;
esac
```
- Unknown ID → rejected (code 40), never executed.
- dispatch sources `engine/lib/common.sh` then the needed `engine/lib/<domain>.sh`.
- dispatch does NO business logic and NO string interpolation into a shell — it decodes,
  validates the id is in the whitelist, and dispatches.

---

## 4. Handler naming (WS2/WS3) — hard rule
Every action is a shell function:
```
act_<domain>_<action>   in   engine/lib/<domain>.sh
```
- Domains: `cpu gpu charging thermal doze wakelock network screen bloat profile`.
- Each handler: (1) reads args via `common.sh::arg <key>`; (2) validates EVERY arg with
  `common.sh` validators BEFORE any effect; (3) probes node existence, skip-with-clear-data
  if absent; (4) writes via `common.sh::write_node` (allowlist-guarded) — honoring `$DRYRUN`;
  (5) returns via `reply`. No handler calls `eval`, `sh -c "$var"`, or interpolates an
  unvalidated var into a path or command.

### ACTION_ID enum (v1 — freeze)
CPU (WS2): `cpu.get_governors` `cpu.set_governor` `cpu.get_freqs` `cpu.set_max_freq`
`cpu.set_min_freq` `cpu.get_cores` `cpu.set_core` `cpu.status`
GPU (WS2): `gpu.status` `gpu.set_max_freq` `gpu.set_min_freq` `gpu.set_governor`
CHARGING (WS2): `charging.status` `charging.set_limit` `charging.set_fastcharge` `charging.reset`
THERMAL (WS2): `thermal.status` `thermal.set_profile` `thermal.reset`
DOZE (WS3): `doze.status` `doze.set_aggressive` `doze.force_idle` `doze.reset`
WAKELOCK (WS3): `wakelock.list` `wakelock.block` `wakelock.unblock` `wakelock.status`
NETWORK (WS3): `network.status` `network.set_screenoff_data` `network.set_screenoff_radios` `network.reset`
SCREEN (WS3): `screen.status` `screen.set_refresh` `screen.set_resolution` `screen.set_brightness` `screen.reset`
BLOAT (WS3): `bloat.list` `bloat.disable` `bloat.enable` `bloat.status`
PROFILE (WS5): `profile.list` `profile.get_active` `profile.apply` `profile.save` `profile.schedule_get` `profile.schedule_set`
SYSTEM (WS1): `system.probe` (capability probe) `system.settings_get` `system.settings_set`

Params per action are documented inline by each owner in their `.sh` header comment, using the
validators in §5. Additions after freeze require a CTO `ask_peer` sign-off.

---

## 5. common.sh (WS1) — shared helpers everyone calls
```
decode_args <b64>                 # -> exports parsed args; rejects malformed (code 41)
arg <key> [default]               # -> value of a validated arg key
reply <ok> <code> <data-json> <error-str>   # -> emits §2 envelope, exit 0
validate_int_range <val> <min> <max>        # rejects (code 42) if non-numeric or OOB
validate_enum <val> <allowed-space-list>    # rejects (code 42) if not in list
validate_bool <val>                          # 0|1|true|false
node_exists <path>                # 0 if a whitelisted node exists & is writable
read_node <path>                  # allowlist-guarded read; empty+skip if absent
write_node <path> <value>         # ALLOWLIST-GUARDED write; honors $DRYRUN (logs, no-op)
dryrun                            # returns 0 if $DRYRUN set — handlers gate real effects on it
log <level> <msg>                 # -> $MODDIR/log/engine.log (stderr mirror)
```
### Path allowlist (WS1 owns the table; WS2/WS3 register their nodes with WS1 via ask_peer)
`write_node`/`read_node` consult a canonical allowlist of sysfs paths. A path NOT on the
allowlist is refused (code 43) even if an action asks for it. WebUI can never supply a path;
handlers pass only ids/values, and the domain lib maps id→canonical path from a table it owns,
which WS1 aggregates into the allowlist. Candidate paths come from Researcher; probe-and-skip
missing ones. **This is the primary anti-arbitrary-write control.**

---

## 6. Error codes
`0` ok · `40` unknown action · `41` malformed args · `42` invalid/out-of-range param ·
`43` path not on allowlist · `44` node absent on this device (skipped, ok may still be true) ·
`45` write failed · `46` snapshot/revert failure · `50` not root / no bridge ·
`60` extreme action without confirm flag.

---

## 7. Persistence — single source of truth (WS5)
`config/settings.json`:
```json
{ "version": 1, "activeProfile": "balanced", "extremeConfirmed": false,
  "schedule": { "enabled": false, "rules": [] },
  "overrides": {  } }
```
`config/profiles/<id>.json` (ids: `balanced`, `battery`, `extreme`, plus user `custom_*`):
```json
{ "id": "battery", "label": "Battery", "extreme": false,
  "actions": [ { "id": "cpu.set_governor", "args": { "governor": "powersave" } }, ... ] }
```
- Engine (WS5 `apply.sh`) reads a profile and executes each `actions[]` entry THROUGH
  dispatch by ACTION_ID (DRY — never re-implements an action).
- Only the engine reads/writes these files. WebUI reads via `system.settings_get`,
  `profile.list` etc., writes via `profile.save`/`system.settings_set`.

---

## 8. Boot + scheduling (WS5)
- `post-fs-data.sh`: apply only nodes that MUST be set early (charging/thermal). Idempotent.
- `service.sh` (late_start): `apply.sh --profile "$(active profile)"`; then start the
  scheduler daemon IF `schedule.enabled`.
- Scheduler = self-managed loop daemon (pattern confirmed with Researcher). **Cut-line:**
  if portability is hairy, ship on-demand (`profile.apply`) + boot-apply and disable the
  scheduler cleanly (feature flag off, no dead code path). Never let it block release.

---

## 9. Safety invariants (validation spec — CSO Critical/High folds in here)
1. WebUI sends ACTION_ID + structured params ONLY. No shell strings cross the seam.
2. dispatch.sh fixed whitelist; unknown id rejected (code 40).
3. Every param validated at the boundary before ANY effect (§5 validators).
4. No `eval`, no `sh -c "$var"`, no unquoted expansion into a command or path.
5. All sysfs writes go through `write_node` and the path allowlist (code 43 otherwise).
6. **Snapshot before apply, proven revert.** WS6 `snapshot.sh`: before an action writes a
   node, capture its current value keyed by action+node into `config/snapshots/`. `revert`
   restores it. Safety gate REQUIRES a proven round-trip: apply(dry-run)→snapshot captured→
   revert restores original. A paper-only revert fails the gate.
7. `$DRYRUN` honored everywhere `write_node` is used — dry-run emits the exact intended
   command/target and performs NO write.
8. Extreme actions require `extremeConfirmed:true` + per-call `confirm:1` arg, else code 60.
   WebUI shows a hard warning gate AND the user-facing liability disclaimer (wording:
   "verified for structure/safety, NOT field-tested on your device; hardware writes can
   degrade battery or cause instability; you accept the risk").

 and bounded length | WS3 (bloat.sh) |

Secondary hardening (do it): install-time file-permission/ownership check (C4) so a loose-perm
script can't be hijacked for LPE — verified in `customize.sh` and re-checked by the engine before
it sources anything.

Add to §6 error codes usage: code 45 = write failed / read-back mismatch; code 46 = snapshot or
revert failure; code 60 = extreme without confirm. Boot-path skips log at WARN and continue.

---

## 10. Verification gates (WS6 harness + Reviewer)
1. `shellcheck` clean on EVERY `.sh` (hard gate).
2. WS4 renders every panel + dark mode in a plain browser against `mock-ksu.js`.
3. Every ACTION_ID: dispatch→validate→dry-run emits correct command/target, zero device.
4. Hostile-param injection suite: path traversal, `; rm -rf`, `$()`, backticks, OOB numbers,
   unknown enum — every one rejected with the right code.
5. Revert round-trip proven (§9.6).
