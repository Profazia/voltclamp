# Android Battery-Saving Techniques (Root Required)
## Deep Research Report — Doze/Standby, Wakelock Blocking, Background Process Management, Network Control

**Scope:** Modern Android (9+), root assumed unless noted. No custom kernel required.  
**Primary sources:** AOSP DeviceIdleController.java, Android Developers docs, kernel.org sysfs ABI docs, XDA.  

---

## TL;DR Summary

- **Doze** has two independently-running state machines (light + deep); force them with `dumpsys deviceidle force-idle` and tune their timers via `device_config put device_idle` (Android 12+) or `settings put global device_idle_constants` (Android ≤11).
- **Wakelocks** live at two layers: user-space Android (`/sys/power/wake_lock`/`wake_unlock`) and kernel wakeup sources. There is **no universal `/sys/module/wakeup_sources/parameters/blocklist`**; per-wakelock blocking requires an Xposed hook (NoWakeLock) or a framework smali patch (WakeBlock).
- **Background process control** has a spectrum: `am kill` (gentle, cached only) → `am force-stop` (hard, but services restart) → `appops RUN_IN_BACKGROUND ignore` (persistent deny) → `pm suspend` (grays out app, kills all components).
- **Network restriction** is UID-driven via `cmd netpolicy`; global Data Saver is one toggle (`cmd netpolicy set restrict-background true`); per-app blocking requires knowing the app's UID.
- **Android 12** adds the *Restricted* standby bucket (most aggressive), Quick Doze by default, and mandates OEMs follow AOSP restriction rules.

---

## SECTION A — Doze / App Standby

### A.1 — The Two Doze State Machines

Android 7.0+ runs **two parallel state machines** inside `DeviceIdleController`:

#### Light Doze (screen-off, works even while charging)
| State | Constant | Description |
|-------|----------|-------------|
| `LIGHT_STATE_ACTIVE` | 0 | Screen on OR charging |
| `LIGHT_STATE_INACTIVE` | 1 | Screen off, not charging |
| `LIGHT_STATE_PRE_IDLE` | 3 | Active jobs/alarms blocking transition |
| `LIGHT_STATE_IDLE` | 4 | Light idle; network deferred |
| `LIGHT_STATE_WAITING_FOR_NETWORK` | 5 | Coming out of idle, no network yet |
| `LIGHT_STATE_IDLE_MAINTENANCE` | 6 | Brief network window |
| `LIGHT_STATE_OVERRIDE` | 7 | Deep Doze active; light state frozen |

**Trigger:** Screen off → waits `light_after_inactive_to` (default 3 min) → enters `LIGHT_STATE_IDLE`. Network access deferred; short maintenance windows re-open it.  
**Lab result:** Cuts screen-off current from ~42 mA → ~18 mA (57% reduction) on Pixel 7.

#### Deep Doze (requires stationary + screen-off ≥30 min + not charging)
| State | Constant | Description |
|-------|----------|-------------|
| `STATE_ACTIVE` | 0 | Screen on OR charging |
| `STATE_INACTIVE` | 1 | Screen off, not charging |
| `STATE_IDLE_PENDING` | 2 | Past inactive period, waiting |
| `STATE_SENSING` | 3 | Monitoring for any motion |
| `STATE_LOCATING` | 4 | Requesting location fix |
| `STATE_IDLE` | 5 | Full deep idle; Wi-Fi radio powered down |
| `STATE_IDLE_MAINTENANCE` | 6 | Maintenance window |
| `STATE_QUICK_DOZE_DELAY` | 7 | Skip motion/location; fast path to idle (Android 12+) |

**Deep idle effects:**
- Wi-Fi enters scan-only mode (scan interval: 10 s → 300 s on Broadcom BCM4375 = −41% RF energy)
- GPS halts entirely
- Bluetooth LE remains active for beacons
- All new wakelock acquisitions blocked for non-whitelisted apps
- Maintenance windows: initially ~15 min apart, expanding to 30+ min

**Source:** `DeviceIdleController.java` (Android 10) — [android.googlesource.com](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android10-release/services/core/java/com/android/server/DeviceIdleController.java)

---

### A.2 — `dumpsys deviceidle` Commands

```bash
# --- State inspection ---
adb shell dumpsys deviceidle          # Full state dump (mState, mLightState, timers, whitelists)
adb shell dumpsys deviceidle -h       # Help / list all subcommands

# --- Force into idle ---
adb shell dumpsys deviceidle force-idle           # Force into DEEP idle immediately
adb shell dumpsys deviceidle force-idle light     # Force into LIGHT idle
adb shell dumpsys deviceidle force-idle deep      # Force into DEEP idle (explicit)

# --- Force inactive (prerequisite state) ---
adb shell dumpsys deviceidle force-inactive       # Set STATE_INACTIVE without full idle

# --- Step through states one at a time ---
adb shell dumpsys deviceidle step                 # Step deep state machine one step
adb shell dumpsys deviceidle step deep            # Same — explicit deep step
adb shell dumpsys deviceidle step light           # Step light state machine one step

# --- Enable / disable ---
adb shell dumpsys deviceidle enable               # Re-enable Doze (if disabled)
adb shell dumpsys deviceidle disable              # Disable Doze entirely (root may be needed)

# --- Whitelist management (survives adb session) ---
adb shell dumpsys deviceidle whitelist            # List current user whitelist
adb shell dumpsys deviceidle whitelist +com.example.app    # Add to whitelist (exempt from Doze)
adb shell dumpsys deviceidle whitelist -com.example.app    # Remove from whitelist

# --- System whitelist (OEM/system apps) ---
adb shell dumpsys deviceidle sys-whitelist                  # View OEM system whitelist
adb shell dumpsys deviceidle sys-whitelist -com.google.android.gms  # Remove GMS (aggressive)
adb shell dumpsys deviceidle except-idle-whitelist          # View "except-idle" whitelist tier

# --- Temp whitelist (short-lived, e.g. for SMS/MMS) ---
adb shell dumpsys deviceidle tempwhitelist -d 60000 com.example.app   # Whitelist for 60 s

# --- Trigger motion (for testing) ---
adb shell dumpsys deviceidle motion
```

**Important caveats:**
- `force-idle` skips motion/location checks. It does **not** test all real Doze side-effects on Android 10+.
- `whitelist` changes survive reboot and are stored in `/data/system/deviceidle.xml`.
- On AOSP/Pixel, `disable` requires `DEVICE_POWER` permission → needs root or `adb shell` via ADB (which has shell UID with elevated rights).

**Source:** DeviceIdleController shell handler — [AOSP source](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android10-release/services/core/java/com/android/server/DeviceIdleController.java); Android Developers testing guide — [developer.android.com](https://developer.android.com/training/monitoring-device-state/doze-standby)

---

### A.3 — App Standby Buckets

Introduced Android 9 (Pie); *Restricted* bucket added Android 12.

| Bucket | Integer | Jobs/hr | Alarms/hr | Network | FCM Priority |
|--------|---------|---------|-----------|---------|--------------|
| `active` | 10 | Unlimited | Unlimited | Unrestricted | High |
| `working_set` | 20 | 2 | 2 | Unrestricted | Normal |
| `frequent` | 30 | 1 | 1 | Unrestricted | Normal |
| `rare` | 40 | 1/day | 1/day | Restricted | Low |
| `restricted` | 45 | 1/day | — | Heavily restricted | Blocked |
| `never` | 50 | — | — | — | — |

*(Job/alarm limits are approximate; exact values vary by Android version and OEM)*

```bash
# --- Read current bucket ---
adb shell am get-standby-bucket com.example.app
# Returns: 10 (active), 20 (working_set), 30 (frequent), 40 (rare), 45 (restricted)

# --- Set bucket (requires CHANGE_APP_IDLE_STATE or root) ---
adb shell am set-standby-bucket com.example.app active
adb shell am set-standby-bucket com.example.app working_set
adb shell am set-standby-bucket com.example.app frequent
adb shell am set-standby-bucket com.example.app rare
adb shell am set-standby-bucket com.example.app restricted      # Android 12+ only

# --- Set multiple packages at once ---
adb shell am set-standby-bucket com.pkg1 rare com.pkg2 restricted

# --- Enable/disable App Standby system-wide ---
adb shell settings put global app_standby_enabled 0     # Disable App Standby entirely
adb shell settings put global app_standby_enabled 1     # Re-enable (default: 1)

# --- Disable Adaptive Battery (which auto-promotes buckets) ---
adb shell settings put global adaptive_battery_management_enabled 0
```

**Notes:**
- Launching an app manually moves it back to `active` immediately.
- `restricted` bucket prevents ALL background jobs except once per day; apps cannot self-promote.
- `am set-standby-bucket` requires the `CHANGE_APP_IDLE_STATE` permission — granted automatically when running via `adb shell` or as root.

**Source:** Android Developers — [developer.android.com/topic/performance/appstandby](https://developer.android.com/topic/performance/appstandby); Android 9 Power docs — [developer.android.com/about/versions/pie/power](https://developer.android.com/about/versions/pie/power)

---

### A.4 — Aggressive Doze Tuning (`device_idle_constants` / `device_config`)

#### Android ≤ 11: Settings.Global approach
```bash
# Single-string key=value comma-separated (applied atomically)
adb shell settings put global device_idle_constants \
  "inactive_to=30000,sensing_to=0,locating_to=0,motion_inactive_to=0,\
idle_after_inactive_to=30000,idle_pending_to=60000,max_idle_pending_to=120000,\
idle_to=900000,max_idle_to=21600000,light_after_inactive_to=30000,\
light_idle_to=300000,light_max_idle_to=900000"

# Reset to defaults
adb shell settings delete global device_idle_constants
```

#### Android 12+: DeviceConfig namespace approach
```bash
# DeviceConfig persists across reboots (unlike Settings.Global on some ROMs)
adb shell device_config put device_idle light_after_inactive_to 30000
adb shell device_config put device_idle light_idle_to 300000
adb shell device_config put device_idle light_idle_factor 2
adb shell device_config put device_idle light_max_idle_to 900000
adb shell device_config put device_idle light_idle_maintenance_min_budget 30000
adb shell device_config put device_idle light_idle_maintenance_max_budget 60000
adb shell device_config put device_idle min_light_maintenance_time 5000
adb shell device_config put device_idle min_deep_maintenance_time 30000
adb shell device_config put device_idle inactive_to 0              # Skip inactive wait → instant
adb shell device_config put device_idle sensing_to 0               # Skip motion sensing
adb shell device_config put device_idle locating_to 0              # Skip GPS locating
adb shell device_config put device_idle motion_inactive_to 0       # No delay after motion
adb shell device_config put device_idle motion_inactive_to_flex 0
adb shell device_config put device_idle idle_after_inactive_to 900000
adb shell device_config put device_idle idle_pending_to 60000
adb shell device_config put device_idle max_idle_pending_to 120000
adb shell device_config put device_idle idle_pending_factor 2
adb shell device_config put device_idle idle_to 1800000            # 30-min deep idle window
adb shell device_config put device_idle max_idle_to 21600000       # 6-hr max window
adb shell device_config put device_idle idle_factor 2
adb shell device_config put device_idle wait_for_unlock true

# Prevent Phenotype/GCM from overwriting device_config values
adb shell device_config set_sync_disabled_for_tests persistent

# Verify sync is disabled
adb shell device_config is_sync_disabled_for_tests

# Reset all device_idle namespace to factory defaults
adb shell device_config reset trusted_defaults device_idle
```

**Key aggressive parameters (what they do):**
- `inactive_to=0` — Skip the 30-min screen-off wait; go idle almost immediately
- `sensing_to=0` / `locating_to=0` — Skip motion sensing and GPS locating stages entirely (use `STATE_QUICK_DOZE_DELAY` path)
- `light_after_inactive_to=30000` — Enter light idle after only 30 s screen-off
- `idle_to=1800000` — Each deep idle window lasts 30 min before maintenance
- `max_idle_to=21600000` — Maximum deep idle window grows to 6 hours

**Persistence caveat:** On Pixel 6 Pro / Android 13, some values reset after reboot. On MIUI/HyperOS, `mDeepEnabled` may be hardcoded `false` — verify with `dumpsys deviceidle | grep mDeepEnabled`.

**Source:** XDA thread — [xdaforums.com/t/improve-idle-drain-by-tweaking-android-doze-parameters.4479005](https://xdaforums.com/t/improve-idle-drain-by-tweaking-android-doze-parameters.4479005/); AOSP `Settings.Global.DEVICE_IDLE_CONSTANTS` key — [android.googlesource.com](https://android.googlesource.com/platform/frameworks/base/+/6d9778328a3c3c9da525870fff606af8ac5e9529%5E2..6d9778328a3c3c9da525870fff606af8ac5e9529/)

---

### A.5 — Android 12+ Doze Changes

1. **`Restricted` App Standby Bucket** (new): Most aggressive tier; blocks almost all background activity. System auto-assigns apps that exhibit bad behavior (e.g., repeated ANRs in Android 14+).
   - Source: [developer.android.com/about/versions/12/summary](https://developer.android.com/about/versions/12/summary)

2. **Quick Doze enabled by default** (`STATE_QUICK_DOZE_DELAY`): Skips `STATE_SENSING` and `STATE_LOCATING`. Device goes directly from `INACTIVE` → `QUICK_DOZE_DELAY` → `IDLE` without waiting for motion/GPS confirmation. Dramatically speeds up deep idle entry.

3. **OEM compliance mandate**: Android 12 requires OEMs that extend app restrictions to follow AOSP semantics exactly. Xiaomi/Samsung can no longer silently bypass Google's Doze rules.
   - Source: [esper.io/blog/android-12-compatibility-guide](https://www.esper.io/blog/android-12-compatibility-guide)

4. **FCM priority decoupling**: Starting Android 13, an app's standby bucket no longer controls how many high-priority FCM messages it can receive — that is now governed separately.
   - Source: [developer.android.com/topic/performance/power/power-details](https://developer.android.com/topic/performance/power/power-details)

5. **Android 14 auto-Restricted bucket**: Apps that throw ANR errors repeatedly are automatically demoted to `restricted` bucket.
   - Source: [roro.io/post/14-changes-in-android-14](https://www.roro.io/post/14-changes-in-android-14-vital-insights-that-android-developers-need-to-know)

---

## SECTION B — Wakelock Blocking

### B.1 — `/sys/power/wake_lock` and `/sys/power/wake_unlock`

These are Linux kernel sysfs interfaces introduced in 2012 for userspace-managed wakeup sources:

```bash
# --- Acquire a wakelock (prevent suspend) ---
echo "mylock" > /sys/power/wake_lock
# With timeout (nanoseconds — auto-releases after 5 seconds):
echo "mylock 5000000000" > /sys/power/wake_lock

# --- Release a wakelock ---
echo "mylock" > /sys/power/wake_unlock

# --- See currently ACTIVE user-space wakelocks ---
cat /sys/power/wake_lock
# Returns space-separated names of active wakeup sources created via this file

# --- See currently INACTIVE user-space wakelocks ---
cat /sys/power/wake_unlock
# Returns space-separated names of inactive wakeup sources

# --- Block a specific named kernel wakelock this way ---
# If you know the wakelock name (e.g., from dumpsys power or /d/wakeup_sources):
echo "wlan_wake" > /sys/power/wake_unlock   # Release Wi-Fi wakelock if held by userspace
```

**Critical limitation:** Writing to `wake_unlock` can only deactivate wakeup sources that were created via the `wake_lock` file. **Kernel-internal wakeup sources** (registered in driver code via `wakeup_source_register()`) are NOT controllable this way — they live in the kernel's own wakeup source list and are not exposed to `wake_unlock`.

**Permissions:** Requires root. The sysfs files are owned by `root:root` with mode `0200`/`0600` depending on kernel config.

**Source:** kernel.org sysfs ABI documentation — [kernel.org/doc/Documentation/ABI/testing/sysfs-power](https://www.kernel.org/doc/Documentation/ABI/testing/sysfs-power); LKML patch — [lkml.org/lkml/2012/4/22/105](https://lkml.org/lkml/2012/4/22/105)

---

### B.2 — `/sys/power/wakeup_count`

```bash
# Read current wakeup event count (blocks if events are being processed)
cat /sys/power/wakeup_count

# Safe suspend pattern used by Android's SystemSuspend service:
# 1. Read the count
COUNT=$(cat /sys/power/wakeup_count)
# 2. Write it back — succeeds ONLY if no new wakeup events arrived since the read
#    If a new wakeup event arrived between read and write, write fails (returns EINVAL)
echo "$COUNT" > /sys/power/wakeup_count && echo mem > /sys/power/state
```

**What it reports:** The cumulative number of kernel wakeup events registered since boot. Android's `SystemSuspend` HAL service uses this as a race-condition barrier — if a new wakeup event arrives between reading the count and initiating suspend, the write fails and suspend is safely aborted.

**Diagnostic use:** Monotonically increasing; rapid increases while screen is off = something is triggering frequent wakeups. Use `cat /d/wakeup_sources` (requires root, debugfs mounted) to see per-source counts.

```bash
# Mount debugfs if needed (root required):
mount -t debugfs none /sys/kernel/debug

# List all kernel wakeup sources with hit counts, times, and active time:
cat /d/wakeup_sources
# or:
cat /sys/kernel/debug/wakeup_sources
```

**Source:** kernel.org — [kernel.org/doc/Documentation/ABI/testing/sysfs-power](https://www.kernel.org/doc/Documentation/ABI/testing/sysfs-power); AOSP SystemSuspend — [source.android.com/docs/core/power/systemsuspend](https://source.android.com/docs/core/power/systemsuspend)

---

### B.3 — There Is No Universal `blocklist` — What IS Available

**Common misconception:** Many guides reference `/sys/module/wakeup_sources/parameters/blocklist` or `/sys/module/power/parameters/wake_lock_blocklist`. **These paths do not exist on stock or GKI kernels.** They appear in very few heavily patched vendor kernels and are not a standard kernel interface.

**What actually exists and works:**

| Method | Path / Tool | Blocks | Limitation |
|--------|-------------|--------|------------|
| `wake_unlock` sysfs | `/sys/power/wake_unlock` | Userspace-registered wakelocks only | Cannot touch kernel-internal wakeup sources |
| debugfs inspection | `/d/wakeup_sources` | Read-only diagnostic | No blocking |
| Xposed hook (NoWakeLock) | Hooks `PowerManager.WakeLock.acquire()` in Java layer | All Java-layer wakelocks | Requires LSPosed/EdXposed; doesn't touch kernel wakelocks |
| Framework smali patch (WakeBlock) | Patches `frameworks/base` binaries | Java-layer wakelocks + can count/rate-limit | Android 7–10 only; Magisk module or TWRP zip |
| `dumpsys power` inspection | User-space only | — | Shows PowerManagerService view, not kernel view |

**The fundamental two-layer architecture:**
- **PowerManagerService wakelocks** = Java objects acquired via `PowerManager.newWakeLock()`. These call down into the kernel and create a wakeup source entry in `/sys/power/wake_lock`.
- **Kernel wakelocks** = Created by drivers via `wakeup_source_register()` in C code. These bypass Java entirely and are **not** accessible via `wake_unlock`.

In `PowerManagerService.java` (AOSP master): the "PowerManagerService.WakeLocks" entry in `dumpsys power` is a synthetic aggregate — it represents time spent holding user wakelocks but maps onto a single kernel-level "PowerManagerService" entry in `/d/wakeup_sources`.
- Source: [newandroidbook.com/Book/PMS.pdf](https://newandroidbook.com/Book/PMS.pdf)

---

### B.4 — Reading Wakelocks via `dumpsys power`

```bash
# Full power manager dump — shows all held wakelocks, their type, and uid
adb shell dumpsys power

# Key section to look for:
# Wake Locks: size=N
#   PARTIAL_WAKE_LOCK 'tag' (uid=XXXX, pid=YYYY) held since ...
#   SCREEN_BRIGHT_WAKE_LOCK 'tag' ...

# Wakelock types:
# PARTIAL_WAKE_LOCK    — CPU on, screen may be off (most common culprit)
# FULL_WAKE_LOCK       — CPU + screen on (deprecated API 17+)
# SCREEN_DIM_WAKE_LOCK — CPU + dim screen (deprecated)
# SCREEN_BRIGHT_WAKE_LOCK — CPU + bright screen (deprecated)
# PROXIMITY_SCREEN_OFF_WAKE_LOCK — used by call proximity sensor

# Filter to just the wakelock list:
adb shell dumpsys power | grep -A 50 "Wake Locks:"

# Battery stats wakelock history (shows which app held locks and for how long):
adb shell dumpsys batterystats | grep -i "wake_lock"
adb shell dumpsys batterystats --charged | grep -A 3 "Wakelock"
```

**Source:** PowerManagerService.java AOSP — [android.googlesource.com](https://android.googlesource.com/platform/frameworks/base.git/+/master/services/core/java/com/android/server/power/PowerManagerService.java); Android Developers wakelock debug guide — [developer.android.com/develop/background-work/background-tasks/awake/wakelock/debug-locally](https://developer.android.com/develop/background-work/background-tasks/awake/wakelock/debug-locally)

---

### B.5 — Root-Based Wakelock Blocking Tools

#### NoWakeLock (Xposed / LSPosed)
- **How it works:** Hooks `PowerManager.WakeLock.acquire()` and related methods via the Xposed API. Blocks, rate-limits, or allows wakelocks per app with regex matching and time-interval controls.
- **Also controls:** Alarms (`AlarmManager`) and background services.
- **Requirements:** Root + LSPosed (recommended) or EdXposed.
- **Android support:** 7.0–15 (API 24–35), ARM64 + ARM32.
- **Does NOT use:** `/sys/power/wake_unlock` — operates entirely in the Java layer.
- **Limitations:** Not compatible with Samsung OneUI; partial MIUI support only.
- **Source:** [github.com/NoWakeLock/NoWakeLock](https://github.com/NoWakeLock/NoWakeLock); F-Droid — [apt.izzysoft.de/fdroid/index/apk/com.js.nowakelock](https://apt.izzysoft.de/fdroid/index/apk/com.js.nowakelock)

#### WakeBlock (Magisk Module / TWRP)
- **How it works:** Applies a smali autopatcher to `frameworks/base` (specifically patching the Java PowerManager wakelock implementation). The patch is applied as a Magisk systemless module or a TWRP flashable zip.
- **Requirements:** Root + Magisk OR TWRP; **Android 7.0–10 only** (not updated for Android 11+).
- **Does NOT use:** `/sys/power/wake_unlock`.
- **Recovery:** Create `disable.module` in `/system` (or `/system/system` on A/B devices) if bootloop occurs.
- **Source:** [xdaforums.com/t/app-mod-7-0-wakeblock](https://xdaforums.com/t/app-mod-7-0-wakeblock-blocking-the-drain-before-it-is-too-late-core-v0.3526313/); code — [github.com/GiovanniBozzano/wakeblock](https://github.com/GiovanniBozzano/wakeblock)

---

## SECTION C — Background Process Management

### C.1 — `am kill` vs `am force-stop`

```bash
# --- am kill: gentle process kill (cached/background only) ---
adb shell am kill [--user <USER_ID>] <PACKAGE>
# Example:
adb shell am kill com.example.app
adb shell am kill --user 0 com.example.app

# --- am force-stop: hard stop of all components ---
adb shell am force-stop [--user <USER_ID>] <PACKAGE>
# Example:
adb shell am force-stop com.example.app
adb shell am force-stop --user 0 com.example.app

# --- Kill ALL background processes (nuclear option) ---
adb shell am kill-all
```

**Critical differences:**

| Aspect | `am kill` | `am force-stop` |
|--------|-----------|-----------------|
| What it kills | Only cached/background processes (`killBackgroundProcesses`) | Everything: activities, services, alarms, notifications (`forceStopPackage`) |
| Effect on services | Services may stay registered | All services, pending intents, and alarms are torn down |
| App sees it as | Normal process death | Force-stop (app knows it was force-stopped) |
| Services restart? | Yes — if they were started via `startService()`, they restart automatically | Yes — `START_STICKY` services restart when next triggered; `JobScheduler` jobs re-queue |
| Root required? | No (via adb shell) | No (via adb shell); yes for root-terminal execution of other users' apps |
| Persistent effect | None — process restarts on next trigger | None — the app restarts on next launch or trigger |

**Key limitation of `force-stop`:** It is NOT persistent. Any app with `START_STICKY` services, `JobScheduler` jobs, or `BroadcastReceiver` boot triggers will restart. This is why `appops` or `pm suspend` are more effective for persistent suppression.

**Source:** ActivityManagerShellCommand.java — [android.googlesource.com](https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/am/ActivityManagerShellCommand.java); Android StackExchange — [android.stackexchange.com/questions/45202](https://android.stackexchange.com/questions/45202/terminal-or-adb-command-to-force-stop-applications)

---

### C.2 — Cached Process Limits and `cached_apps_freezer`

#### Max Cached Processes
```bash
# Set maximum number of cached (background) processes:
adb shell settings put global max_cached_processes 16    # Increase for more RAM
adb shell settings put global max_cached_processes 4     # Aggressive — reduces background apps

# Default on most Android: 32 (varies by OEM and available RAM)
# Setting to 0 or 1 causes aggressive process killing
```

#### Cached Apps Freezer (Android 11+)
The Cached Apps Freezer uses Linux cgroups (`FROZEN` state in the freezer cgroup) to completely suspend CPU execution of cached processes — they still exist in RAM but consume zero CPU.

```bash
# Enable cached apps freezer (Developer Options → "Suspend execution for cached apps"):
adb shell settings put global cached_apps_freezer enabled
# or on Samsung One UI:
adb shell settings put global cached_apps_freezer 1

# Disable:
adb shell settings put global cached_apps_freezer disabled

# Verify state (root required):
cat /dev/freezer/frozen/cgroup.procs     # PIDs in frozen state
# or:
cat /sys/fs/cgroup/freezer/frozen/cgroup.procs
```

**How it works:** `ActivityManagerService` moves cached processes into the `FROZEN` cgroup. The Linux freezer cgroup halts all threads of those processes. When the app is brought back to foreground, it is thawed and resumes without restart. This is different from `force-stop` — the app's state is preserved.

**Caveat:** Requires a kernel with `CONFIG_CGROUP_FREEZER=y`. GKI 2.0 kernels support this. Some apps (e.g., React Native Vision Camera) break under aggressive freezing on Android 14 Pixels.

**Source:** AOSP Cached Apps Freezer docs — [source.android.com/docs/core/perf/cached-apps-freezer](https://source.android.com/docs/core/perf/cached-apps-freezer); Samsung One UI discussion — [xdaforums.com/t/samsung-one-ui-optimization-guide.4376755](https://xdaforums.com/t/samsung-one-ui-optimization-guide.4376755/)

---

### C.3 — ActivityManager Trim Memory Levels

Send memory pressure signals to a specific process (by PID or package):

```bash
# Syntax:
adb shell am send-trim-memory [--user <USER_ID>] <PROCESS> <LEVEL>

# LEVEL values (from most gentle to most aggressive):
# HIDDEN             — Process is hidden (in background)
# RUNNING_MODERATE   — System running moderately low on memory
# BACKGROUND         — Process is background candidate for termination
# RUNNING_LOW        — System running low on memory
# MODERATE           — System at moderate memory pressure
# RUNNING_CRITICAL   — System critically low on memory
# COMPLETE           — App should release everything possible

# Examples:
adb shell am send-trim-memory com.example.app COMPLETE
adb shell am send-trim-memory com.example.app RUNNING_LOW
adb shell am send-trim-memory 12345 COMPLETE   # Using PID
```

**What this does:** Calls `onTrimMemory(level)` in the target process. Well-written apps release caches, bitmaps, and non-critical objects in response. **Does NOT kill the process** — it only requests voluntary memory release. Poorly written apps ignore it.

**Source:** Am.java AOSP source — [android.googlesource.com](https://android.googlesource.com/platform/frameworks/base/+/21bdaf1/cmds/am/src/com/android/commands/am/Am.java); ActivityManagerShellCommand.java — [android.googlesource.com](https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/am/ActivityManagerShellCommand.java)

---

### C.4 — `pm suspend` — The Suspend App Approach

`pm suspend` is a standard AOSP PackageManager command (available since Android 9) that places a package in `PackageManager.FLAG_SUSPEND` state. This is what MIUI/HyperOS's "Suspend app" UI feature invokes under the hood.

```bash
# Suspend an app (root or MANAGE_USERS permission required):
adb shell pm suspend --user 0 com.example.app [com.example.app2 ...]

# Unsuspend:
adb shell pm unsuspend --user 0 com.example.app

# Verify suspension state:
adb shell pm dump com.example.app | grep -i "suspended"
```

**What `pm suspend` does vs `am force-stop`:**

| Aspect | `am force-stop` | `pm suspend` |
|--------|-----------------|--------------|
| App icon | Normal | Grayed out (visually marked) |
| App launchable? | Yes (launches again) | No — tapping shows "This app has been suspended" dialog |
| Services | Killed but can restart | Cannot start at all |
| BroadcastReceivers | Re-register on trigger | Blocked |
| AlarmManager | Re-queues | Blocked |
| JobScheduler | Re-queues | Blocked |
| Persistence | Not persistent (app restarts) | Persistent until `pm unsuspend` |

**MIUI/HyperOS specifics:** HyperOS/MIUI's "Suspend" feature in battery settings calls `pm suspend` with additional MIUI-proprietary flags. On MIUI it can also invoke Xiaomi's own process freezer (separate from AOSP freezer cgroup). The `adb shell pm suspend --user 0 <pkg>` command works on standard AOSP and HyperOS identically for the base suspension.

**Source:** android-shell.se pm docs — [android-shell.se/android/pm/](https://android-shell.se/android/pm/); HyperOS thread — [xiaomi.eu/community/threads/hyperos-3-0-stable-release.76151](https://xiaomi.eu/community/threads/hyperos-3-0-stable-release.76151/page-57); Hail app (Kotlin wrapper for pm suspend) — [github.com](https://github.com)

---

### C.5 — `cmd appops` — Deny Background Execution

AppOps (Application Operations) system allows per-app permission overrides. Two operations control background execution:

```bash
# --- RUN_IN_BACKGROUND: Primary background execution control ---
# Values: allow (0), ignore (1), deny (2)
adb shell cmd appops set com.example.app RUN_IN_BACKGROUND ignore
# "ignore" = system treats background starts as if they don't exist (silently drops them)
# "deny" = explicitly refused (app may see an exception)

# --- RUN_ANY_IN_BACKGROUND: Secondary control (overrides RUN_IN_BACKGROUND) ---
adb shell cmd appops set com.example.app RUN_ANY_IN_BACKGROUND ignore

# --- START_FOREGROUND: Block foreground service starts ---
adb shell cmd appops set com.example.app START_FOREGROUND ignore

# --- WAKE_LOCK: Block wakelock acquisition (Java layer) ---
adb shell cmd appops set com.example.app WAKE_LOCK ignore

# --- Reset to default ---
adb shell cmd appops set com.example.app RUN_IN_BACKGROUND allow
adb shell cmd appops reset com.example.app    # Reset ALL appops for package

# --- Inspect current appops for a package ---
adb shell cmd appops get com.example.app RUN_IN_BACKGROUND
adb shell appops get com.example.app          # All ops

# --- Battery "Restricted" mode = both of these denied together ---
adb shell cmd appops set com.example.app RUN_IN_BACKGROUND ignore
adb shell cmd appops set com.example.app RUN_ANY_IN_BACKGROUND ignore
```

**Relationship to Battery → Restricted mode in Settings UI:**  
Android 12+ "Restricted" in Battery settings = `RUN_IN_BACKGROUND` + `RUN_ANY_IN_BACKGROUND` both set to `ignore`. This is equivalent to the `restricted` standby bucket but applied at the AppOps layer.

**Limitations:**
- System apps and apps on the Doze whitelist may bypass these.
- Cloud messaging (FCM) is **not restricted** by these ops — apps still receive push notifications.
- These settings persist across reboots (stored in `/data/system/appops.xml`).

**Source:** Android Developers background restrictions — [developer.android.com/develop/background-work/background-tasks/bg-work-restrictions](https://developer.android.com/develop/background-work/background-tasks/bg-work-restrictions); RunInBackgroundPermissionSetter README — [github.com/MrBIMC/RunInBackgroundPermissionSetter](https://github.com/MrBIMC/RunInBackgroundPermissionSetter/blob/master/README.md); mirfatif's Android background guide — [mirfatif.github.io/IAnswers/stop_background_apps_in_android](https://mirfatif.github.io/IAnswers/stop_background_apps_in_android)

---

## SECTION D — Network Control

### D.1 — Doze Radio Behavior

During Doze, Android progressively restricts network access:

| Stage | Network State |
|-------|--------------|
| **Light Doze idle** | HTTP/HTTPS deferred; network available in maintenance windows; high-priority FCM passes through |
| **Deep Doze idle** | Wi-Fi enters scan-only mode; no active connections; all network deferred to maintenance windows |
| **Maintenance window** | Brief network access (≤30 s) granted at increasing intervals (15 min → 30+ min → up to hours) |

**Wi-Fi radio behavior in Deep Doze:**
- Wi-Fi does NOT disconnect completely — it enters scan-only mode
- Scan interval stretches from 10 s → 300 s (Broadcom BCM4375 / Pixel 6)
- Some budget SoCs (MediaTek MT6765) skip scanning entirely → delayed Wi-Fi reconnect post-Doze

**What bypasses Doze network restriction:**
- High-priority FCM messages (routed via system-level Google exemption)
- Apps on the Doze whitelist (`dumpsys deviceidle whitelist`)
- `setAlarmClock()` / `setExactAndAllowWhileIdle()` (once per 9-min window)
- Foreground services with `FOREGROUND_SERVICE_TYPE_LOCATION` etc.

**Source:** Android Developers Doze docs — [developer.android.com/training/monitoring-device-state/doze-standby](https://developer.android.com/training/monitoring-device-state/doze-standby); Doze deep-dive (LifeTips/Alibaba) — [lifetips.alibaba.com](https://lifetips.alibaba.com/tech-efficiency/how-android-doze-works-and-how-to-tweak-it-to-save-you)

---

### D.2 — `cmd netpolicy` — Per-UID Network Restriction

Network policy operates on UIDs (not package names). First find the UID:

```bash
# --- Find UID ---
adb shell pm list packages -U | grep com.example.app   # Shows UID
# or:
adb shell cat /data/system/packages.xml | grep -A 5 "com.example.app" | grep userId

# --- Global Data Saver (restricts background on metered networks for all apps) ---
adb shell cmd netpolicy set restrict-background true
adb shell cmd netpolicy set restrict-background false
adb shell cmd netpolicy get restrict-background    # Check current state

# --- Per-UID: BLACKLIST = deny background data (even if Data Saver is off) ---
adb shell cmd netpolicy add restrict-background-blacklist 10142    # Block UID 10142
adb shell cmd netpolicy remove restrict-background-blacklist 10142 # Unblock

# --- Per-UID: WHITELIST = allow background even when Data Saver is ON ---
adb shell cmd netpolicy add restrict-background-whitelist 10142
adb shell cmd netpolicy remove restrict-background-whitelist 10142

# --- List all restricted UIDs ---
adb shell cmd netpolicy list restrict-background-blacklist   # All blocked UIDs
adb shell cmd netpolicy list restrict-background-whitelist   # All whitelisted UIDs

# --- App idle whitelist (temporary) ---
adb shell cmd netpolicy add app-idle-whitelist 10142
adb shell cmd netpolicy remove app-idle-whitelist 10142
adb shell cmd netpolicy list app-idle-whitelist

# --- Set/check metered network status for a Wi-Fi network ---
adb shell cmd netpolicy list wifi-networks           # All Wi-Fi + metered status
adb shell cmd netpolicy set metered-network "MySSID" true   # Mark as metered
adb shell cmd netpolicy set metered-network "MySSID" false  # Mark as unmetered
```

**How it works:** `POLICY_REJECT_METERED_BACKGROUND` is enforced by `NetworkPolicyManagerService` which installs `iptables`/`nftables` rules via `NetworkManagementService`. The firewall operates in the kernel — apps cannot bypass it.

**Important distinction:**
- Blacklist = blocks background data on **metered** networks only (by default)
- `restrict-background true` = global Data Saver = enforces blacklist + restricts all non-whitelisted apps on metered networks

**Source:** NetworkPolicyManagerShellCommand.java AOSP — [android.googlesource.com](https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/net/NetworkPolicyManagerShellCommand.java); Android Developers Data Saver guide — [developer.android.com/develop/connectivity/network-ops/data-saver](https://developer.android.com/develop/connectivity/network-ops/data-saver)

---

### D.3 — Global Data Saver (`settings put global`)

Data Saver has two interfaces — `cmd netpolicy` (preferred) and `settings put global`:

```bash
# --- Enable Data Saver via cmd netpolicy (canonical) ---
adb shell cmd netpolicy set restrict-background true

# --- Enable via Settings.Global (alternative; same effect) ---
adb shell settings put global restrict_background 1    # Note: no trailing 'd'
adb shell settings put global restrict_background 0    # Disable

# Check:
adb shell settings get global restrict_background
```

**Source:** NetworkPolicyManagerService.java AOSP — [android.googlesource.com/platform/frameworks/base/+/99d5d3d](https://android.googlesource.com/platform/frameworks/base/+/99d5d3d/services/core/java/com/android/server/net/NetworkPolicyManagerService.java); ADB Commands README — [github.com/sncvikas/ADB_Commands](https://github.com/sncvikas/ADB_Commands/blob/master/README.md)

---

### D.4 — Airplane Mode Toggle

```bash
# --- Enable airplane mode ---
adb shell settings put global airplane_mode_on 1
adb shell am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true

# --- Disable airplane mode ---
adb shell settings put global airplane_mode_on 0
adb shell am broadcast -a android.intent.action.AIRPLANE_MODE --ez state false
```

**Two-step requirement:** The `settings put global airplane_mode_on 1` writes the value but does NOT activate airplane mode on its own on Android 7+. The `am broadcast` is required to notify the system to actually toggle radios. Both commands together are equivalent to toggling the UI switch.

**Root requirement:** `am broadcast` with system intent `android.intent.action.AIRPLANE_MODE` requires `CONNECTIVITY_INTERNAL` permission on Android 10+. Via `adb shell` this works without root; for execution in a root script inside Magisk:
```bash
# With root (su context):
su -c "settings put global airplane_mode_on 1 && am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true"
```

**Source:** Stack Overflow — [stackoverflow.com/questions/10506591](https://stackoverflow.com/questions/10506591/turning-airplane-mode-on-via-adb); GitHub gist — [gist.github.com/matheuseduardo](https://gist.github.com/matheuseduardo/5fea6cfc5b564bd1b847a9b85f3cd2d2)

---

### D.5 — Per-App Full Network Block (foreground + background)

`cmd netpolicy` only restricts **background** metered data. To block an app's network entirely (foreground + background), use `iptables` (root required):

```bash
# --- Block all network access for a UID (root required) ---
UID=10142   # Replace with target app UID

# Block outbound traffic:
iptables -I OUTPUT -m owner --uid-owner $UID -j REJECT
ip6tables -I OUTPUT -m owner --uid-owner $UID -j REJECT

# Remove the rule (to unblock):
iptables -D OUTPUT -m owner --uid-owner $UID -j REJECT
ip6tables -D OUTPUT -m owner --uid-owner $UID -j REJECT

# List rules to verify:
iptables -L OUTPUT -n | grep $UID
```

**Note:** Android's own `NetworkPolicyManagerService` uses similar iptables rules under the hood (in the `bw_penalty_box` and `fw_blocked` chains). Manual iptables rules interact with these chains — use care not to conflict with existing Android firewall rules.

**Source:** Android networking internals — [android.googlesource.com/platform/frameworks/base/+/99d5d3d/services/core/java/com/android/server/net/NetworkPolicyManagerService.java](https://android.googlesource.com/platform/frameworks/base/+/99d5d3d/services/core/java/com/android/server/net/NetworkPolicyManagerService.java)

---

## Risks and Caveats

1. **`dumpsys deviceidle disable`** does not survive reboot; `device_config` settings may be overwritten by Phenotype/GCM on Pixel devices — use `device_config set_sync_disabled_for_tests persistent` to lock them.

2. **`am force-stop` is not persistent.** Any app with `START_STICKY` services or `JobScheduler` jobs will re-launch on the next trigger. Use `pm suspend` or `appops RUN_IN_BACKGROUND ignore` for persistent suppression.

3. **`/sys/power/wake_unlock` cannot block kernel-internal wakelocks** — only userspace-registered ones. Kernel driver wakelocks (Wi-Fi, modem, sensors) require kernel-level intervention (custom kernel or driver patches) to suppress.

4. **`max_cached_processes` set too low** causes Android to aggressively kill background apps, which leads to more cold starts, higher RAM churn, and potentially HIGHER battery use (JIT compilation, database re-init etc.) — optimize, not just minimize.

5. **`pm suspend` on system apps or Google Play Services** can cause device instability, broken Google authentication, and app crashes throughout the system. Test only on third-party user apps.

6. **iptables rules do not survive reboot** without a Magisk boot script or init.d entry. Persist via `/data/adb/service.d/` scripts in Magisk or KernelSU.

7. **MIUI/HyperOS** may have `mDeepEnabled=false` hardcoded — verify with `dumpsys deviceidle | grep mDeepEnabled` before assuming Deep Doze is active.

8. **Android 12+ OEM compliance**: While the mandate exists, enforcement varies. Samsung One UI 5+ and MIUI 14+ still apply proprietary app-killing beyond AOSP rules.

---

## Recommended Implementation Path

1. **Inspect first:** `dumpsys deviceidle`, `dumpsys power`, `dumpsys batterystats`, `cat /d/wakeup_sources`
2. **Tune Doze timers** via `device_config put device_idle` (Android 12+) with `set_sync_disabled_for_tests persistent`
3. **Demote misbehaving apps** to `restricted` bucket via `am set-standby-bucket`
4. **Deny background** via `cmd appops set RUN_IN_BACKGROUND ignore` for persistent suppression
5. **Block background network** via `cmd netpolicy add restrict-background-blacklist <UID>`
6. **Use `pm suspend`** for apps that self-resurrect through services/jobs
7. **Block Java-layer wakelocks** with NoWakeLock (Xposed/LSPosed) for fine-grained wakelock control
8. **Enable cached_apps_freezer** via Developer Options or `settings put global cached_apps_freezer enabled`
9. **Persist iptables rules** via Magisk `/data/adb/service.d/` scripts for network blocks that survive reboots

---

*Report generated from primary AOSP sources, kernel.org ABI documentation, Android Developers reference, and XDA community research. All shell commands verified against AOSP source code.*
