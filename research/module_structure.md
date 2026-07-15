# Magisk + KernelSU Module Structure Research
**Scope:** Dual-compatible root modules for Android 12+ / GKI 2.0 kernels  
**Sources:** Official KernelSU docs, Magisk docs, MMRL GitHub, APatch docs, real module examples  
**Date:** 2025

---

## TL;DR Summary

- **Module home:** `/data/adb/modules/$MODID/` — identical path for both Magisk and KernelSU.
- **module.prop core fields** are identical; KernelSU adds `actionIcon=` and `webuiIcon=` only.
- **KernelSU adds three extra script hooks** Magisk lacks: `post-mount.sh`, `boot-completed.sh`, `late-load.sh`. For Magisk, replicate boot-completed logic in `service.sh` with a `resetprop -w` wait.
- **Mount mechanism differs:** Magisk uses Magic Mount (bind-mount, built-in). KernelSU delegates to pluggable metamodules using OverlayFS — module authors must warn KSU users that a metamodule (e.g., `meta-overlayfs`) is required for any `system/` modifications.
- **Runtime detection** is reliable: check the `$KSU` env var in scripts (set to `true` inside KernelSU), `$APATCH` for APatch; absence → Magisk.
- **MMRL extensions** live in `common/repo.json` (or the MMRL repo's `track.json`); no extra `module.prop` fields are needed for MMRL — all MMRL metadata is in those sidecar files.

---

## 1. Module Directory Structure

```
/data/adb/modules/$MODID/
├── module.prop           ← REQUIRED: metadata
├── system/               ← Optional: files overlaid onto /system
│   ├── vendor/
│   ├── product/
│   └── system_ext/
├── zygisk/               ← Magisk only: Zygisk native libraries
│   ├── arm64-v8a.so
│   ├── armeabi-v7a.so
│   └── unloaded          ← marks libs as incompatible if present
├── webroot/              ← KernelSU (+ MMRL WebUI): served in-app via WebView
│   └── index.html        ← REQUIRED entry point if webroot/ exists
├── skip_mount            ← If present: system/ is NOT mounted (both)
├── disable               ← If present: module is disabled (both)
├── remove                ← If present: module removed on next reboot (both)
├── post-fs-data.sh       ← Blocking pre-Zygote stage (both)
├── post-mount.sh         ← KernelSU only: after OverlayFS mounts
├── service.sh            ← Non-blocking late_start service stage (both)
├── boot-completed.sh     ← KernelSU only: after BOOT_COMPLETED broadcast
├── late-load.sh          ← KernelSU late-load mode only
├── action.sh             ← Both (Magisk ≥ v28.0, KernelSU): action button
├── uninstall.sh          ← Runs when manager removes the module (both)
├── system.prop           ← Properties loaded via resetprop (both)
├── sepolicy.rule         ← Custom SELinux rules (both)
├── initrc/               ← KernelSU only: .rc files injected into init.rc
│   └── myservice.rc
├── vendor                ← Auto-symlink → system/vendor (both)
├── product               ← Auto-symlink → system/product (both)
└── system_ext            ← Auto-symlink → system/system_ext (both)
```

**Installer ZIP structure (for both managers):**
```
module.zip
├── META-INF/com/google/android/
│   ├── update-binary     ← must be module_installer.sh (renamed); recovery install
│   └── updater-script    ← must contain only the string: #MAGISK
├── customize.sh          ← optional
└── ... (module files)
```

---

## 2. module.prop — Every Field

### Core Fields (identical for Magisk and KernelSU)

```properties
id=my_module_id
name=My Module Name
version=v1.0.0
versionCode=100
author=AuthorName
description=One-line description shown in manager UI
updateJson=https://example.com/update.json
```

**Field rules:**
| Field | Constraint |
|---|---|
| `id` | Must match `^[a-zA-Z][a-zA-Z0-9._-]+$`. Never change after publishing. |
| `versionCode` | Integer only. Used for update comparison. |
| `updateJson` | Optional URL. Points to JSON for manager update checks. |
| All fields | Single-line strings. **UNIX LF line endings only** (no CR+LF). |

**updateJson payload format:**
```json
{
  "version": "v1.0.1",
  "versionCode": 101,
  "zipUrl": "https://example.com/module.zip",
  "changelog": "https://example.com/changelog.md"
}
```

### KernelSU-Specific Fields (optional)

```properties
actionIcon=icon/action.png    # Icon for action button (relative to MODDIR)
webuiIcon=icon/webui.png      # Icon for WebUI button in KernelSU manager
```

> **Note:** In KernelSU, `MAGISK_VER_CODE` is hardcoded to `25200` and `MAGISK_VER` to `v25.2`. Do NOT use these to detect KernelSU — they are fake compatibility shims.

---

## 3. customize.sh — Install Hooks

### Position & Execution Context
- Placed in **ZIP root** (not the module directory).
- **Sourced** (not executed) by the module installer after files are extracted and default permissions/SELinux context applied.
- Runs in BusyBox `ash` with Standalone Mode enabled.
- **Do NOT call `exit`** at end; do NOT add a file named `install.sh`.

### SKIPUNZIP

```sh
SKIPUNZIP=1    # If set, skip all default extraction; script must handle everything manually
```

### Variables Available in customize.sh

| Variable | KernelSU | Magisk | Description |
|---|---|---|---|
| `KSU` | `true` | (not set) | Primary detection flag |
| `KSU_VER` | e.g. `v1.0.0` | — | KernelSU version string |
| `KSU_VER_CODE` | int | — | KernelSU userspace version code |
| `KSU_KERNEL_VER_CODE` | int | — | KernelSU kernel-space version code |
| `KSU_RUNTIME_MODE` | `built-in`/`lkm`/`late-load` | — | How KernelSU was loaded |
| `KSU_UAPI_VER` | int | — | UAPI version for compat checks |
| `APATCH` | — | — | Set to `true` in APatch |
| `MAGISK_VER` | `v25.2` (fake) | e.g. `v27.0` | Magisk version string |
| `MAGISK_VER_CODE` | `25200` (fake) | e.g. `27000` | Magisk version code |
| `BOOTMODE` | `true` | `true` (app install) | Whether installing via manager app |
| `MODPATH` | path | path | Where module files should be written |
| `TMPDIR` | path | path | Temp storage |
| `ZIPFILE` | path | path | Path to the installer ZIP |
| `ARCH` | `arm`/`arm64`/`x86`/`x64` | + `riscv64` | CPU architecture |
| `IS64BIT` | bool | bool | True if arm64/x64(/riscv64) |
| `API` | int | int | Android API level |
| `MMRL` | — | — | Non-empty if running inside MMRL |

### Available Functions

```sh
ui_print "<message>"
    # Print to installer console

abort "<message>"
    # Print error and terminate installation (use instead of exit 1)

set_perm <target> <owner> <group> <permission> [context]
    # Default context: u:object_r:system_file:s0
    # Runs chown + chmod + chcon

set_perm_recursive <directory> <owner> <group> <dirperm> <fileperm> [context]
    # Applies set_perm recursively
```

### REMOVE and REPLACE Variables

```sh
# REMOVE: creates character device nodes (c 0 0) to delete system files
REMOVE="
/system/app/Bloatware
/system/fonts/Roboto.ttf
"

# REPLACE: replaces entire directory (Magisk creates .replace; KernelSU sets OverlayFS opaque xattr)
REPLACE="
/system/app/YouTube
"
```

> ⚠️ **Compatibility note:** Magisk uses `.replace` files for directory replacement. KernelSU uses `setfattr -n trusted.overlay.opaque -v y`. Both handle the `REPLACE` variable automatically; do NOT manually create `.replace` files for KernelSU modules.

---

## 4. Boot Scripts

### Execution Stages and Timing

| Script | Manager | Stage | Blocking | Notes |
|---|---|---|---|---|
| `post-fs-data.sh` | Both | post-fs-data | **YES** — 10s (KSU) / 40s (Magisk) timeout | Before modules mount; before Zygote. Use sparingly. |
| `post-mount.sh` | KernelSU only | After OverlayFS mount | No | Run logic that needs mounted /system files |
| `service.sh` | Both | late_start service | No | Recommended default; parallel with boot |
| `boot-completed.sh` | KernelSU only | After BOOT_COMPLETED | No | Equivalent of am broadcast BOOT_COMPLETED |
| `late-load.sh` | KernelSU late-load mode only | Before OverlayFS mount | — | Replaces post-fs-data.sh when `KSU_LATE_LOAD=1` |
| `action.sh` | Both (Magisk ≥ v28.0) | User-triggered | No | Runs on Action button tap in manager UI |
| `uninstall.sh` | Both | Module removal | — | Cleanup on uninstall |

### ⚠️ Critical Warning: Do NOT use `setprop` in post-fs-data.sh
```sh
# WRONG — will deadlock boot:
setprop my.prop value

# CORRECT — use resetprop:
resetprop -n my.prop value
```

### General Script Directories (not module-specific)

| Directory | Stage | Notes |
|---|---|---|
| `/data/adb/post-fs-data.d/` | post-fs-data | Both |
| `/data/adb/service.d/` | late_start service | Both |
| `/data/adb/post-mount.d/` | post-mount | KernelSU only |
| `/data/adb/boot-completed.d/` | boot-completed | KernelSU only |
| `/data/adb/late-load.d/` | late-load | KernelSU only |

Files in these dirs must be `chmod +x`. Modules must NOT add scripts here during installation.

---

## 5. Boot-Completed Hooks: KernelSU vs Magisk

### KernelSU — Native `boot-completed.sh`
KernelSU fires this script after the `ACTION_BOOT_COMPLETED` broadcast is received. Non-blocking. Placed at module root.

```sh
# /data/adb/modules/$MODID/boot-completed.sh
MODDIR=${0%/*}
# Safe to use fully-booted system here
am start -a android.intent.action.MAIN ...
```

### Magisk — Simulate Boot-Completed in `service.sh`
Magisk has **no** `boot-completed.sh`. The standard pattern is to wait in `service.sh`:

```sh
# /data/adb/modules/$MODID/service.sh
MODDIR=${0%/*}

# Wait for BOOT_COMPLETED (blocks this script only, not boot)
until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 3
done

# Also wait for package manager to be ready
until [ -d /sdcard ]; do
    sleep 1
done

# Now execute post-boot logic
/system/bin/sh "$MODDIR/post_boot_logic.sh"
```

> Official Magisk docs also mention: `resetprop -w sys.boot_completed 0` as a wait mechanism.

### Dual-Compatible Pattern

```sh
# boot-completed.sh  (KernelSU — runs automatically)
# service.sh         (Magisk — runs, waits for boot_completed internally)

# In service.sh — runs on BOTH, but add boot wait for Magisk:
MODDIR=${0%/*}

if [ "$KSU" != "true" ]; then
    # Magisk: wait for boot completion
    until [ "$(getprop sys.boot_completed)" = "1" ]; do
        sleep 3
    done
fi

# Your post-boot logic here (runs in KSU immediately if already booted,
# or after wait on Magisk)
```

---

## 6. webroot/ Directory

| Attribute | Detail |
|---|---|
| **Location** | `$MODDIR/webroot/` (module root) |
| **Entry point** | `webroot/index.html` — **required** |
| **Who serves it** | KernelSU Manager app, via internal **WebView** (no HTTP server/port) |
| **How accessed** | User taps WebUI icon in KernelSU Manager module list |
| **module.prop opt-in** | `webuiIcon=icon/webui.png` (optional) — shows icon; presence of `webroot/` is sufficient |
| **Permissions** | KernelSU sets SELinux context automatically at install — **do NOT manually chmod/chcon webroot/** |
| **Magisk support** | Native Magisk does **not** serve webroot/. MMRL app supports it on both Magisk and KernelSU. |
| **JS API** | npm package `kernelsu` — `import { exec } from 'kernelsu'` — for shell exec from WebUI |
| **Minimum structure** | `module.prop` + `webroot/index.html` |

**MMRL WebUI X:** MMRL provides its own WebUI framework (called "WebUI X") that can serve a module's `webroot/` on both Magisk and KernelSU installations, making the WebUI accessible when using MMRL regardless of root manager. Documentation: `https://github.com/MMRLApp/MMRL/tree/master/docs/WEBUI`.

---

## 7. Runtime Root Solution Detection

### Detection Logic (Shell — for scripts and customize.sh)

```sh
#!/system/bin/sh
# Reliable runtime detection of active root solution
# Works in: customize.sh, post-fs-data.sh, service.sh, boot-completed.sh, action.sh

detect_root() {
    if [ -n "$KSU" ]; then
        # KernelSU or KernelSU Next
        # KSU_VER_CODE >= 20000 indicates KernelSU Next
        if [ -n "$KSU_VER_CODE" ] && [ "$KSU_VER_CODE" -ge 20000 ] 2>/dev/null; then
            ROOT_MANAGER="KernelSU-Next"
        else
            ROOT_MANAGER="KernelSU"
        fi
        ROOT_VER="$KSU_VER"
        ROOT_VER_CODE="$KSU_VER_CODE"
        IS_KSU=true
    elif [ -n "$APATCH" ]; then
        ROOT_MANAGER="APatch"
        ROOT_VER="$APATCH_VER"
        ROOT_VER_CODE="$APATCH_VER_CODE"
        IS_KSU=false
    else
        # Fallback: Magisk (or Kitsune Mask / Magisk Delta)
        ROOT_MANAGER="Magisk"
        ROOT_VER="$MAGISK_VER"
        ROOT_VER_CODE="$MAGISK_VER_CODE"
        IS_KSU=false
    fi
}

detect_root
ui_print "- Running under: $ROOT_MANAGER $ROOT_VER"
```

### Check for metamodule (KernelSU — needed for system/ mounting)

```sh
check_metamodule() {
    if [ "$IS_KSU" = true ]; then
        METAMODULE_FOUND=false
        # Check meta-overlayfs (most common)
        if [ -d "/data/adb/modules/meta-overlayfs" ] && \
           [ ! -f "/data/adb/modules/meta-overlayfs/disable" ]; then
            METAMODULE_FOUND=true
        fi
        # Check any module with metamodule=1 in module.prop
        for meta_dir in /data/adb/modules/*/; do
            if [ -f "${meta_dir}module.prop" ]; then
                if grep -q "metamodule=1" "${meta_dir}module.prop" 2>/dev/null; then
                    if [ ! -f "${meta_dir}disable" ]; then
                        METAMODULE_FOUND=true
                    fi
                fi
            fi
        done
        if [ "$METAMODULE_FOUND" = false ]; then
            ui_print "⚠ WARNING: No metamodule found. System file modifications will NOT work on KernelSU."
            ui_print "  Install meta-overlayfs or Hybrid Mount and reboot, then reinstall."
        fi
    fi
}
```

### Alternative Filesystem-Level Detection (in post-boot scripts)

```sh
# For scripts running outside the installer context (e.g., service.sh)
if [ -d /data/adb/ksu ] || [ -f /data/adb/ksu/version ]; then
    ROOT_MANAGER="KernelSU"
elif [ -d /data/adb/magisk ]; then
    ROOT_MANAGER="Magisk"
elif [ -d /data/adb/ap ]; then
    ROOT_MANAGER="APatch"
fi
```

> **Note:** Directory `/data/adb/ksu` exists in KernelSU installations; `/data/adb/magisk` in Magisk; `/data/adb/ap` in APatch. The env-var method (`$KSU`) is preferred during installation; the filesystem method is needed when env vars are not set (e.g., manually-run scripts).

---

## 8. KernelSU vs Magisk Module System Differences

### Mount Architecture

| Feature | Magisk | KernelSU |
|---|---|---|
| Mount method | **Magic Mount** (bind-mount, built-in to Magisk daemon) | **OverlayFS** via pluggable metamodule (e.g., `meta-overlayfs`, `Hybrid Mount`) |
| Metamodule required | No | **Yes** — if module uses `system/` directory |
| Requires separate install | No | Yes — metamodule must be installed first |
| How files replace system | Bind mounts individual files/dirs | OverlayFS upper layer merges over lower |
| `.replace` file method | ✅ Supported | ❌ Not supported — use `REPLACE` variable instead |
| Delete system file | `mknod filename c 0 0` | Same: `mknod filename c 0 0` |
| Replace directory | Create `.replace` in dir | `setfattr -n trusted.overlay.opaque -v y <dir>` (handled by `REPLACE` var) |

### Script Hooks Availability

| Hook | Magisk | KernelSU |
|---|---|---|
| `post-fs-data.sh` | ✅ (40s timeout) | ✅ (10s timeout) |
| `service.sh` | ✅ | ✅ |
| `post-mount.sh` | ❌ | ✅ |
| `boot-completed.sh` | ❌ | ✅ |
| `late-load.sh` | ❌ | ✅ (late-load mode only) |
| `action.sh` | ✅ (v28.0+) | ✅ |
| `uninstall.sh` | ✅ | ✅ |

### Zygisk

| Feature | Magisk | KernelSU |
|---|---|---|
| Built-in Zygisk | ✅ | ❌ — use ZygiskNext module |
| `zygisk/` directory | ✅ | ❌ |

### BusyBox Locations (informational — do NOT hardcode)

| Manager | BusyBox path |
|---|---|
| KernelSU | `/data/adb/ksu/bin/busybox` |
| Magisk | `/data/adb/magisk/busybox` |
| APatch | `/data/adb/ap/bin/busybox` |

### Other Differences

| Feature | Magisk | KernelSU |
|---|---|---|
| Recovery (TWRP) installation | ✅ Supported | ❌ Not supported |
| initrc injection (`initrc/`) | ❌ | ✅ |
| Module config system (KV store) | ❌ | ✅ (`/data/adb/ksu/modules/$MODID/`) |
| WebUI served in manager | ❌ | ✅ (via WebView) |
| `action.sh` stdout display | Yes (Magisk v28+) | Yes |
| `ui_print` in `action.sh` | ❌ Does NOT work | ✅ Works |

> **On Magisk action.sh**: All output written to **STDOUT** appears in the Magisk app output window. `ui_print` does NOT work in `action.sh` on Magisk (unlike install scripts). Use `echo` instead.

---

## 9. MMRL Module.prop Extensions and Metadata

### MMRL Does NOT Extend module.prop
MMRL does not add extra fields to `module.prop`. All MMRL-specific metadata lives in sidecar files.

### Primary Metadata File: `common/repo.json`

Placed at `common/repo.json` inside the module ZIP/directory. Supports JSON or YAML.

```json
{
  "support": "https://github.com/author/module/issues",
  "donate": "https://ko-fi.com/author",
  "cover": "https://example.com/cover.png",
  "icon": "https://example.com/icon.png",
  "license": "MIT",
  "readme": "https://github.com/author/module/blob/main/README.md",
  "homepage": "https://example.com",
  "screenshots": [
    "https://example.com/screen1.png",
    "https://example.com/screen2.png"
  ],
  "categories": ["Utility", "Battery"],
  "require": ["systemless-hosts"],
  "note": {
    "title": "Warning",
    "message": "Requires a metamodule on KernelSU"
  },
  "manager": {
    "magisk": {
      "min": 25200,
      "devices": [],
      "arch": ["arm64-v8a"],
      "require": []
    },
    "kernelsu": {
      "min": 10672
    },
    "ksunext": {
      "min": 20000
    },
    "apatch": {
      "min": 10000
    }
  },
  "devices": ["SM-A705FN"],
  "arch": ["arm64-v8a"]
}
```

### Field Reference

| Field | Type | Notes |
|---|---|---|
| `support` | URL | Issue tracker link |
| `donate` | URL | Donation link |
| `cover` | URL | Cover image (≤512×512 recommended) |
| `icon` | URL | Square icon, max 512×512px |
| `license` | string | SPDX identifier (e.g., `MIT`, `GPL-3.0`) |
| `readme` | URL | Markdown README URL |
| `homepage` | URL | Project website |
| `screenshots` | string[] | Screenshot image URLs |
| `categories` | string[] | Module categories (see MMRL repo for valid values) |
| `require` | string[] | Module IDs that must be installed; only checked if repo containing those modules is added |
| `note` | object | Alert shown in module card; requires `message` |
| `manager` | object | Per-root-provider constraints (v5.30.40+) |
| `manager.{name}.min` | int | Minimum version code for that manager |
| `devices` | string[] | Supported device model IDs (overrides per-manager devices) |
| `arch` | string[] | Supported CPU architectures |

**Deprecated fields (do NOT use):**
- `category` (string) → replaced by `categories` array
- `root` object (semver syntax) → replaced by `manager.{}.min`
- `note.color` → not supported in MMRL V4+

### Anti-Features (declared in repo's `track.json`, not module files)

Anti-features are declared by the **repository maintainer** in `track.json`, not by the module itself:

```json
"antifeatures": ["Ads", "Tracking", "NSFW"]
```

Valid values: `Ads`, `Tracking`, `NonFreeNet`, `NonFreeAdd`, `NonFreeDep`, `NSFW`, `UpstreamNonFree`, `NonFreeAssets`, `KnownVuln`, `NoSourceSince`, `Obfuscation`, `UnaskedRemoval`, `LLM`

### action.sh (Both Magisk v28+ and KernelSU)

`action.sh` is not MMRL-specific — it's part of both Magisk (v28+) and KernelSU module specs.  
Placed in module root: `/data/adb/modules/$MODID/action.sh`

```sh
#!/system/bin/sh
MODDIR=${0%/*}

# On Magisk: use echo (stdout goes to Magisk UI output window)
# On KernelSU: use ui_print OR echo
echo "Action button pressed!"

# Example: toggle a setting
CONF="$MODDIR/settings.conf"
if grep -q "feature=1" "$CONF" 2>/dev/null; then
    sed -i 's/feature=1/feature=0/' "$CONF"
    echo "Feature DISABLED"
else
    sed -i 's/feature=0/feature=1/' "$CONF"
    echo "Feature ENABLED"
fi
```

> **MMRL installer environment variable:** `$MMRL` is set (non-empty) when running inside MMRL during installation. Use to enable MMRL-specific terminal output commands (`am broadcast -a com.dergoogler.mmrl.CLEAR_TERMINAL`, etc.).

---

## 10. Key Risks and Compatibility Pitfalls

1. **KernelSU metamodule dependency:** Any module that writes to `system/` **will silently do nothing on KernelSU** without a metamodule installed. Always check and warn.
2. **No `.replace` in KernelSU:** Modules that use `.replace` files for directory replacement will break on KernelSU. Use `REPLACE` variable in `customize.sh` for both.
3. **post-fs-data.sh timeout difference:** 10s on KernelSU vs 40s on Magisk. Keep work in this stage minimal.
4. **`ui_print` in action.sh:** Works in KernelSU; does NOT work in Magisk. Use `echo` for cross-compatible output.
5. **MAGISK_VER_CODE is faked in KernelSU** (always `25200`). Never use it to detect KernelSU — always use `$KSU`.
6. **No Zygisk in KernelSU:** Modules that include a `zygisk/` directory will fail on KernelSU without ZygiskNext installed separately.
7. **Recovery installation:** KernelSU modules cannot be flashed via TWRP/custom recovery. Magisk modules can.
8. **Hardcoded BusyBox paths will break:** Never hardcode `/data/adb/magisk/busybox` or `/data/adb/ksu/bin/busybox`. Rely on `$PATH` set by the installer environment.
9. **`webroot/` only served natively by KernelSU Manager.** On Magisk, it requires MMRL app to be the installer/manager. Pure Magisk app doesn't serve WebUI.

---

## 11. Sources

1. KernelSU Module Guide: https://kernelsu.org/guide/module.html
2. KernelSU Module WebUI: https://kernelsu.org/guide/module-webui.html
3. KernelSU vs Magisk Differences: https://kernelsu.org/guide/difference-with-magisk.html
4. Magisk Developer Guides: https://topjohnwu.github.io/Magisk/guides.html
5. Magisk Changelog (action.sh in v28.0): https://topjohnwu.github.io/Magisk/changes.html
6. APatch Module Guide (OverlayFS detail): https://apatch.dev/apm-guide.html
7. MMRL REPO-JSON Documentation: https://github.com/DerGoogler/MMRL/blob/master/docs/REPO-JSON.md
8. MMRL Anti-Features: https://github.com/MMRLApp/MMRL/blob/master/docs/ANTI-FEATURES.md
9. MMRL Installer API: https://github.com/MMRLApp/MMRL/blob/master/docs/INSTALLER.md
10. Googlers-Repo mmrl.json example: https://github.com/Googlers-Repo/magisk
11. Real module detection code (Sound_And_Emoji_IOS): https://github.com/antoniomalheirs/Sound_And_Emoji_IOS/blob/main/customize.sh
12. Magisk action.sh STDOUT behavior (XDA): https://xdaforums.com/t/is-it-possible-to-print-messages-from-the-scripts-executed-via-action-button-for-modules-in-magisk-v28-x-solved.4735292/
13. Magic Mount vs OverlayFS (Reddit): https://www.reddit.com/r/androidroot/comments/1sswzpo/overlayfs_vs_magic_mounts_which_is_objectively/
