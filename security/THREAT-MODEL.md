# VoltClamp — Design-Time Threat Model & Guardrail Spec (ADVISORY)

Author: CSO. Mode: Advisory (pre-build). No product code written.
Scope: KernelSU + Magisk(MMRL/WebUI-X) root module. On-device WebUI executes
shell **as root** via the `ksu.exec`/`spawn` bridge, dispatched through a `vc`
CLI that reads/writes kernel sysfs nodes (CPU freq, charging, thermal).

This document IS the audit checklist. After the build I resume in AUDIT mode and
attack every item below with a team of auditors. Build to this spec.

--------------------------------------------------------------------------------
## 0. WHY THIS IS NOT A NORMAL "WEB" THREAT MODEL

The usual web threat model (session theft, IDOR, SQLi) barely applies — there is
no server, no accounts, no network. The danger is inverted and far sharper:

- The "front end" runs **arbitrary privileged commands as UID 0** in kernel
  context. There is no privilege escalation to worry about — the app STARTS at
  maximum privilege. Every bug is therefore a root-level bug.
- The "database" is the **live kernel**. A bad write does not corrupt a row; it
  can **bootloop the device, thermally damage the SoC, or degrade/damage the
  battery** — physical, sometimes unrecoverable harm to the user's hardware.
- The realistic attackers are not just remote adversaries; the dominant risk
  classes are **(a) the module harming the device through its own bad/unclamped
  writes** (a safety failure, not a "hack"), and **(b) a hostile input reaching
  the root dispatch** — a malicious/tampered webroot, a crafted profile JSON, a
  malicious deep-link/page loaded into the WebUI, or a supply-chain-poisoned
  dependency baked into the bundle.

So this model weights **Safety (bricking/battery/thermal)** and **Injection into
the root dispatch** as the two co-equal Critical surfaces, then hardens the trust
boundary of the webroot itself.

--------------------------------------------------------------------------------
## 1. ASSETS, TRUST BOUNDARIES, THREAT ACTORS

### Assets worth protecting
- **Device integrity / bootability** — the ability to boot at all (anti-brick).
- **Battery health & user safety** — no overheating, no over-current, no cell
  damage, no fire risk.
- **SoC/thermal integrity** — no sustained unthrottled load causing damage.
- **Root itself** — `vc` is a permanently-root command-execution surface. Anything
  that can steer `vc` inherits root. This is the crown jewel.
- **Config/profile integrity** — the JSON that `apply-boot` re-applies on every
  boot without a user present.
- **User privacy** — telemetry (battery mA/temp/voltage), installed-package list,
  wakelock names. Local only, but must never be exfiltrated.

### Trust boundaries (data crossing untrusted → trusted/root)
1. **WebUI (untrusted) → `vc` argv/stdin (root).** THE primary boundary. Per the
   CTO's contract the authoritative gate is `vc` itself; the JS encode layer is
   defense-in-depth. Treat the entire webroot as attacker-controlled.
2. **Persisted profile JSON on disk → `vc apply-boot` (root, at boot, unattended).**
   A tampered file on disk crosses into root execution with no human in the loop.
3. **The webroot bundle itself → the WebView.** Anything the WebView loads
   (remote URL, CDN script, injected page) becomes UI that can drive boundary #1.
4. **`vc` → kernel sysfs nodes.** The write target must itself be constrained; a
   path chosen from input must never escape the node allowlist.
5. **Supply chain → shipped bundle.** Third-party JS/build deps become root-adjacent
   code the moment they ship inside a root module's webroot.

### Threat actors (realistic capability)
- **The module's own bad logic** — unclamped/wrong value written to a live node.
  Highest-probability harm. No attacker required.
- **Malicious/replaced webroot** — another root app, a malicious module, or a
  user tricked into overwriting `webroot/`. Can call the bridge freely.
- **Malicious content loaded into the WebView** — if the app EVER loads remote
  content or allows navigation, a remote page inherits the bridge.
- **Crafted profile / config file** — shared "optimised profile" from a forum,
  path-traversal name, or hand-edited JSON with out-of-range/typed-wrong values.
- **Compromised dependency** — a poisoned npm/build-time package that injects code
  into the bundle.

### STRIDE quick-walk of boundary #1 (WebUI → `vc`)
- **S**poofing: n/a (no accounts) — but a replaced webroot spoofs "the UI".
- **T**ampering: hostile argv/stdin → arbitrary sysfs write / command. → §2 injection.
- **R**epudiation: no audit trail of destructive writes. → require audit log.
- **I**nfo disclosure: telemetry/package list read by rogue UI. → local-only, CSP.
- **D**enial of service: brick / bootloop / thermal shutdown. → §3 clamps.
- **E**levation: none needed — already root. Every bug is max-severity by default.

--------------------------------------------------------------------------------
## HARD BLOCKERS — must be TRUE before this touches a real device
(These are ship-stoppers. If any is false at audit time, verdict = BLOCKED.)

- **B1 (Injection).** No UI-derived value ever reaches a shell metacharacter
  position. `vc` runs with `set -euf`, IFS reset, `LC_ALL=C`, no `eval`, no
  `source` of data, no unquoted expansions. The JS side MUST use `spawn(cmd, argv[])`
  (argv array), NOT `exec("string")`. Every dynamic value is a separate quoted argv
  token, allowlist-encoded (`^[A-Za-z0-9._:/-]+$`) before it leaves JS AND
  re-validated inside `vc`. Structured payloads go over **stdin as JSON**, parsed
  by a strict reader — never `source`d, never `eval`d.
- **B2 (Path confinement).** Every sysfs write goes through ONE audited
  `write_node()` that checks the resolved, canonicalised target against a
  hardcoded allowlist of node globs. No path component comes from raw input.
- **B3 (Capability-gate every write).** No write to any node that was not
  read-verified to exist AND whose value was clamped to that node's OWN
  min/max/enum discovered at runtime. NO hardcoded absolute frequencies, %s, or
  currents. Unknown/unsupported node ⇒ feature disabled, not "best guess".
- **B4 (Anti-brick invariants enforced in `vc`, not the UI).** The clamps in §3
  (never offline cpu0 / never offline all CPUs / freq ∈ available set / charge %
  within sane bounds / thermal floor) are enforced at the `vc` layer and CANNOT be
  overridden by any UI value or profile field.
- **B5 (Fully offline, self-contained webroot + strict CSP).** No network calls,
  no remote scripts, no CDN, no `eval`/inline handlers, `default-src 'self'`,
  navigation locked to the local webroot. A tampered/remote page must not be able
  to load and drive the bridge.
- **B6 (Fail-safe boot + recoverable rollback).** A corrupt/absent/invalid profile
  on boot MUST result in stock behaviour, never a bootloop. `apply-boot` must be
  crash-safe and time-bounded, and there must be a boot-survivable disable path
  (see §6). Panic-reset restores captured stock defaults.

--------------------------------------------------------------------------------
## 2. RISK #1 (CRITICAL) — COMMAND INJECTION INTO THE ROOT DISPATCH

**Threat:** any input that reaches `vc` and escapes the parser executes as root.
Because `ksu.exec(command)` runs a *single string through a root shell*
(space-split, metacharacters live), string-building is the trap. `spawn(cmd, args)`
passes an argv array and does not re-split the args — that is the mandated primitive.

### 2.1 The invocation shape (MUST)
- **JS side:** use `spawn("vc", ["set", "cpu.maxfreq", "1804800"])`. NEVER
  `exec("vc set cpu.maxfreq " + val)`. Never concatenate a value into a command
  string anywhere in the JS.
- **JS pre-encode (defense-in-depth):** every dynamic token must match
  `^[A-Za-z0-9._:/-]{1,64}$` before it is placed in the argv array; anything else
  → hard reject in the UI, do not call the bridge. Reject empty, reject > length cap.
- **Structured payloads:** `vc save-profile <name>` receives the profile BODY on
  **stdin as JSON**, never as argv, never as a file the UI names with a path.

### 2.2 The `vc` validation contract (authoritative gate — MUST)
`vc` is the real security boundary. It assumes its argv/stdin are hostile.

- Shell hardening header (every invocation):
  `set -euf; IFS=' \t\n'` reset to default then narrowed where parsing;
  `export LC_ALL=C`; `umask 077`; **no `eval`, no backticks/`$()` on input, no
  `source`/`.` of any data, all expansions quoted (`"$1"`), arrays not word-split.**
- **Dispatch:** `$1` (subcommand) matched against a hardcoded `case` allowlist.
  Unknown subcommand ⇒ exit non-zero, log, no side effects. No default that runs.
- **Arg count:** each subcommand checks exact arity before touching `$2+`.
- **Per-arg type validators** (below). Every arg validated BEFORE any read/write.
- **Order for every write subcommand (non-negotiable):**
  (a) subcommand allowlist → (b) per-arg type validation → (c) capability check
  (node exists) → (d) range/enum clamp to the node's OWN discovered limits →
  (e) `write_node()` to an allowlisted path → (f) append to audit log.
- **Fail closed:** any validation failure exits non-zero with a machine-readable
  error and performs ZERO writes. Never "clamp silently and proceed on a value you
  couldn't parse" — reject.

### 2.3 EXACT validation rules per arg TYPE (engineers implement verbatim)

| Type token | Rule | Reject if |
|---|---|---|
| `enum:<set>` | value must be `==` one member of a hardcoded set (domains, `on/off`, `freeze/unfreeze`) | not an exact member |
| `enum-from-node` | value must appear in the whitespace-split contents of the node's `*_available_*` file read at runtime (e.g. governor ∈ `scaling_available_governors`) | not present in the live available list |
| `uint` | `^[0-9]{1,10}$`, then numeric compare | non-digit, leading garbage, empty, overflow |
| `uint-clamped` | `uint`, then **must fall within [node_min, node_max] discovered from the node** (e.g. freq ∈ `scaling_available_frequencies`; % ∈ [floor,ceil]); snap to nearest ALLOWED value or reject — never write raw | outside the node's real range |
| `bool` | value ∈ {`0`,`1`} exactly | anything else |
| `safe-name` | `^[A-Za-z0-9_-]{1,32}$`, used as **basename only** — no `/`, no `.`, no `..`; resolved path must stay inside profiles dir (canonicalise + prefix-check) | contains separator/traversal, escapes dir, wrong length |
| `pkg-name` | `^[A-Za-z0-9._]{1,128}$` **and** must match an entry from the live installed-packages list | malformed or not an installed package |
| `wxh` | `^[0-9]{3,5}x[0-9]{3,5}$` **and** ∈ a hardcoded allowlist of the panel's supported modes | not a supported display mode |

### 2.4 Per-SUBCOMMAND contract (derived from CTO surface)

| Subcommand | Args & types | Notes |
|---|---|---|
| `get <domain>` | `enum:{cpu,gpu,charge,thermal,battery,screen,net,caps,profile,all}` | read-only, JSON out |
| `set <key> <value>` | `key ∈ hardcoded allowlist`; `value` type per key (below) | full write pipeline (a)–(f) |
| `apply-profile <name>` | `safe-name`; must resolve to existing file, basename only | re-validate every field via `set` validators before applying |
| `save-profile <name>` | `safe-name` + **JSON on stdin** | strict JSON parse (jq/mini-parser, never `source`); re-validate EVERY field; reject file if any field fails |
| `delete-profile <name>` | `safe-name` | |
| `list-profiles` | none | read-only |
| `app <freeze\|unfreeze\|hibernate> <pkg>` | `enum` + `pkg-name` | |
| `wakelock <block\|unblock> <name>` | `enum` + `enum-from-node` (detected wakelock list) | |
| `net <restrict\|allow> <pkg>` | `enum` + `pkg-name` | |
| `doze <on\|off>` | `enum` | |
| `telemetry` | none | read-only, ~1Hz hot path — no state change, keep it side-effect-free |
| `caps` | none | read-only capability probe |
| `panic-reset` | none | destructive-but-safe: restores captured stock defaults; MUST log |
| `apply-boot` | none | internal; boot path — must be fail-safe (§6) |
| `--api` | none | returns contract version so UI and `vc` can't drift |

### 2.5 `set <key>` → value-type map (the key allowlist)

| key | value type | clamp source |
|---|---|---|
| `cpu.maxfreq` / `cpu.minfreq` | `uint-clamped` | `policyN/scaling_available_frequencies` |
| `cpu.governor` | `enum-from-node` | `scaling_available_governors` |
| `cpu.online.<n>` | `bool` | **NEVER cpu0; NEVER last online CPU** (§3) |
| `gpu.maxfreq` | `uint-clamped` | GPU available-freq node |
| `gpu.governor` | `enum-from-node` | GPU available-governors node |
| `charge.limit` | `uint-clamped` | **hard floor 40%, hard ceil 100%** (§3) |
| `charge.bypass` | `bool` | guarded — see `input_suspend` warning §3 |
| `screen.refresh` | `uint-clamped` / `enum-from-node` | supported refresh modes |
| `screen.resolution` | `wxh` | panel mode allowlist |
| `screen.brightness` | `uint-clamped` | `[min_brightness, max_brightness]` |
| `thermal.profile` | `enum` | **cannot select "all-disabled"** past floor (§3) |

--------------------------------------------------------------------------------
## 3. RISK #2 (CRITICAL) — BRICKING / THERMAL / BATTERY SAFETY

**Threat:** a value that passes type-validation but is physically dangerous.
Type-correct ≠ safe. These invariants are enforced in `vc`/`write_node()` and are
NOT overridable by UI or profile. Confirmed against the Researcher's node facts.

### 3.1 CPU / cpufreq invariants (MUST)
- **Never offline cpu0.** `cpu0/online` is typically unwritable and is the boot
  CPU; refuse any `cpu.online.0 = 0`.
- **Never offline the last online CPU.** Before writing `cpuN/online=0`, count
  currently-online CPUs; refuse if it would drop the count below **1** (recommend a
  configurable floor ≥ 1, default keep ≥ 1 little core online). Offlining all CPUs
  = instant hang/hard-reboot.
- **Freq must be a member of `scaling_available_frequencies`** for that policy —
  snap to nearest listed kHz value or reject. Never write an arbitrary integer;
  per-SoC frequency bins differ.
- **Preserve min ≤ max:** reject/reorder writes so `scaling_min_freq` never exceeds
  `scaling_max_freq` (and vice-versa) — an inverted pair can wedge the governor.
- **Governor ∈ `scaling_available_governors`** (live list), else reject.
- Support both node layouts: `cpufreq/policyN/...` (GKI) and `cpuN/cpufreq/...`
  (older). Detect at runtime; never assume.

### 3.2 Charging / battery invariants (MUST)
- **Charge limit hard bounds:** clamp requested % to **[40, 100]**. A limit below
  ~40% is user-hostile and pointless; >100 is invalid. Reject outside; clamp inside.
- **Vendor node detection is mandatory** — the charge node is one of many
  (`charge_control_limit`, `charge_stop_threshold`, `charging_enabled`,
  `constant_charge_current_max` µA, `input_current_limit` µA,
  `qcom-battery/charge_stop_level`, …). Probe with `caps`; if none present, disable
  the charge feature entirely. Never write a Samsung node on a Qualcomm device.
- **`input_suspend` / `charging_enabled=0` / bypass is a GUARDED, EXPLICIT action.**
  `input_suspend=1` halts ALL input including USB and can drain the phone while
  plugged in. Guardrails: require an explicit user opt-in each time, auto-revert on
  a watchdog timer, never persist bypass=on into the boot profile silently, and
  surface a loud UI warning. Default OFF.
- **Current-limit nodes are in µA** — validate units; a value entered as mA written
  as µA (or vice-versa) is 1000× wrong. Clamp to a sane absolute ceiling AND to the
  node's own max.
- **Never write charge nodes when battery temp is already high or the pack reports
  a fault** — read `battery/temp`/health first; abort on fault/overheat.

### 3.3 Thermal invariants (MUST)
- **Enforce a thermal floor: NEVER disable ALL thermal zones.** Writing
  `disabled` to every `thermal_zoneN/mode`, or forcing every
  `cooling_deviceN/cur_state=0`, removes SoC/GPU throttling and risks hardware
  damage or emergency PMIC shutdown. `thermal.profile` may relax throttling within
  a bounded set of profiles, but must ALWAYS leave the critical/skin-safety zones
  enabled. There is no "fully disable thermal" option, period.
- **Do not kill `thermal-engine` / userspace thermal daemon by default.** The
  Researcher notes Qualcomm's `thermal-engine` re-enables zones; stopping it is
  high-risk and must not be a casual toggle. If offered at all, gate it like
  charge-bypass (explicit, watchdog auto-revert, off by default).
- **Watchdog:** while any relaxed thermal profile is active, `vc` (or the service)
  must poll `thermal_zoneN/temp` and auto-restore protective throttling if temp
  crosses a safety threshold. A relaxed profile must be self-limiting, not
  set-and-forget.
- **HyperOS/MIUI `settings put global thermal_profile` is a `settings` write, not a
  sysfs write** — validate as `enum` over the known 0–3 range; do not treat as free
  integer.

### 3.4 Capability detection (MUST — B3)
- `vc caps` probes every candidate node (`[ -f <path> ]` / readable) and produces
  the authoritative feature map. Every `set`/`apply` consults it. Missing node ⇒
  feature disabled and greyed out in the UI. Absolutely no hardcoded absolute
  values — all ranges are read from the device's own `*_available_*`/min/max nodes.

--------------------------------------------------------------------------------
## 4. RISK #3 (HIGH) — WEBROOT TRUST BOUNDARY (remote content / eval / CSP)

**Threat:** the WebView holds a root-capable bridge. Any code that runs in it runs
against root. A remote page, CDN script, or injected content = remote-ish RCE.

Mitigations (MUST):
- **Fully offline, self-contained bundle.** All HTML/CSS/JS/fonts/icons ship inside
  `webroot/`. Zero network requests at runtime — no CDN, no analytics, no font
  fetch, no update ping. (Audit will assert zero outbound connections.)
- **Strict CSP** meta + (where the host honours it) header:
  `default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:;
  connect-src 'none'; object-src 'none'; base-uri 'none'; frame-ancestors 'none';
  form-action 'none'`. **No `'unsafe-inline'`, no `'unsafe-eval'`.**
- **No `eval`, no `new Function`, no inline event handlers, no `innerHTML` with
  interpolated data.** Render via textContent/DOM APIs or an auto-escaping template.
  Any place that must inject markup is a finding until proven safe.
- **Lock navigation** to the local webroot; block `window.open`/external links/
  redirects. A page that can navigate away can load hostile content into the same
  bridge-holding context.
- **Bundle integrity:** ship a manifest of SHA-256 hashes of every webroot file;
  `vc caps`/service can verify on boot/launch and refuse (or warn loudly) if the
  webroot was modified. Rely on KernelSU's automatic webroot permissions/SELinux
  context — do not loosen them.
- **Dependency hygiene (Should→Must at ship):** pin every build/runtime dep, commit
  a lockfile, `npm audit`/`osv-scanner` clean at ship, prefer zero-runtime-dep or a
  tiny audited stack. Every KB of third-party JS in the webroot is root-adjacent.
- Treat the WebUI as **fully untrusted** in the model — it is convenience, not a
  security control. All authority lives in `vc` (§2). A replaced webroot must not be
  able to do anything `vc` doesn't independently permit.

--------------------------------------------------------------------------------
## 5. RISK #4 (HIGH) — CONFIG / PROFILE INTEGRITY (boot-time, unattended)

**Threat:** `apply-boot` runs the persisted profile as root on every boot with no
user present. A tampered, malformed, or hostile profile is the nastiest vector
because it executes unattended and can bootloop the device.

Mitigations (MUST):
- **Path traversal:** profile selection is `safe-name` basename-only; the resolved
  path must be canonicalised and prefix-checked to stay inside the profiles dir.
  No profile field ever names a filesystem path or a sysfs node directly.
- **Parse safely:** profiles are strict JSON, parsed by `jq`/a strict mini-parser.
  NEVER `source`/`.`/`eval` a config file. A JSON that isn't valid JSON ⇒ reject.
- **Re-validate every field on read** through the exact §2.3 validators and §3
  clamps — the profile is untrusted input even though "we wrote it". A profile that
  was hand-edited or shared from a forum gets the same gate as UI input.
- **Fail SAFE, never brick (B6):** if a profile is missing, unreadable, invalid
  JSON, fails schema/range validation, or references unsupported nodes ⇒ `vc`
  applies **stock/no-op** and logs; it must NEVER apply a partial/dangerous state
  and must NEVER loop. Consider staged apply: mark "applying" before writes, clear
  on success; if the flag is still set on next boot (implying the last apply may
  have caused the reboot), skip auto-apply and fall back to stock.
- **Boot watchdog / time-bound:** `apply-boot` runs late (post-boot service), is
  time-bounded, and wraps writes so one failing node doesn't abort the whole apply
  unsafely. Excessive consecutive boot failures ⇒ auto-disable module.
- **Integrity (Should):** store a checksum/HMAC-less integrity marker so a
  corrupted profile file is detected rather than parsed into garbage.
- **Persist captured stock defaults** at first run (before any write) so panic-reset
  and fail-safe have a known-good baseline to restore.

--------------------------------------------------------------------------------
## 6. RISK #5 (HIGH) — ROLLBACK / UNINSTALL / PANIC RESET

**Threat:** a bad state that survives reboot leaves the user with a bootlooping or
overheating device and no way back. Recovery MUST be boot-survivable.

Mitigations (MUST):
- **Capture stock defaults on first run** (per §5) — the exact prior values of every
  node the module will touch. `panic-reset` restores these immediately; uninstall
  restores them too.
- **`vc panic-reset`:** one command restores ALL managed nodes to captured stock
  values, re-enables thermal, re-enables charging, brings CPUs back online, clears
  any bypass/suspend, and disables auto-apply. Idempotent, logged, safe to run
  repeatedly.
- **Boot-survivable kill switch (MUST):** a file-based disable flag checked FIRST by
  `service.sh`/`apply-boot` — e.g. the module's standard `disable` file and an extra
  `/data/adb/voltclamp/DISABLE` (or a Volume-key-held safe-mode check) that, if
  present, makes the boot script no-op and restore stock. This is the escape hatch
  when the WebUI can't be reached because the device won't boot normally.
- **Clean uninstall:** the module's `uninstall.sh` must restore stock defaults
  (or, if that state is gone, leave nodes at kernel defaults — never leave charging
  disabled / thermal disabled / CPUs offline). Removing the module must never leave
  the device in a degraded safety state.
- **No write persists a dangerous mode silently:** bypass/suspend/thermal-relax must
  NOT be auto-reapplied at boot unless explicitly and freshly opted-in; default is
  they do not survive reboot.

--------------------------------------------------------------------------------
## 7. LOWER-PRIORITY / HARDENING (SHOULD)

- **S1 Audit log:** every write (`set`, `apply-*`, `panic-reset`) appends
  timestamp + subcommand + key + old→new value to a local log. Repudiation defence
  and post-incident forensics. Rotate/size-cap it.
- **S2 Telemetry privacy:** telemetry, installed-package list, and wakelock names
  stay on device (already enforced by offline+CSP). Don't log them to world-readable
  locations; keep the module data dir `0700`.
- **S3 Rate/asymptote on the 1Hz `telemetry` path:** keep it strictly read-only and
  cheap; a compromised UI hammering a write path is far worse than hammering reads,
  which is why writes are gated and telemetry is side-effect-free.
- **S4 Contract versioning:** `vc --api` version must match what the UI expects;
  mismatch ⇒ UI degrades safely rather than sending malformed argv.
- **S5 SELinux/permissions:** rely on KernelSU-managed webroot context; module data
  dir and scripts `0700`/`0755` as appropriate, owned by root; no world-writable
  files that another app could tamper with to feed `apply-boot`.
- **S6 Defense-in-depth on JS encode:** keep the JS allowlist-encode even though
  `vc` is authoritative — it shrinks the attack surface and catches UI bugs early.
- **S7 Deny-by-default node allowlist:** `write_node()` allowlist is a closed set of
  globs; adding a node requires a code change + review, never runtime discovery of a
  writable path.

--------------------------------------------------------------------------------
## 8. WHAT THE AUDIT (Mode B) WILL ATTACK — surfaces I will fan out

When resumed post-build I will appoint auditors on these non-overlapping surfaces:
1. **Injection / dispatch** — try to escape `vc` via crafted argv, metacharacters,
   arg-count abuse, stdin-JSON injection, `apply-profile` traversal, encode bypass.
   Confirm B1/B2 and every §2.3/§2.4 validator rejects hostile input with zero writes.
2. **Safety / anti-brick** — attempt to offline cpu0/all CPUs, write out-of-range
   freq, invert min/max, set charge <40 / >100, trip `input_suspend`, disable all
   thermal zones, bypass the thermal floor. Confirm every §3 clamp holds and is not
   UI-overridable.
3. **Webroot trust boundary** — assert zero network egress, CSP actually blocks
   inline/eval/remote, no navigation escape, bundle-integrity check works,
   dependency scan clean. Confirm §4.
4. **Config & recovery** — tamper/corrupt/traverse profiles, verify fail-safe boot
   (no bootloop), verify panic-reset + boot-survivable disable + clean uninstall
   restore stock. Confirm §5/§6.

A finding is only "confirmed" if it is actually exploitable on a running instance.
A fix is only "verified" if the same attack that worked now fails.

--------------------------------------------------------------------------------
## 9. PRIORITIZED GUARDRAIL CHECKLIST (build to this)

MUST (ship-blockers — map to Hard Blockers):
- [ ] M1  JS uses `spawn(cmd, argv[])`, never `exec(string)`; every dynamic token
          allowlist-encoded `^[A-Za-z0-9._:/-]{1,64}$` before exec. (B1)
- [ ] M2  Structured payloads over stdin-JSON, strictly parsed; never `source`d. (B1)
- [ ] M3  `vc` header: `set -euf`, IFS reset, `LC_ALL=C`, no eval, all expansions
          quoted; subcommand `case` allowlist; exact arity checks. (B1)
- [ ] M4  Per-arg type validators (§2.3) enforced BEFORE any read/write; fail closed. (B1)
- [ ] M5  Single audited `write_node()`; canonicalised target ∈ hardcoded node
          allowlist; no input-derived path. (B2)
- [ ] M6  Capability detection mandatory; ranges read from device nodes; no hardcoded
          absolute freq/%/current; unknown node ⇒ feature disabled. (B3)
- [ ] M7  CPU invariants: never cpu0, never last CPU offline, freq ∈ available set,
          min ≤ max, governor ∈ available. (B4/§3.1)
- [ ] M8  Charge invariants: clamp % to [40,100]; vendor node detection; µA unit
          validation; `input_suspend`/bypass explicit+watchdog+off-by-default;
          abort on battery fault/overheat. (B4/§3.2)
- [ ] M9  Thermal invariants: never disable ALL zones; enforce safety floor; watchdog
          auto-restores on temp threshold; daemon-kill guarded. (B4/§3.3)
- [ ] M10 Offline self-contained webroot; strict CSP (no inline/eval/remote);
          connect-src 'none'; navigation locked. (B5)
- [ ] M11 No eval/new Function/inline handlers/interpolated innerHTML in the UI. (B5)
- [ ] M12 Profile: safe-name basename-only + traversal check; strict JSON parse
          (no source); re-validate every field via M4/§3 clamps. (B6/§5)
- [ ] M13 Fail-safe boot: invalid/missing/unsupported profile ⇒ stock no-op, never
          bootloop; staged-apply flag; auto-disable after repeated boot failures. (B6)
- [ ] M14 Capture stock defaults on first run; `panic-reset` restores all managed
          nodes; boot-survivable file-based disable flag; clean uninstall restores
          stock. (B6/§6)

SHOULD (hardening):
- [ ] S1  Audit log of every write (old→new), size-capped.
- [ ] S2  Telemetry/package/wakelock data local-only; data dir 0700.
- [ ] S3  `telemetry` strictly read-only/side-effect-free on the 1Hz hot path.
- [ ] S4  `vc --api` contract version; UI/`vc` version-match guard.
- [ ] S5  Correct SELinux/perms; no world-writable files feeding apply-boot.
- [ ] S6  Keep JS encode layer as defense-in-depth even though `vc` is authoritative.
- [ ] S7  Pin deps + lockfile + clean `npm audit`/`osv-scanner` at ship;
          webroot SHA-256 manifest + integrity check.

--------------------------------------------------------------------------------
VERDICT (design phase): The architecture is soundable — the CTO's argv-not-string
+ authoritative-`vc`-gate + capability-derived clamps is the right shape. The plan
is SAFE TO BUILD **provided all 14 MUSTs are implemented as specified**. The two
co-equal Critical surfaces are (1) injection into the root dispatch and (2) physical
safety of sysfs writes; both must be enforced in `vc` (not the UI) and both will be
adversarially re-tested in the post-build audit. Anything less than every Hard
Blocker true at audit time = BLOCKED.
