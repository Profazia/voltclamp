<!-- ========================================================================= -->

> # ⚠️ MANDATORY: FLASH-TEST ON A DISPOSABLE DEVICE FIRST
>
> **VoltClamp runs as UID 0 and writes to LIVE kernel nodes — CPU frequency,
> core online-state, charging, and thermal control.** A wrong write on an
> unverified device/kernel can cause a **bootloop, thermal event, or battery
> degradation** — physical, sometimes unrecoverable harm to real hardware.
>
> **The CI test suite (80/80 + safety + soft, all green) proves the module's
> LOGIC against a _fake sysfs tree_. It does NOT — and cannot — prove physical
> safety on your actual SoC, PMIC, or battery.** Passing tests ≠ safe to flash.
>
> **DO NOT** rely on the tests, and **DO NOT** distribute or daily-drive this
> module, until you have flashed it and validated it on a **disposable TEST
> DEVICE you can fully recover** — one where you have working **fastboot** and/or
> **custom recovery (TWRP/OrangeFox)** access and a backup you can restore.
>
> **If the device will not boot after flashing, recover with EITHER of these
> (both work with the phone powered off / in recovery, no WebUI required):**
>
> 1. **Recovery / MTP:** delete the module folder
>    `/data/adb/modules/voltclamp`, **or** create the boot-survivable kill file
>    `/data/adb/voltclamp/DISABLE` (or `/data/adb/modules/voltclamp/disable`).
>    Either makes the boot scripts no-op and **restore stock** on the next boot.
> 2. **KernelSU/Magisk safe-mode:** boot holding **Volume-Down** — the manager
>    disables all modules for that boot; then remove VoltClamp from the manager.
>
> Once booted, `su -c 'vc panic-reset'` from adb restores every managed node to
> its captured stock defaults. Uninstalling the module also restores stock.
>
> **You accept full responsibility for any device you flash this on.**

<!-- ========================================================================= -->

---

# VoltClamp

A root **battery / thermal / CPU-GPU / charging control** module for
**KernelSU** and **Magisk** (MMRL / WebUI-X), with a self-contained,
fully-offline **on-device WebUI**. Every privileged action is capability-probed
and safety-clamped before it touches a kernel node, and the boot path is
fail-safe by design.

## What it does

VoltClamp exposes **8 capability groups** plus a live telemetry stream. Every
group is **auto-detected** at runtime: nodes the device doesn't expose are
greyed out in the UI, and all ranges are read from the device's own
`*_available_*` / `min` / `max` nodes — there are **no hardcoded frequencies,
percentages, or currents** anywhere.

| # | Group | What you can do | Backed by |
|---|-------|-----------------|-----------|
| 1 | **CPU** | Per-policy min/max frequency, governor, core online/offline | `cpufreq/policyN/*` (GKI) or `cpuN/cpufreq/*` (legacy) |
| 2 | **GPU** | Max frequency, governor | kgsl / devfreq `*.gpu` / `*.qcom,kgsl-3d0` (Adreno) |
| 3 | **Charge** | Charge limit %, current limit (µA), guarded charge-bypass | vendor charge nodes (probed) |
| 4 | **Thermal** | Relax throttling within a bounded, floor-protected profile set | `thermal_zoneN/mode`, `cooling_deviceN/cur_state` |
| 5 | **Screen** | Brightness, refresh rate, resolution mode | backlight nodes + `settings` |
| 6 | **Network & Doze** | Per-app background-data restriction, force/release Doze | `cmd netpolicy` / iptables, `deviceidle` |
| 7 | **App control** | Freeze / unfreeze / hibernate installed packages | `pm` / `am` |
| 8 | **Wakelock** | Block / unblock detected kernel wakelocks | `power/wake_lock` / `wake_unlock` |

Plus **HyperOS/MIUI** thermal-profile integration (a `settings` write, not a
sysfs write), a read-only per-app **drain** attribution view, and a **1 Hz
telemetry** stream (battery mA/temp/voltage, CPU/GPU freq, thermal zones) that
stays strictly read-only and side-effect-free. Nothing leaves the device — no
network calls, no analytics, no telemetry upload.

## Architecture

A **thin WebUI** (offline HTML/CSS/JS bundled into `webroot/`) drives a single
`kernelsu` bridge that calls **`spawn("vc", argv[])`** — an argv array, never a
concatenated command string — so no UI value ever reaches a shell metacharacter
position. That bridge invokes the versioned **`vc` CLI**, which is the
**authoritative security & safety gate**: it re-validates every argument, checks
the device capability map, clamps values to each node's own discovered range,
enforces the anti-brick invariants, writes only through a single audited
`write_node()` against a hardcoded node allowlist, and appends an audit log
entry. Structured payloads (profiles) travel over **stdin as JSON** and are
strictly parsed (vendored `jq` or a pure-awk mini-parser) — never `source`d or
`eval`d. All root logic is isolated in audited POSIX shell under
`module/bin/` (`vc`, `vc-autod`, `lib/`, `domains/`); the WebUI is treated as
fully untrusted convenience, not a security control.

---

## Install

The module ships as a standard flashable zip:
`dist/voltclamp-v<version>.zip`. Build it yourself with
`sh scripts/build-zip.sh` (see [Development / build](#development--build)) or
use a release artifact.

> Read the **flash-test warning at the top of this file first.** Flash on a
> recoverable test device before anything else.

### (i) KernelSU manager

1. Open the **KernelSU** app → **Modules** tab.
2. Tap **Install from storage** and select `voltclamp-v<version>.zip`.
3. Wait for the installer to finish (it captures your device's **stock
   defaults** and probes capabilities), then **reboot**.
4. After reboot, open the **KernelSU app → Modules**, find **VoltClamp**, and
   tap its **WebUI / Open** action. The UI is served from the module's
   `webroot/` inside the manager's WebView — there is no separate app icon and
   no browser URL; it only opens through the root manager.

### (ii) MMRL / Magisk (and WebUI-X)

- **MMRL:** add/import the zip (or a repo entry) in **MMRL**, flash it, reboot,
  then open VoltClamp's **WebUI** from MMRL's module list. Use **WebUI-X** (the
  MMRL WebUI engine) to render the on-device UI.
- **Magisk:** Magisk app → **Modules** → **Install from storage** → select the
  zip → reboot. Magisk itself has no built-in WebUI launcher, so open the UI via
  **MMRL / WebUI-X**, which reads the same `webroot/`.
- **APatch:** best-effort. APatch implements the KernelSU-style module +
  WebUI contract, so VoltClamp generally installs and its WebUI opens, but
  APatch is not part of the primary validated path — treat it as unsupported
  until you've flash-tested it on your own recoverable device.

The installer stub is the canonical Magisk-module template
(`META-INF/com/google/android/update-binary` + `updater-script`), so the **same
zip** flashes across Magisk, the KernelSU manager, and MMRL.

**Where the WebUI lives:** the built, self-contained bundle is at
`module/webroot/` (installed to `/data/adb/modules/voltclamp/webroot/`). It is
opened only through your root manager's WebUI feature — never over the network.

---

## The safety model

VoltClamp is built to a design-time threat model (`security/THREAT-MODEL.md`)
whose two co-equal Critical surfaces are (1) command injection into the root
dispatch and (2) physical safety of sysfs writes. All authority lives in `vc`,
not the UI.

### Capability auto-detection

`vc caps` probes every candidate node (`[ -f ]` / readable) and produces the
authoritative feature map. A feature whose node is absent is **disabled and
greyed out** in the UI — never "best-guessed". Ranges come from the device's own
`*_available_frequencies` / `min` / `max` nodes; there are **no hardcoded
absolute values**. On kernels that omit `scaling_available_frequencies` (e.g.
Snapdragon 8 Gen 3 / HyperOS builds such as the POCO F7 Pro), the CPU
operating-point set is derived from the device's own `stats/time_in_state`
table, then from the `cpuinfo_min/max_freq` bounds — still the device's real
DVFS points, never a hardcoded list. GPU devfreq is detected across the legacy
`*.gpu`, the Qualcomm `*.qcom,kgsl-3d0`, and the `kgsl-3d0/devfreq` layouts.

### Value clamping

Every `set`/`apply` runs a non-negotiable pipeline: **type-validate → capability
check → clamp to the node's OWN discovered range/enum → audited `write_node()`
→ audit log**. A value that can't be parsed is **rejected** (fail-closed, zero
writes) — never silently coerced.

### Anti-brick invariants (enforced in `vc`, not overridable by UI/profile)

- **Never offline `cpu0`; never offline the last online CPU** (offlining all
  cores = instant hang/hard-reboot).
- **CPU/GPU frequency must be a member of the live `scaling_available_*` set**,
  and `min ≤ max` is preserved (an inverted pair can wedge the governor).
- **Charge limit is hard-clamped to `[40, 100]` %.** Charge-bypass /
  `input_suspend` is guarded: explicit opt-in, watchdog auto-revert,
  off-by-default, never silently persisted into the boot profile.
- **Never disable ALL thermal zones.** A relaxed thermal profile always leaves
  the critical/skin-safety zones enabled, and a watchdog auto-restores
  protective throttling if temperature crosses a safety threshold.

### Fail-safe boot

`apply-boot` runs late, is time-bounded, and is crash-safe:

- A **corrupt / missing / invalid / unsupported** profile ⇒ **stock no-op**,
  logged — never a partial or dangerous state, never a bootloop.
- A **staged-apply sentinel** (`state/applying`) is set before writes and
  cleared on success; if it's still present at the next boot (implying the last
  apply may have caused the reboot), auto-apply is skipped and stock is
  restored.
- After **repeated consecutive boot failures**, the module **auto-disables**
  itself.

### Multi-layer recovery

- **UI panic button** — one tap runs `vc panic-reset`.
- **`su -c 'vc panic-reset'`** from adb — restores all managed nodes to captured
  stock defaults, re-enables thermal & charging, brings CPUs back online, clears
  any bypass/suspend, and disables auto-apply. Idempotent, logged, safe to
  repeat.
- **Boot-survivable disable flags** (checked FIRST, before any write): the
  module's standard `disable` file — `/data/adb/modules/voltclamp/disable`
  (i.e. `$MODDIR/disable`) — **or** `/data/adb/voltclamp/DISABLE`
  (`$VC_DATADIR/DISABLE`). Either present ⇒ boot scripts no-op and restore
  stock. Create the file from recovery/MTP when the device won't boot normally.
- **Clean uninstall** — `uninstall.sh` best-effort runs `panic-reset`, then
  unconditionally forces the SAFE direction on every known node (CPUs online,
  thermal enabled, bypass cleared, charging enabled), then removes the data dir.
  Removing the module **never** leaves the device in a degraded safety state.

Stock defaults are **captured on first install, before any write**, so
panic-reset / fail-safe / uninstall always have a known-good baseline.

---

## Development / build

Requirements: **Node.js + npm** (WebUI), a POSIX **sh** + **shellcheck**
(shell), and **zip / unzip / sha256sum** (packaging).

```sh
# 1. Run the WebUI against the MOCK bridge (browser dev — no root, no device).
#    When no host root global is present the bridge serves web/src/fixtures/*.json,
#    so the full dashboard is exercisable offline.
cd web && npm install && npm run dev

# 2. Run the shell test suite (drives vc against tests/fake-sysfs; 80/80 + safety + soft).
sh tests/run.sh

# 3. Lint the shell (should be warning-free).
shellcheck -s sh module/bin/vc module/bin/vc-autod \
  module/bin/lib/*.sh module/bin/domains/*.sh tests/run.sh scripts/build-zip.sh

# 4. Build the flashable module zip -> dist/voltclamp-v<version>.zip (+ sha256).
sh scripts/build-zip.sh
```

`build-zip.sh` runs the web build so `module/webroot/` is fresh, stages the
contents of `module/` at the zip root, adds the Magisk/KernelSU installer stub,
fixes file modes, emits `dist/voltclamp-v<version>.zip`, prints its SHA-256, and
self-verifies the archive layout.

### Repository layout

```
module/                Flashable module source (staged at the zip root)
  module.prop          id / name / version / versionCode
  customize.sh         install-time: perms, stock-defaults capture, caps probe
  post-fs-data.sh      early boot: data dir, kill-switch check (no risky writes)
  service.sh           late boot: time-bounded `vc apply-boot` + launch vc-autod
  uninstall.sh         restore stock (panic-reset + raw safe-restore), remove data
  bin/vc               the authoritative CLI (dispatch, validators, write gate)
  bin/vc-autod         automation daemon (watchdog heartbeat)
  bin/lib/*.sh         core, json, validate, nodes, caps, log helpers (sourced)
  bin/domains/*.sh     per-domain handlers (cpu, gpu, charge, thermal, …)
  bin/vendor/          vendored static jq + README (attribution)
  webroot/             built, offline WebUI bundle
web/                   WebUI source (Vite + TypeScript; mock bridge for dev)
tests/                 shell test harness + fake-sysfs tree (run.sh)
scripts/build-zip.sh   flashable-zip builder
security/THREAT-MODEL.md, CONTRACTS.md   the audited spec & frozen contracts
```

---

## Third-party attribution

VoltClamp bundles a statically-linked **jq 1.7.1** (per-arch) to strictly parse
structured JSON payloads offline, with a pure-awk fallback when jq is absent.

- **jq 1.7.1** — © 2012 Stephen Dolan and contributors, licensed under the
  **MIT License** (<https://github.com/jqlang/jq>).

The binaries (`jq-aarch64`, `jq-arm`), their upstream release assets, verified
SHA-256 checksums, and re-verification instructions are documented in
**`module/bin/vendor/README`**. They are offline and make **zero** network calls
at runtime.
