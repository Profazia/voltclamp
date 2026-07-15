# HyperOS/MIUI Specifics & Root Module Safety Patterns
**Research for the Battery-Saver Root Module**
_Last updated: 2025-07-17 | Sources cited inline_

---

## TL;DR (5-bullet summary)

1. **Safe to disable**: `com.miui.analytics`, `com.miui.msa.global`, `com.xiaomi.joyose`, `com.miui.daemon` (with caution), `com.miui.bugreport`, and ~20 others listed below. **Never disable** `com.miui.securitycenter`, `com.lbe.security.miui`, `com.android.updater`, `com.miui.home`, or `com.miui.packageinstaller` — confirmed bootloop triggers.
2. **pm disable-user** is the safest reversible freeze. `pm hide` makes a package invisible to other apps without uninstalling it. `pm disable` (without `--user 0`) is more restricted. `pm uninstall --user 0` is irreversible without ADB restore.
3. **PowerKeeper** (`com.miui.powerkeeper`) aggressively kills background apps; **Joyose** (`com.xiaomi.joyose`) manages game-mode thermal/performance. Both conflict with root modules — co-exist by revoking permissions rather than disabling outright.
4. **KernelSU + HyperOS**: GKI 2.0 devices (kernel 5.10+) use LKM mode via `boot.img`/`init_boot.img` patch. SELinux remains **Enforcing** on HyperOS — `sepolicy.rule` entries in modules work but must be correct. KernelSU volume-down × 3 triggers safe mode and disables all modules.
5. **Safety patterns**: always probe a sysfs path before writing; save original values for revert; use the `/data/adb/modules/[modid]/disable` flag; cap charging voltage ≤ **4200 mV** (prefer 4100 mV or below for longevity); limiting charging **current** is universally safe per ACC project.

---

## SECTION A — HyperOS/MIUI Package Management

### A1. `pm disable-user` vs `pm disable` vs `pm hide`

| Command | Scope | Reversible? | Effect |
|---|---|---|---|
| `pm disable-user --user 0 <pkg>` | User 0 only; system partition untouched | Yes — `pm enable <pkg>` | App hidden from launcher, processes stopped; safest non-root freeze |
| `pm disable --user 0 <pkg>` | User 0, but is restricted for many system packages | Yes | Less permissive; fewer packages can be disabled without root |
| `pm hide <pkg>` | Marks package "hidden" in PackageManager; invisible to other apps | Yes — `pm unhide <pkg>` | Package still installed; main use is hiding from app pickers / intents — does **not** stop the app from running |
| `pm uninstall -k --user 0 <pkg>` | Removes from user 0; APK stays in system partition | Requires ADB restore: `cmd package install-existing <pkg>` | More thorough; survives OTA; may break cross-app dependencies |

> **Key insight from XDA**: `pm disable-user` and `pm disable --user 0` are NOT identical. `disable-user` lets you freeze nearly any app; `disable` is more restricted for system packages, even with root.  
> Source: https://www.xda-developers.com/disable-system-app-bloatware-android/

> **`pm hide` nuance**: Hides from other apps' package queries but does not stop services. Useful for anti-detection scenarios (e.g., with LSPosed); not a battery saving tool by itself.  
> Source: https://www.hexnode.com/mobile-device-management/help/how-to-execute-adb-commands-on-android-devices-remotely/

---

### A2. Safe-to-Disable MIUI/HyperOS Packages

The definitive community-maintained source is:  
https://gist.github.com/mcxiaoke/ade05718f590bcd574b807c4706a00b1 (updated 2024-08-16)  
and the HyperOS 2.0 debloating guide:  
https://xdaforums.com/t/hyperos-2-0-debloating-guide-bloatware-list.4728062/

**Recommended command for all below**: `adb shell pm disable-user --user 0 <pkg>`  
_(or `pm uninstall -k --user 0 <pkg>` for permanent removal)_

#### Analytics, Ads, Push Services ✅ SAFE
| Package | Purpose |
|---|---|
| `com.miui.analytics` | Behavioral telemetry sent to Xiaomi servers |
| `com.miui.msa.global` | MIUI System Ads (MSA) — the main ad-serving framework |
| `com.miui.systemAdSolution` | Ad injection into MIUI apps |
| `com.miui.daemon` | Background system stats (IMEI, CPU, battery) to Xiaomi — **disable with caution** (see A3) |
| `com.miui.bugreport` | Crash reports to Xiaomi |
| `com.miui.hybrid` | Advertising / light-app system |
| `com.miui.hybrid.accessory` | Accessory to hybrid ad system |
| `com.xiaomi.joyose` | Game-mode tracking/data collection — also thermal management (see B4) |
| `com.xiaomi.glgm` | System tracking / gaming-related service |
| `com.miui.android.fashiongallery` | Ads on lock screen wallpaper carousel |

#### Cloud, Sync, Backup Services ✅ SAFE (if not using Mi Cloud)
| Package | Purpose |
|---|---|
| `com.miui.cloudbackup` | Cloud backup |
| `com.miui.cloudservice` | Cloud service core — NOTE: needed for bootloader unlock (reinstall if needed) |
| `com.miui.cloudservice.sysbase` | Cloud service base component |
| `com.miui.micloudsync` | Mi Cloud sync |
| `com.xiaomi.micloud.sdk` | Cloud SDK — may break Gallery (reported by some users) |
| `com.miui.miservice` | Mi Service |
| `com.miui.backup` | Local backup |

#### Communication / Connectivity Features ✅ SAFE (if not used)
| Package | Purpose |
|---|---|
| `com.xiaomi.mi_connect_service` | Mi Connect (PC-phone linking) |
| `com.miui.mishare.connectivity` | Mi Share |
| `com.xiaomi.mirror` | Mi Mirror |
| `com.milink.service` | Mi Link service |
| `com.xiaomi.xmsf` | Xiaomi push service framework |
| `com.xiaomi.xmsfkeeper` | Push service keeper (re-enables itself sometimes) |

#### Regional / Payment / Misc Apps ✅ SAFE
| Package | Purpose |
|---|---|
| `com.xiaomi.payment` | Mi Pay |
| `com.miui.nextpay` | Next-gen Mi Pay |
| `com.miui.yellowpage` | Yellow Pages contacts enrichment |
| `com.miui.player` | Mi Music (ad-supported) |
| `com.miui.videoplayer` | Mi Video |
| `com.miui.weather2` | Weather app |
| `com.miui.notes` | Mi Notes |
| `com.miui.compass` | Compass |
| `com.miui.cit` | Hardware test tool (factory CIT) |
| `com.miui.voiceassist` | Mi Voice assistant |
| `com.miui.voicetrigger` | "Hey Mi" hotword (re-enables itself) |
| `com.miui.translation.*` | Translation services (kingsoft, youdao, xmcloud) |
| `com.miui.translationservice` | Translation core |
| `com.miui.smsextra` | SMS flash-call service |
| `com.miui.phrase` | Smart text recognition |
| `com.miui.touchassistant` | Assistive ball |
| `com.miui.misound` | Spatial audio tuner |
| `com.miui.audioeffect` | Audio effects |
| `com.miui.audiomonitor` | Audio usage monitor |
| `com.mi.globalminusscreen` | App Vault / Today screen |
| `com.mi.globallayout` | Global layout override |
| `com.miui.wmsvc` | Window manager service (non-critical) |
| `com.xiaomi.gamecenter.sdk.service` | Game center SDK |
| `com.xiaomi.migameservice` | Mi Game service |
| `com.miui.freeform` | Floating window mode (if not using) |
| `com.miui.aod` | Always-on display |
| `com.xiaomi.powerchecker` | Power checker utility |
| `com.xiaomi.aiasst.service` | AI assistant service |
| `com.xiaomi.discover` | Xiaomi Discover feature |
| `com.xiaomi.mipicks` | GetApps alternate store |
| `com.xiaomi.aiasst.service` | AI assistant service |

#### Packages That Re-enable Themselves ⚠️
These can be disabled but may self-restore after reboot or update:
- `com.miui.contentcatcher`, `com.android.printspooler`, `com.miui.audiomonitor`, `com.miui.voicetrigger`, `com.xiaomi.mircs`, `com.miui.daemon`, `com.xiaomi.xmsfkeeper`

---

### A3. Risky / Bootloop-Causing Packages — DO NOT DISABLE

Source: https://gist.github.com/mcxiaoke/ade05718f590bcd574b807c4706a00b1  
Source: https://www.facebook.com/groups/606936031262410/posts/691438336145512/

| Package | Risk |
|---|---|
| `com.lbe.security.miui` | **BOOTLOOP** — permission management service; system-critical |
| `com.android.updater` | **BOOTLOOP** — requires Xiaomi signing; disabling corrupts OTA |
| `com.miui.securitycenter` | **BOOTLOOP** — Phone Manager; requires Xiaomi signing |
| `com.xiaomi.finddevice` | **BOOTLOOP** — Find My Phone; Xiaomi signature dependency |
| `com.miui.home` | **BOOTLOOP** — system launcher; removing has no fallback |
| `com.miui.guardprovider` | **BOOTLOOP** — MIUI security component |
| `com.xiaomi.account` | **BOOTLOOP** — Xiaomi Account; login dependency |
| `com.miui.packageinstaller` | **BOOTLOOP** — confirmed HyperOS 2 (user barthmania) |
| `com.xiaomi.market` | **BOOTLOOP** — requires Xiaomi signature |
| `com.miui.daemon` | **BOOTLOOP RISK** — system-level telemetry; `/system/xbin/mqsasd` dependency |
| `com.miui.powerkeeper` | **SOFT BRICK on Redmi Pad** confirmed; risky on other tablets |
| `com.miui.miwallpaper` | Breaks Themes app and wallpaper application if disabled |
| `com.miui.personalassistant` | Breaks widget picker on HyperOS 3 (Xiaomi 17 Pro) |
| `com.xiaomi.aicr` | Breaks wallpaper layer detection — non-ending "detecting layers" |
| `com.miui.accessibility` | Breaks read-aloud and some accessibility features |

---

### A4. HyperOS-Specific Packages (vs MIUI 14)

**Key finding**: HyperOS 1.0 and 2.0 still use the **`com.miui.*`** namespace for most packages. HyperOS did not introduce a wholesale `com.miui.hyper.*` namespace; instead it layered UI changes and some new system services on top of MIUI 14 internals.

Specific observations from the HyperOS 2.0 debloating thread (confirmed devices: Xiaomi 15, Poco X7 Pro, Poco F7):
- `com.miui.*` packages persist in HyperOS 2.0 unchanged from MIUI 14
- New packages introduced in HyperOS context include:
  - `com.miui.settings.rro.device.type.overlay` — device type overlay (safe to remove)
  - `com.miui.miwallpaper.overlay` / `com.miui.miwallpaper.overlay.customize` — wallpaper customization overlays (safe)
  - `com.miui.wallpaper.overlay` / `com.miui.wallpaper.overlay.customize` — safe
  - `com.miui.global.packageinstaller` — global package installer variant (safe, distinct from `com.miui.packageinstaller` which is risky)
- HyperOS 2.0 introduced tighter bootloader unlock restrictions (community approval system) but core package structure is inherited from MIUI 14

Source: https://xdaforums.com/t/hyperos-2-0-debloating-guide-bloatware-list.4728062/page-2

---

## SECTION B — MIUI Power/Thermal Peculiarities

### B1. MIUI Thermal Profiles and Sysfs Interaction

MIUI implements a **dynamic thermal profile switching system** that overrides standard kernel thermal sysfs controls:

- MIUI maintains named thermal profiles stored as `.conf` files (undocumented proprietary format)
- Profile names: **"Evaluation"** (least aggressive, used for benchmarks), **"Default"**, plus dynamic profiles per-app
- MIUI dynamically switches thermal profiles based on the foreground app — it underclocks CPU through thermal profile changes, not directly via frequency governors
- The **Evaluation profile** disables dynamic throttling and prevents CPU underclocking
- A Magisk module forcing Evaluation profile showed idle temps of ~39–42°C vs ~35–37°C for "Thermal Config Changer" app — both improve on stock

**Conflict with standard sysfs thermal control**: Because MIUI switches thermal config at the framework level (not via standard `/sys/class/thermal/` sysfs entries), root modules writing to sysfs thermal zones may be **overridden** by MIUI's thermal daemon within seconds.

Source: https://xdaforums.com/t/mod-magisk-force-evaluation-thermal-profile-disable-dynamic-thermal-profiles.3912632/  
Source: https://android.googlesource.com/kernel/msm/+/android-7.1.0_r0.2/Documentation/thermal/sysfs-api.txt

**Strategy for root modules**: Target the **thermal config files** or use `settings put global` commands to influence MIUI's thermal framework layer, rather than relying solely on kernel-level thermal sysfs writes (which MIUI will fight back).

---

### B2. MIUI Battery Saver Modes — Settings Fingerprints

MIUI/HyperOS battery saver is primarily controlled through Settings → Battery → App Battery Saver. The relevant `settings` database keys observed:

- `Settings > Battery > App battery saver > [App] > No restriction` — maps to per-app battery mode
- `Settings > Additional Settings > Battery & Performance > Manage apps' battery usage > Background Settings` — the global aggressiveness knob
- Developer Settings: **"MIUI Optimization"** toggle — affects background process management (distinct from PowerKeeper)

**Note**: No single publicly documented sysfs path or `settings` key acts as a master "MIUI battery saver mode" flag. The aggressive killing is distributed across PowerKeeper + Settings + Memory Management.

Source: https://dontkillmyapp.com/xiaomi (Xiaomi rated 5/5 🐞 worst tier for background killing)

---

### B3. MIUI Background App Killing — Root Module Conflict

MIUI/HyperOS is rated **worst tier (5/5)** for aggressive background process killing.

**Key knobs (accessible without root)**:
- Per-app: `Settings > Battery > App Battery Saver > [App]` → **No restriction**
- Per-app autostart: `Settings > Apps > [App] > App permissions > Background autostart` (MIUI 14+)
- Battery lock in recents: long-press app in Recents → padlock icon

**Root-relevant findings**:
- `com.miui.powerkeeper` is the primary background app killer service
- Removing it restores "flagship-like" fluidity but on **Redmi Pad causes soft brick**
- Disabling (not uninstalling) is safer: `pm disable-user --user 0 com.miui.powerkeeper`
- **Conflict pattern**: if a root module sets `vm.dirty_ratio`, OOM parameters, or process priorities, PowerKeeper may **reset them** when it fires its own kill cycles
- **Recommended co-existence approach**: Revoke PowerKeeper's permissions (especially battery and autostart permissions) via ADB rather than killing it; or use `settings put global activity_manager_constants max_cached_processes=X` from service.sh

Source: https://xdaforums.com/t/psa-com-miui-powerkeeper-acts-like-a-malware-remove-it-trough-adb-for-increased-performance.4514455/  
Source: https://dontkillmyapp.com/xiaomi

---

### B4. Joyose (`com.xiaomi.joyose`) — Role and Interaction

**Package**: `com.xiaomi.joyose`  
**Functions**:
- Internal daemon managing **performance and thermal stability** during gaming
- Manages CPU/GPU throttling in game mode
- Collects data for Xiaomi's game performance analytics
- Without Joyose: **more wattage and heat** during gaming (confirmed by Poco F6 users)

**Safe to remove for non-gamers**: Yes — recoverable via ADB. Removing causes overheating in games because the thermal balancing logic is gone.  
**For a battery-saving module**: Leave Joyose intact (it helps with thermal management in games). Instead, restrict its data-upload behavior by revoking network permissions.  
**Package is listed as "safe" in the main debloat gist**, but the Poco F6 community reports game heating issues post-removal.

Source: https://duniagames.co.id/discover/article/apa-itu-joyose-di-hp-xiaomi-dan-kenapa-banyak-yang-matiin-ya/en  
Source: https://gist.github.com/mcxiaoke/ade05718f590bcd574b807c4706a00b1  
Source: https://www.reddit.com/r/PocoPhones/comments/1ivi1rc/

---

### B5. PowerKeeper (`com.miui.powerkeeper`) — Safe Co-existence

**What it does**:
- Aggressively kills background apps with negligible actual battery benefit
- Controls device power profiles and voltage scaling
- Interacts with charging control at framework level

**Safe co-existence strategies for root modules** (in priority order):
1. **Revoke permissions** via `pm revoke com.miui.powerkeeper android.permission.CHANGE_NETWORK_STATE` and battery permissions — neuters data upload but preserves core function
2. **Restrict background** via `Settings > Apps > PowerKeeper > Battery > No background activity` — reduces how often it fires kills
3. **Disable** (`pm disable-user --user 0 com.miui.powerkeeper`) — works on most phones but **bricks Redmi Pad** — test on target device class
4. **DO NOT uninstall** — harder to recover, may cause boot issues on tablet SKUs

Source: https://xdaforums.com/t/psa-com-miui-powerkeeper-acts-like-a-malware-remove-it-trough-adb-for-increased-performance.4514455/  
Source: https://github.com/0x192/universal-android-debloater/issues/913

---

### B6. MIGT / MI Game Turbo

**Package**: The game turbo system lives within the MIUI Security Center and related services; pure MIGT is `com.xiaomi.gamecenter.sdk.service` (safe to remove if not gaming) combined with `com.xiaomi.migameservice`.

**Thermal interaction**: Game Turbo boosts CPU/GPU clocks when a recognized game launches, which conflicts with a battery-saving module trying to cap frequencies. Root modules should **whitelist Game Turbo's trigger packages** or simply check if a gaming app is in the foreground before applying frequency caps.

Source: https://www.reddit.com/r/PocoPhones/comments/1ivi1rc/ (Joyose/MIGT interaction)

---

## SECTION C — HyperOS Module Gotchas

### C1. HyperOS SELinux Enforcement

- HyperOS maintains **SELinux in Enforcing mode** (standard for Android 12+)
- KernelSU loads `sepolicy.rule` during `post-fs-data` stage — this works on HyperOS provided the rules are syntactically correct
- **Known issue**: SELinux caused KernelSU module failures on devices running Android 10 (not patching correctly); fixed in KernelSU v0.6.9+  
  Source: https://github.com/tiann/KernelSU/discussions/955
- **Reported issue**: On Xiaomi HyperOS, KernelSU modules controlling CPU frequencies were overridden by HyperOS's own scheduling daemon. This is not an SELinux issue per se but a userspace contention issue ("HyperOS keeps doing whatever it wants, it suddenly raises and lowers frequencies, and it doesn't accept my frequencies" — XDA tag thread)
- **Recommendation**: Use `sepolicy.rule` with targeted rules; avoid setting SELinux to Permissive (defeats the purpose and Magisk 26.4+ dropped non-SELinux device support)

Source: https://xdaforums.com/tags/kernelsu/  
Source: https://github.com/tiann/KernelSU/discussions/955

---

### C2. HyperOS Kernel Versions and GKI 2.0 Compatibility

| Device Generation | Typical Kernel | GKI 2.0? | KernelSU Mode |
|---|---|---|---|
| Xiaomi 14 / 14 Ultra | 5.15.x (android14-5.15) | ✅ Yes | LKM via `init_boot.img` patch |
| Xiaomi 15 / 15 Ultra | 6.6.x (android15-6.6) | ✅ Yes | LKM via `init_boot.img` patch |
| Xiaomi 13 series | 5.15.x | ✅ Yes | LKM via `boot.img` or `init_boot.img` |
| Redmi Note 13 Pro+ (4G) | 4.19.x | ❌ Non-GKI | KernelSU via custom kernel build only |
| Older Redmi/Poco (SM6150, SM4250) | 4.14/4.9 | ❌ Non-GKI | KernelSU via unofficial ports |

**Key rule**: KernelSU officially supports **GKI Linux kernels 5.10+**. For non-GKI devices, use unofficial forks (e.g., KernelSU Next) or device-specific custom kernels.

For GKI 2.0 devices: two LKM installation modes:
1. **`boot.img` replacement** — official KernelSU GKI boot image flashed via fastboot
2. **`init_boot.img` patch** — Manager app patches `init_boot.img`, works on Android 13+ GKI devices

Source: https://kernelsu.org/guide/installation.html  
Source: https://kernelsu.org/guide/faq.html  
Source: https://github.com/fynks/awesome-kernelsu

---

### C3. Known HyperOS Module Incompatibilities

1. **Frequency/Governor modules**: HyperOS's scheduler daemon actively fights external governor changes. Modules setting CPU frequencies via `/sys/devices/system/cpu/cpuX/cpufreq/scaling_max_freq` are routinely overridden.
2. **DenyList / HyperOS MagiskHide**: HyperOS Magisk DenyList issue — Magisk DenyList couldn't recognize apps on HyperOS; fix is granting `access list of installed apps` permission to Magisk.  
   Source: https://xdaforums.com/t/solved-denylist-doesnt-recognize-any-apps-xiaomi-hyperos.4667644/
3. **HyperUnlocked module**: Confirmed to work on all MIUI/HyperOS devices but some features unavailable depending on device model. Requires v2.0.0+ for face unlock fixes.  
   Source: https://modules.kernelsu.org/module/HyperUnlocked/
4. **SUSFS + KernelSU Next**: Works in LKM (GKI2) mode; boot loops reported when kernel patching is incorrect.  
   Source: https://xdaforums.com/t/kernelsu-next-and-susfs.4781694/

---

### C4. MIUI Boot Animation / Recovery Behavior with Modules

- **KernelSU Safe Mode**: Volume Down key pressed **3+ times consecutively** after first boot screen → all modules disabled. Volume key listener window closes at `on_post_fs_data` — fast-booting HyperOS devices may miss this narrow window.
- **`initrc/` module scripts**: Even in KernelSU Safe Mode, `.rc` files injected via a module's `initrc/` directory **still execute**. Modules should not rely on Safe Mode to suppress initrc-injected services.
- **MIUI Recovery**: MIUI does not ship TWRP by default; recovery-mode module management must use `fastboot` + ADB or KernelSU CLI (`ksud module disable <id>`).
- **Boot animation stuck**: If a module's `post-fs-data.sh` script hangs, boot times out after **10 seconds** and proceeds. If `service.sh` hangs, boot continues (non-blocking). If `initrc/` injects a bad service, boot animation may loop — must use fastboot rescue.
- **Recovery rescue** (from kernelsu.org):
  ```bash
  fastboot boot twrp.img
  adb shell mount /data
  adb shell rm -rf /data/adb/modules/<modid>   # or add 'disable' file
  ```

Source: https://kernelsu.org/guide/rescue-from-bootloop.html  
Source: https://kernelsu.org/guide/module.html

---

## SECTION D — Safety Patterns for Root Modules

### D1. Probe-Before-Write Pattern

Never write to a sysfs path blindly. Always check:
1. The path **exists**
2. The path is **writable**
3. Optionally: read the current value to confirm it's what you expect

```sh
# Canonical probe-before-write pattern
SYSFS_PATH="/sys/class/power_supply/battery/charge_full_design"

if [ -f "$SYSFS_PATH" ] && [ -w "$SYSFS_PATH" ]; then
    CURRENT_VAL=$(cat "$SYSFS_PATH" 2>/dev/null)
    [ -n "$CURRENT_VAL" ] && echo "NEW_VALUE" > "$SYSFS_PATH"
else
    # Log and skip — do not error out
    echo "$(date): $SYSFS_PATH not writable, skipping" >> /data/adb/modules/MODID/logs/skip.log
fi
```

**Why this matters**: On MIUI/HyperOS, some paths exist but are not writable even with root (kernel permission bits or SELinux deny). The ACC project automatically blacklists unwritable paths in `/data/adb/vr25/acc-data/logs/write.log`.

Source: https://github.com/VR-25/acc (ACC Advanced Charging Controller)

---

### D2. Revert-on-Boot Pattern

Save original values before modification; restore them if a `disable` flag file exists.

```sh
# service.sh — revert-on-boot pattern
MODDIR="/data/adb/modules/battery_saver"
ORIG_DIR="$MODDIR/orig"
mkdir -p "$ORIG_DIR"

apply_setting() {
    local path="$1" new_val="$2" orig_file="$ORIG_DIR/$(echo $path | tr '/' '_')"
    [ -f "$path" ] || return 1
    # Save original if not yet saved
    [ -f "$orig_file" ] || cat "$path" > "$orig_file" 2>/dev/null
    echo "$new_val" > "$path" 2>/dev/null
}

revert_setting() {
    local path="$1" orig_file="$ORIG_DIR/$(echo $path | tr '/' '_')"
    [ -f "$orig_file" ] && cat "$orig_file" > "$path" 2>/dev/null
}

# If disable file exists, revert all and exit
if [ -f "$MODDIR/disable" ]; then
    revert_setting "/sys/module/msm_thermal/parameters/enabled"
    # ... revert others
    exit 0
fi

# Otherwise apply settings
apply_setting "/sys/module/msm_thermal/parameters/enabled" "Y"
```

---

### D3. Disable Flag Convention in KernelSU/Magisk

**Both KernelSU and Magisk** use the same file-based module state flags:

| File | Location | Effect |
|---|---|---|
| `disable` | `/data/adb/modules/[modid]/disable` | Module disabled on next boot; scripts not executed |
| `remove` | `/data/adb/modules/[modid]/remove` | Module uninstalled on next reboot |
| `skip_mount` | `/data/adb/modules/[modid]/skip_mount` | OverlayFS not mounted; scripts still run |

**How the disable flag works**:
- KernelSU: `ksud` checks for the `disable` file during early boot. If present, module's `post-fs-data.sh`, `service.sh`, `boot-completed.sh`, and OverlayFS mount are all **skipped**.
- **Exception**: `initrc/` injected services still execute even in disabled state — do not put critical safety controls in `initrc/`.
- Magisk: identical convention — the disable file prevents loading. Safe Mode (volume-up during boot) creates disable files for all modules automatically.

**KernelSU Safe Mode** additionally accepts:
```bash
ksud module disable <modid>   # Creates disable file programmatically
```

Source: https://kernelsu.org/guide/module.html  
Source: https://kernelsu.org/guide/rescue-from-bootloop.html

---

### D4. Bootloop Detection Patterns in service.sh

**Method 1 — Uptime Threshold Check** (simplest):
```sh
# In service.sh — if boot completed quickly (uptime < 60s), we're in a reboot loop
UPTIME=$(cut -d. -f1 /proc/uptime)
if [ "$UPTIME" -lt 60 ]; then
    echo "Short uptime $UPTIME s — possible bootloop, skipping aggressive settings" \
        >> /data/adb/modules/MODID/logs/boot.log
    exit 0
fi
```

**Method 2 — Boot Count / Marker File** (YetAnotherBootloopProtector pattern):
```sh
# Count consecutive fast boots
BOOTMARK_DIR="/data/adb/modules/MODID/bootmarks"
mkdir -p "$BOOTMARK_DIR"
MARK_COUNT=$(ls "$BOOTMARK_DIR" | wc -l)

if [ "$MARK_COUNT" -ge 3 ]; then
    # Suspected bootloop — disable self
    touch "/data/adb/modules/MODID/disable"
    rm -f "$BOOTMARK_DIR/"*
    exit 1
fi

# Create a boot marker; remove it on clean boot completion
MARKER="$BOOTMARK_DIR/boot_$(date +%s)"
touch "$MARKER"

# Wait for boot completion (max 120s)
WAITED=0
while [ "$WAITED" -lt 120 ]; do
    BOOT_DONE=$(getprop sys.boot_completed 2>/dev/null)
    [ "$BOOT_DONE" = "1" ] && break
    sleep 5
    WAITED=$((WAITED + 5))
done

if [ "$BOOT_DONE" = "1" ]; then
    rm -f "$MARKER"   # Clean boot — remove marker
else
    exit 1   # Boot didn't complete in 120s
fi
```

**YetAnotherBootloopProtector thresholds** (reference implementation):
- 3 failed boots → disable all modules
- 2-minute boot timeout
- SystemUI inactive > 25 seconds → intervention
- Source: https://github.com/Magisk-Modules-Alt-Repo/YetAnotherBootloopProtector

**Best-practice note**: `service.sh` runs **non-blocking** (boot continues regardless). Any bootloop caused by module scripts must be in `post-fs-data.sh` (10-second timeout) or `initrc/` injection. Design defensively for both.

---

### D5. Dangerous Operations — Hardware Damage Risks

| Operation | Risk Level | Notes |
|---|---|---|
| Writing **charging voltage > 4300 mV** | 🔴 HIGH | Can damage Li-ion cells; hard cap in ACC at 4300 mV |
| Writing **charging voltage ≤ 4200 mV** | 🟡 LOW | ACC-safe; SoC deviation possible; self-corrects when default restored |
| **Disabling thermal throttle entirely** | 🔴 HIGH | CPU/GPU sustained at TDP max → thermal runaway risk on Snapdragon; causes permanent SoC damage if sustained |
| **Setting current > device max** | 🟢 SAFE | Device draws only what it can handle; hardware PMIC limits protect physically |
| **Overclocking CPU/GPU** | 🔴 HIGH | Requires custom kernel; can cause SoC damage and void warranty |
| Removing **shutdown_capacity < 5%** | 🟡 MEDIUM | Risk of over-discharge damage to Li-ion cells |
| Writing bad thermal config files | 🔴 HIGH | Can cause immediate thermal runaway or boot failure |

**Known ACC/Xiaomi-specific hardware risk**:  
> "Xiaomi/Poco X3 Pro: faulty PMIC can be triggered by ACC, blocking charging — keep battery above shutdown threshold"  
> Source: https://github.com/VR-25/acc

---

### D6. Recommended Charging Voltage and Current Safety Limits

Based on the ACC project (most comprehensive Android charging control source):  
Source: https://github.com/VR-25/acc

| Parameter | Safe Min | Safe Max | Recommended for Longevity |
|---|---|---|---|
| Charging voltage | 3700 mV | **4200 mV** (hard safe cap) | **4050–4100 mV** (day use) / 3900 mV (overnight) |
| Charging current | 0 mA | 9999 mA (hardware-limited) | **500–1000 mA** for battery longevity |
| Temperature cooldown threshold | — | — | **45°C** (cooldown start) |
| Temperature pause threshold | — | — | **50°C** (charging pause) |
| Temperature resume threshold | — | — | **40°C** (charging resume) |
| System shutdown threshold | — | — | **55°C** |
| Capacity pause (upper limit) | — | — | **80%** (longevity) |
| Capacity resume (lower limit) | — | — | **20–30%** |

**Critical note on voltage limiting**: Voltage control is **"exceptionally rare"** at kernel level — most Android devices do not expose a writable voltage sysfs node. Limiting **current** (via sysfs `current_max` or `constant_charge_current_max`) is **universally safe** and works on far more devices. Always prefer current-based control over voltage-based control.

Relevant sysfs paths for charging control (device-dependent):
```
/sys/class/power_supply/battery/charging_enabled      (0/1)
/sys/class/power_supply/battery/voltage_max           (µV)
/sys/class/power_supply/battery/constant_charge_current_max  (µA)
/sys/class/power_supply/bms/voltage_max               (µV, alt)
/proc/mtk_battery_cmd/current_cmd                     (MTK devices)
/proc/mtk_battery_cmd/en_power_path                   (MTK devices)
/sys/kernel/fast_charge/force_fast_charge              (0/1)
```

---

## Risks & Unknowns

1. **HyperOS-specific `com.miui.hyper.*` packages**: No confirmed new package namespace unique to HyperOS was found in community sources. HyperOS 2.0 ships with the same `com.miui.*` packages as MIUI 14. If future HyperOS versions introduce new packages, this list will need updating.
2. **PowerKeeper device-specific behavior**: The soft-brick on Redmi Pad is documented but the full list of at-risk tablet SKUs is not. **Always test disable on target hardware class before shipping.**
3. **Thermal sysfs write wins**: On HyperOS, MIUI's thermal daemon actively fights sysfs writes to frequency governors. A module may write a value successfully but have it overridden within milliseconds. No reliable public documentation exists on which sysfs nodes MIUI thermal watches.
4. **`com.miui.daemon` bootloop risk**: Some sources say "disable with caution" and others report no issues. The safest approach is **permission revocation** rather than full disable.
5. **KernelSU LKM + HyperOS OTA**: Flashing OTA updates may overwrite the patched `init_boot.img`, requiring KernelSU re-installation after each update. Modules survive OTA (stored in `/data/adb/modules/`) but root is lost.

---

## Recommendation

For the battery-saver module:

1. **Package management**: Use `pm disable-user --user 0` (never `pm uninstall`) for any package operations; target only the confirmed-safe list in A2. Do NOT touch the bootloop list in A3. For analytics suppression, target `com.miui.analytics`, `com.miui.msa.global`, `com.miui.daemon` (permission revoke only).

2. **PowerKeeper co-existence**: Revoke battery permissions from PowerKeeper rather than disabling it. Write a service.sh routine that checks if the `disable` flag is set and skips all operations if so.

3. **Charging control**: Implement via current limiting (`constant_charge_current_max`) rather than voltage — universally safe and more widely supported. Hard-cap at 80% pause / 20% resume for longevity. If exposing voltage control in UI, cap maximum at 4100 mV.

4. **Bootloop protection**: Implement both uptime-threshold check (exit if uptime < 60s) and 3-marker boot-count pattern in `service.sh`. Never put irreversible hardware writes in `post-fs-data.sh`.

5. **Sysfs safety**: Probe every path before writing; save originals; restore on disable flag detection. Log all write failures to `/data/adb/modules/[modid]/logs/`.

6. **HyperOS/KernelSU**: Target GKI 5.10+ devices with LKM mode. Include `sepolicy.rule` with minimal necessary rules. Do not rely on `initrc/` for anything that must be suppressible via Safe Mode.

---

## Sources Index

| # | URL | Topic |
|---|---|---|
| 1 | https://gist.github.com/mcxiaoke/ade05718f590bcd574b807c4706a00b1 | MIUI 13/14 bloatware list (2024-08-16) |
| 2 | https://xdaforums.com/t/hyperos-2-0-debloating-guide-bloatware-list.4728062/ | HyperOS 2.0 debloating guide |
| 3 | https://www.xda-developers.com/disable-system-app-bloatware-android/ | pm disable-user vs pm disable technical diff |
| 4 | https://kernelsu.org/guide/module.html | KernelSU module structure, disable flag |
| 5 | https://kernelsu.org/guide/rescue-from-bootloop.html | KernelSU bootloop rescue, safe mode |
| 6 | https://github.com/Magisk-Modules-Alt-Repo/YetAnotherBootloopProtector | Bootloop detection patterns |
| 7 | https://github.com/VR-25/acc | Advanced Charging Controller safety limits |
| 8 | https://xdaforums.com/t/psa-com-miui-powerkeeper-acts-like-a-malware-remove-it-trough-adb-for-increased-performance.4514455/ | PowerKeeper deep dive |
| 9 | https://dontkillmyapp.com/xiaomi | MIUI background kill aggressiveness |
| 10 | https://ximitime.com/what-is-miui-daemon-in-xiaomi-hyperos-and-how-to-disable-it-13303/ | MiuiDaemon detailed analysis |
| 11 | https://duniagames.co.id/discover/article/apa-itu-joyose-di-hp-xiaomi-dan-kenapa-banyak-yang-matiin-ya/en | Joyose role analysis |
| 12 | https://xdaforums.com/t/mod-magisk-force-evaluation-thermal-profile-disable-dynamic-thermal-profiles.3912632/ | MIUI thermal profiles |
| 13 | https://kernelsu.org/guide/faq.html | KernelSU GKI compatibility |
| 14 | https://kernelsu.org/guide/installation.html | KernelSU installation modes |
| 15 | https://github.com/fynks/awesome-kernelsu | KernelSU device/mode overview |
| 16 | https://modules.kernelsu.org/module/HyperUnlocked/ | HyperOS KernelSU module compatibility |
| 17 | https://xdaforums.com/t/solved-denylist-doesnt-recognize-any-apps-xiaomi-hyperos.4667644/ | HyperOS Magisk DenyList issue |
| 18 | https://www.gizchina.com/how-to/the-unnecessary-xiaomi-apps-you-can-safely-remove-today | HyperOS bloat list (comprehensive) |
| 19 | https://github.com/tiann/KernelSU/discussions/955 | KernelSU SELinux fix history |
| 20 | https://www.reddit.com/r/PocoPhones/comments/1ivi1rc/ | Joyose/heating community report |
