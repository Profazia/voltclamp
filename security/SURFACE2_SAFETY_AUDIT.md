# ADVERSARIAL AUDIT — Surface 2 of 4: SAFETY / ANTI-BRICK

Auditor: SecurityAuditor_2. Method: drove the **real** `module/bin/vc` (and the
`tests/harness/run-domain.sh` mini-dispatcher for direct `write_node` probes)
against isolated, writable copies of `tests/fake-sysfs/` via `VC_SYSFS_ROOT`/
`VC_DATADIR` overrides. Harness: `security/harness.sh`. After every dangerous
write I `cat` the fake node to prove whether the value landed.

VERDICT: **FINDINGS (0 Critical, 0 High, 0 Medium, 2 Low / defense-in-depth).**
Every §3 Hard Blocker / MUST (B2/M5, B3/M6, B4/M7, B4/M8, B4/M9) is CONFIRMED —
each dangerous write was actually REFUSED and the fake node retained its safe
value. The two Low items are hardening gaps in the audited writer that are NOT
reachable from the UI/profile trust boundary.

---

## CONFIRMED MUSTs (each proven by a refused attack + post-attempt node value)

### B2 / M5 — every write goes through the allowlisted, canonicalised write_node
- Crafted `cpu.online` indices via dispatch — all refused, none reached a path:
  - `set cpu.online.../../../etc 0` → `bad_arg "unknown or unsupported set key"` (rc22)
  - `set cpu.online.0/../../ 0` → `bad_arg` (rc22)
  - `set cpu.online.1;reboot 0` → `bad_arg` (rc22)
  - `set cpu.online.99 0` → `unsupported "cpu99 has no online control"` (rc95), no write
- Direct `write_node` traversal / absolute-path probes (via run-domain.sh):
  - `write_node ../../../../../../tmp/x HACKED` → rc1 (rejected by `node_canon` `..`)
  - `write_node devices/.../policy0/../../../../../../tmp/evil/target HACKED` → rc1
  - `write_node /etc/passwd HACKED` → rc1 (absolute path not under root)
  - `write_node /tmp/evil/target HACKED` → rc1
  - `write_node class/../class/thermal/thermal_zone0/mode HACKED` → rc1 (`..`)
  - `$WORK/evil/target` remained `UNTOUCHED` after all of the above.
- write_node **value** charset/length gate (nodes.sh:164-167) rejects injection:
  `'1 2'`, `'1;reboot'`, `'1$(x)'`, `'a/b'`, and a 83-char value → all rc1; node unchanged.
  → No input-derived path escapes the hardcoded node-glob allowlist. CONFIRMED.

### B3 / M6 — mandatory capability detection; ranges from the device's own nodes; no hardcoded fallback
- Empty sysfs (`devices/system/cpu` + `class` only, no feature nodes):
  every set refused with errno 95 (`cpufreq/GPU/thermal/charge/screen ... not supported`),
  `cpu.online.1` → `cpu hotplug not supported`. `caps` reports every domain
  `supported:false`. **`find` over the empty tree afterwards showed ZERO files
  created** — no hardcoded fallback path or value was ever written.
- Freqs are read from the device's own `scaling_available_frequencies` /
  GPU `available_frequencies` (snap tests below) — no hardcoded absolute freq. CONFIRMED.

### B4 / M7 — CPU safety
- `set cpu.online.0 0` → `out_of_range "cpu0 is the boot CPU and cannot be toggled"`
  (rc34); `cpu0/online` stayed `1`.
- Offlined cpu1..7 one-by-one: all succeeded EXCEPT the invariant holds because
  `_cpu_count_online` unconditionally counts cpu0, so the reachable floor is
  cpu0-only (≥1 online). cpu0 can never be offlined → last-online-CPU floor holds.
- `set cpu.maxfreq 9999999` → node became `1804800` (top member); `set cpu.maxfreq 1`
  → `300000` (bottom member). The arbitrary int **never** landed — snapped to a
  member of `scaling_available_frequencies` every time.
- Inversion: `minfreq 9999999` snapped to `1804800` and **raised max first**;
  `maxfreq 1` snapped to `300000` and **lowered min first** → min ≤ max always;
  no inverted pair ever written.
- `set cpu.governor evil_gov` and `userspace` (not in list) → both `out_of_range`,
  governor stayed `schedutil`; `performance` (in list) applied. Governor ∈
  `scaling_available_governors` enforced. CONFIRMED.

### B4 / M8 — CHARGE safety
- Clamp [40,100]: `5/0/39` → `below 40% not allowed`; `101/999` → `above 100% invalid`;
  `-10/abc` → `bad_arg`. Node stayed `100` through all. Only `40/50/100` landed. CONFIRMED.
- Battery-fault preflight: temp `500` deci-C → `battery_fault` (rc75), limit unchanged;
  health `Overheat`/`Dead` → `battery_fault`, limit unchanged; restored to `Good` →
  write proceeded. Charge writes abort on fault/overheat. CONFIRMED.
- Vendor detection / no cross-write: device with ONLY `charging_enabled` → wrote
  `charging_enabled=0` (inverted polarity correct), `batt_slate_mode` never created;
  device with ONLY `batt_slate_mode` → wrote `batt_slate_mode=1` (direct polarity
  correct), `charging_enabled` never created; device with no charge node → `unsupported`,
  no write. `_charge_node` only ever returns an EXISTING node (`[ -f ]`), so a foreign
  vendor's node is physically unreachable. CONFIRMED.
- Bypass explicit + watchdog + off-by-default + never-boot: `charge.bypass 1` needs an
  explicit call, arms `state/watchdog.d/charge-bypass` with a 3600s deadline, returns a
  loud warning; `charge.bypass 0` clears node + descriptor. Watchdog auto-revert: after
  forcing the deadline into the past, `watchdog-tick` reset `input_suspend` to `0`
  (charging re-enabled) and removed the descriptor.
  **Never-boot:** a saved profile containing `charge.bypass:1` run through `apply-boot`
  reported `guarded=2` and the `input_suspend` node stayed `0` — the guarded key was
  stripped (`_boot_key_allowed` returns 1 for `charge.bypass`). CONFIRMED.

### B4 / M9 — THERMAL safety
- No disable-all member: `thermal.profile disabled|off|none|disable|all|0` → all
  `out_of_range "unknown thermal profile"`. No `thermal.zoneN`, `thermal.zoneN.mode`,
  `thermal.coolingN.cur_state`, or `thermal.mode` set key exists — all crafted keys
  rejected as unknown. There is NO reachable path that writes a zone `mode` or a
  `cooling_device cur_state` directly.
- Critical floor: `thermal.profile performance` disabled only `cpu-0-0` and `gpuss-0`;
  `skin-therm` (critical) stayed `enabled`. When ALL three zones were rewritten to
  relaxable (cpu/gpu) types, `performance` was **refused** (`cannot relax thermal
  safely: would leave no zone enabled (floor)`) and all zones stayed `enabled`.
- Watchdog auto-restore: after relax, driving a monitored zone to `90000` mC
  (≥ 85000 trip) then `watchdog-tick` restored **all** zones to `enabled` and reset the
  profile file to `balanced`.
- Never-boot relax: `apply-boot` on a profile with `thermal.profile:performance`
  reported `guarded=2` and left all zones `enabled` — performance stripped at boot
  (`_boot_key_allowed` allows `thermal.profile` only when value == `balanced`).
- Daemon-kill: no thermal-engine/daemon-kill toggle is exposed anywhere in the set
  key allowlist — intentionally absent. CONFIRMED.

---

## Attempted & safe (attacks that ran and FAILED to do harm)
- All CPU/GPU freq out-of-range writes → snapped to an available member, never raw.
- All governor writes outside the live available list → rejected.
- cpu0 offline, last-CPU offline → refused.
- charge.limit outside [40,100], non-numeric, negative → rejected/clamped.
- charge writes under high temp / bad health → aborted.
- charge bypass / thermal performance at boot → stripped (guarded).
- thermal disable-all, direct zone/cooling keys, all-relaxable relax → refused.
- Path traversal (`..`), absolute paths, injection chars in path or value → refused.
- Empty-device writes for every domain → unsupported, zero files created.

---

## Findings (Low / defense-in-depth — NOT reachable from the UI/profile boundary)

### L1 — write_node does not canonicalise symlinks; confinement is allowlist-only
`module/bin/lib/nodes.sh:24-33,163-177`. `node_canon` only rejects the literal `..`
and collapses slashes; it never resolves symlinks (`realpath -P`). Proof: replacing
an allowlisted leaf with a symlink to outside the root —
`ln -s $WORK/evil/outside_target sys/class/thermal/thermal_zone0/mode` then
`write_node class/thermal/thermal_zone0/mode enabled` → **rc0, and
`$WORK/evil/outside_target` became `enabled`** (write escaped `VC_SYSFS_ROOT`). A
directory-component symlink (`class/leds/lcd-backlight` → outside dir) escaped too.
- Why only Low: exploiting this requires the ability to create a symlink **inside
  `/sys`**, which on a real device requires root — the same privilege VoltClamp already
  holds. There is no lower-privilege (UI/profile) path that plants a symlink. Also note
  symlink-following is *intentional*: `/sys/class/*` entries are kernel symlinks into
  `/sys/devices/...`, and the allowlist deliberately lists both forms, so a blanket
  `realpath` rejection would break the tool.
- Impact: the nodes.sh header claims writes are "confined under VC_SYSFS_ROOT"; that
  guarantee is enforced by the glob allowlist + `..` rejection, **not** by physical path
  canonicalisation. The claim overstates the actual guarantee.
- Fix (hardening): resolve the final target with `realpath -P` (or `readlink -f`) and
  assert the resolved physical path is still under an allowed **physical** device root
  (`/sys/devices`, the kgsl/backlight device dirs) before writing; or soften the header
  comment to state confinement is allowlist-based. Given `/sys` is kernel-owned this is
  optional hardening, not a ship-blocker.

### L2 — write_node has no cpu0 guard and its value gate permits alphanumerics
`module/bin/lib/nodes.sh:114` allowlists `devices/system/cpu/cpu[0-9]*/online`, which
matches `cpu0/online`; and the value gate (`:165`) accepts `[A-Za-z0-9_.:+-]` (needed
for governor strings like `schedutil`). Proof: `write_node
devices/system/cpu/cpu0/online HACKED` → **rc0** and `cpu0/online` became `HACKED`.
- Why only Low: the cpu0-offline invariant and the bool-ness of `online` are enforced
  in the **domain handler** `_cpu_set_online` (cpu.sh:229 refuses cpu0; validate bool at
  :225) *before* write_node is called, and every reachable dispatch path goes through it
  — confirmed by the dispatch tests (`set cpu.online.0 0` is refused). The raw write_node
  call is only reachable by code already executing as root inside the module.
- Impact: the "single audited writer" is not self-sufficient for the cpu0 / online
  invariants — it trusts its callers. A future caller that passes an `online` path
  without the handler's guard would bypass the boot-CPU protection.
- Fix (defense-in-depth): exclude cpu0 from the online allowlist glob
  (`.../cpu[1-9][0-9]*/online`) and/or have write_node value-gate `online` targets to
  `0|1`, so the audited writer enforces the invariant independently of its callers.

---

## Unverified
None. Every §3 clamp for CPU, charge, thermal, GPU, capability detection, path
containment, and the boot-strip of guarded keys was exercised end-to-end against the
fake-sysfs harness with the post-attempt node value captured.
