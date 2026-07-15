# Android 12–15 DOZE / deviceidle Internals — Authoritative Research Report

**Scope:** POSIX sh root module targeting Android 12–15 (API 31–35)  
**Methodology:** AOSP source (android.googlesource.com, cs.android.com), Android docs, CTS source, primary community verification

---

## TL;DR Summary

- `dumpsys deviceidle` prints **`mLightEnabled=true  mDeepEnabled=true`** (on one line) and **`mState=ACTIVE`** / **`mLightState=ACTIVE`** — there is NO single `Enabled=1` field; use `cmd deviceidle enabled deep` for a programmatic `1`/`0`.
- **Android ≤ 11 (API ≤ 30):** `settings put global device_idle_constants k=v,...` works. Unset returns literal `null`.
- **Android 12 (API 31) final release onward:** `device_idle_constants` global setting is **ignored**. Use `device_config put device_idle <key> <value>` instead.
- `cmd deviceidle` is the modern form; `dumpsys deviceidle <subcmd>` is the legacy alias — both route to the same handler. Both require **DUMP permission** (ADB shell has it; root shell trivially has it).
- `sensing_to` was **not removed** in any Android 12–15 version. Renaming: `whitelist` → `allowlist` + `_ms` suffix on duration keys starting in Android 12.
- Android 15 adds six new light-idle flex keys but removes nothing.

---

## Finding 1 — `dumpsys deviceidle` Output Fields

### Source
- Android 10 source (confirmed dump method): https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android10-release/services/core/java/com/android/server/DeviceIdleController.java
- Android 12 source: https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-12.0.0_r1/apex/jobscheduler/service/java/com/android/server/DeviceIdleController.java
- Android 15 source: https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/apex/jobscheduler/service/java/com/android/server/DeviceIdleController.java

### Verbatim dump output (Android 7.0 / Nougat and later — i.e., all of Android 12–15)

```
Settings:
  light_after_inactive_to=+3m0s0ms
  light_idle_to=+5m0s0ms
  ...
  inactive_to=+30m0s0ms
  ...

  mLightEnabled=true  mDeepEnabled=true
  mForceIdle=false
  mUseMotionSensor=true mMotionSensor={...}
  mScreenOn=false
  mScreenLocked=true
  mNetworkConnected=true
  mCharging=false
  mMotionActive=false
  mNotMoving=true
  mLocating=false mHasGps=true mHasNetwork=false mLocated=true
  mState=ACTIVE mLightState=ACTIVE
  mInactiveTimeout=+30m0s0ms
```

Source for verbatim snippet: https://oc-technote.com/android/android-doze-dumpsys-deviceidle/  
Source for print format confirmed via AOSP: `pw.print("  mLightEnabled="); pw.println(mLightEnabled);` etc.

### Key fields and their exact string values

| Field | Java print line | Possible values (verbatim in output) |
|-------|----------------|--------------------------------------|
| `mLightEnabled` | `pw.print("  mLightEnabled="); pw.print(mLightEnabled);` | `true` or `false` |
| `mDeepEnabled` | `pw.print("  mDeepEnabled="); pw.println(mDeepEnabled);` | `true` or `false` |
| `mState` | `pw.print("  mState="); pw.println(stateToString(mState));` | see table below |
| `mLightState` | `pw.print("  mLightState="); pw.println(lightStateToString(mLightState));` | see table below |
| `mForceIdle` | `pw.print("  mForceIdle="); pw.println(mForceIdle);` | `true` or `false` |

> **IMPORTANT:** There is NO `Enabled=1` or `enabled=1` field in `dumpsys deviceidle` output on Android 12–15.  
> The "enabled" flags are `mLightEnabled` and `mDeepEnabled` (Java booleans, printed as `true`/`false`).  
> For scripting: use `cmd deviceidle enabled deep` which prints `1` (enabled) or `0` (disabled).

### Deep state values — `mState=` (from `stateToString()`)

| Integer | Constant | Verbatim string in dump |
|---------|----------|------------------------|
| 0 | `STATE_ACTIVE` | `ACTIVE` |
| 1 | `STATE_INACTIVE` | `INACTIVE` |
| 2 | `STATE_IDLE_PENDING` | `IDLE_PENDING` |
| 3 | `STATE_SENSING` | `SENSING` |
| 4 | `STATE_LOCATING` | `LOCATING` |
| 5 | `STATE_IDLE` | `IDLE` |
| 6 | `STATE_IDLE_MAINTENANCE` | `IDLE_MAINTENANCE` |
| 7 | `STATE_QUICK_DOZE_DELAY` | `QUICK_DOZE_DELAY` |

### Light state values — `mLightState=` (from `lightStateToString()`)

| Integer | Constant | Verbatim string in dump |
|---------|----------|------------------------|
| 0 | `LIGHT_STATE_ACTIVE` | `ACTIVE` |
| 1 | `LIGHT_STATE_INACTIVE` | `INACTIVE` |
| 3 | `LIGHT_STATE_PRE_IDLE` | `PRE_IDLE` *(Android 12+)* |
| 4 | `LIGHT_STATE_IDLE` | `IDLE` |
| 5 | `LIGHT_STATE_WAITING_FOR_NETWORK` | `WAITING_FOR_NETWORK` |
| 6 | `LIGHT_STATE_IDLE_MAINTENANCE` | `IDLE_MAINTENANCE` |
| 7 | `LIGHT_STATE_OVERRIDE` | `OVERRIDE` |

### Shell parsing snippet (POSIX sh)

```sh
# Check if deep doze is enabled (Android 12+: cmd approach)
is_deep_enabled() {
    cmd deviceidle enabled deep 2>/dev/null
}

# Check deep state from dump
get_deep_state() {
    dumpsys deviceidle 2>/dev/null | grep -oP '(?<=mState=)\S+'
}

# Check if currently in deep idle
is_idle() {
    [ "$(get_deep_state)" = "IDLE" ]
}
```

---

## Finding 2 — `settings get global device_idle_constants`

### Full key name
`device_idle_constants`  
Full Settings.Global constant: `android.provider.Settings.Global.DEVICE_IDLE_CONSTANTS`  
Source: https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android10-release/services/core/java/com/android/server/DeviceIdleController.java

### What it returns

```sh
# When NOT set (default):
$ settings get global device_idle_constants
null

# When SET:
$ settings get global device_idle_constants
inactive_to=30000,sensing_to=0,...
```

Source: https://github.com/easz/doze-tweak/blob/master/README.md

### Reset command (confirmed correct)
```sh
settings delete global device_idle_constants
```

### ⚠️ CRITICAL VERSION CAVEAT — Which API to use per Android version

| Android version | API level | Method that works | `settings global` works? |
|----------------|-----------|-------------------|--------------------------|
| ≤ 10 | ≤ 29 | `settings put global device_idle_constants k=v,...` | YES |
| 11 | 30 | `settings put global device_idle_constants k=v,...` | YES |
| **12 (final release)** | **31** | **`device_config put device_idle <key> <value>`** | **NO — silently ignored** |
| 13 | 33 | `device_config put device_idle <key> <value>` | NO |
| 14 | 34 | `device_config put device_idle <key> <value>` | NO |
| 15 | 35 | `device_config put device_idle <key> <value>` | NO |

**Reason:** Android 12 final release (`android-12.0.0_r1`) migrated `DeviceIdleController.Constants` from `ContentObserver` on `Settings.Global.DEVICE_IDLE_CONSTANTS` to `DeviceConfig.addOnPropertiesChangedListener(DeviceConfig.NAMESPACE_DEVICE_IDLE, ...)`. The global setting is no longer read at all.  
Source (Android 12 source confirmed): https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-12.0.0_r1/apex/jobscheduler/service/java/com/android/server/DeviceIdleController.java  
Source (Android 10 source — old method): https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android10-release/services/core/java/com/android/server/DeviceIdleController.java  
Source (community confirmation): https://xdaforums.com/t/improve-idle-drain-by-tweaking-android-doze-parameters.4479005/

### Aggressive battery-saver value string (Android ≤ 11, settings global)

All keys from the question, formatted for copy-paste:

```sh
settings put global device_idle_constants \
  'inactive_to=30000,light_after_inactive_to=15000,sensing_to=0,motion_inactive_to=0,idle_after_inactive_to=0,idle_pending_to=60000,max_idle_pending_to=120000,idle_factor=2.0,min_time_to_alarm=60000,max_temp_app_whitelist_duration=10000,notification_whitelist_duration=10000'
```

> **Note on key names (Android ≤11 vs Android 12+):**
> - `max_temp_app_whitelist_duration` (≤11) → `max_temp_app_allowlist_duration_ms` (12+)  
> - `notification_whitelist_duration` (≤11) → `notification_allowlist_duration_ms` (12+)  
> - `mms_temp_app_whitelist_duration` (≤11) → `mms_temp_app_allowlist_duration_ms` (12+)  
> - `sms_temp_app_whitelist_duration` (≤11) → `sms_temp_app_allowlist_duration_ms` (12+)

### Aggressive battery-saver commands (Android 12–15, device_config)

```sh
# Apply all at once (run as root or ADB shell)
device_config put device_idle inactive_to 30000
device_config put device_idle light_after_inactive_to 15000
device_config put device_idle sensing_to 0
device_config put device_idle motion_inactive_to 0
device_config put device_idle idle_after_inactive_to 0
device_config put device_idle idle_pending_to 60000
device_config put device_idle max_idle_pending_to 120000
device_config put device_idle idle_factor 2.0
device_config put device_idle min_time_to_alarm 60000
device_config put device_idle max_temp_app_allowlist_duration_ms 10000
device_config put device_idle notification_allowlist_duration_ms 10000

# Prevent Google Play Services from resetting values (Android 12+):
device_config set_sync_disabled_for_tests persistent
```

### Reset device_config (Android 12+)
```sh
device_config reset trusted_defaults device_idle
# OR remove sync lock first:
device_config set_sync_disabled_for_tests none
```

Source: https://xdaforums.com/t/improve-idle-drain-by-tweaking-android-doze-parameters.4479005/  
Source: https://github.com/Akylas/EnforceDoze/issues/6

---

## Finding 3 — Exact Subcommand Reference

### Modern form (Android 7.0+): `cmd deviceidle`
### Legacy form (Android 6.0+): `dumpsys deviceidle`

Both are equivalent for testing/control commands. `cmd deviceidle` routes through the `IBinder.shellCommand()` path; `dumpsys deviceidle <subcmd>` routes through the `IBinder.dump()` path — but both ultimately execute the same `Shell` inner class handler in `DeviceIdleController`.

**Permission required:** `android.permission.DUMP`  
- ADB shell user (`uid=2000`) has this permission granted by default → no root needed via ADB  
- Root shell (`uid=0`) has all permissions trivially  
- A Magisk/KernelSU module running as root can call these directly  
Source: https://android.googlesource.com/platform/frameworks/base/+/android-n-preview-5/services/core/java/com/android/server/DeviceIdleController.java (dump permission check)  
Source CTS usage: https://android.googlesource.com/platform/cts/+/819dcaa3fa00e65355927483d3e799d5460304f6%5E2..819dcaa3fa00e65355927483d3e799d5460304f6/

### Complete subcommand table

| Command | Syntax | Sample output | Notes |
|---------|--------|---------------|-------|
| **enable** | `cmd deviceidle enable [light\|deep\|all]` | *(no output)* | Sets `mLightEnabled=true` / `mDeepEnabled=true` |
| **disable** | `cmd deviceidle disable [light\|deep\|all]` | *(no output)* | Sets `mLightEnabled=false` / `mDeepEnabled=false` |
| **enabled** | `cmd deviceidle enabled [light\|deep\|all]` | `1` or `0` | Machine-readable; use for scripting |
| **force-idle** | `cmd deviceidle force-idle [light\|deep]` | *(no text output)* or `"Now idle"` | Sets `mForceIdle=true`; bypasses state machine |
| **unforce** | `cmd deviceidle unforce` | *(no output)* | Clears `mForceIdle`; restores normal operation |
| **step** | `cmd deviceidle step [light\|deep]` | `Stepped to: IDLE_PENDING` etc. | Steps state machine one stage; call repeatedly |
| **get** | `cmd deviceidle get [light\|deep\|force\|screen\|charging\|network]` | `ACTIVE` / `IDLE` / `true` / `false` | Read individual state |
| **motion** | `cmd deviceidle motion` | *(no output)* | Simulates motion event |
| **whitelist** | `cmd deviceidle whitelist [+\|-PACKAGE]` | list of packages | Add/remove app from permanent whitelist |
| **tempwhitelist** | `cmd deviceidle tempwhitelist [-d DURATION] PACKAGE` | *(no output)* | Temporarily whitelist |
| **pre-idle-factor** | `cmd deviceidle pre-idle-factor [0\|1\|2]` | *(no output)* | |
| **reset-pre-idle-factor** | `cmd deviceidle reset-pre-idle-factor` | *(no output)* | |

Source: https://android-shell.se/android/deviceidle/  
Source (step output): https://qiita.com/usagimaru/items/7c549336a9aee447dd97

### `step` verbatim output sequence (deep doze)

```
$ cmd deviceidle step deep
Stepped to: IDLE_PENDING
$ cmd deviceidle step deep
Stepped to: SENSING
$ cmd deviceidle step deep
Stepped to: IDLE
$ cmd deviceidle step deep
Stepped to: IDLE_MAINTENANCE
$ cmd deviceidle step deep
Stepped to: IDLE
```
*(Alternates between IDLE and IDLE_MAINTENANCE after reaching IDLE)*

### `force-idle` error output (when disabled)

```
Unable to go idle; not enabled
```
*(From Android N-preview source: printed when `!mEnabled`)*

### Legacy `dumpsys deviceidle` forms (still work in Android 12–15)

```sh
dumpsys deviceidle force-idle        # deep force-idle (legacy)
dumpsys deviceidle force-idle deep   # explicit deep (Android 7+)
dumpsys deviceidle step              # steps deep state (legacy)
dumpsys deviceidle step light        # steps light state (Android 7+)
dumpsys deviceidle step deep         # steps deep state (Android 7+)
dumpsys deviceidle unforce           # removes force-idle
dumpsys deviceidle enable            # enables both light+deep
dumpsys deviceidle disable           # disables both
```

---

## Finding 4 — Detecting if deviceidle is Present

```sh
# Method 1: service check (fails gracefully, returns exit code)
service check deviceidle >/dev/null 2>&1 && echo "present" || echo "absent"
# Output when present: "Service deviceidle: found" (or simply succeeds)

# Method 2: service list grep (most reliable)
service list 2>/dev/null | grep -q 'deviceidle' && echo "present" || echo "absent"

# Method 3: cmd enabled probe (returns 1/0 or fails with error)
result=$(cmd deviceidle enabled deep 2>/dev/null)
case "$result" in
    1|0) echo "deviceidle present, enabled=$result" ;;
    *)   echo "deviceidle absent or inaccessible" ;;
esac

# Method 4: dumpsys probe (most portable)
dumpsys deviceidle 2>/dev/null | grep -q 'mDeepEnabled' && echo "present" || echo "absent"
```

Source: ProTech Training article (service list | grep deviceidle): https://www.protechtraining.com/blog/post/diving-into-android-m-doze-875

> deviceidle is present on all Android 6.0+ (API 23+) devices that ship GMS. It may be absent on Android Go/Lite or stripped AOSP builds. The service is named `deviceidle` in `service list` output.

---

## Finding 5 — Version Caveats: Android 12 → 15

### Summary table

| Version | API | Constants source | Key renames | New keys | Removed keys |
|---------|-----|-----------------|-------------|----------|--------------|
| 6.0 (M) | 23 | Settings.Global | — | doze introduced | — |
| 7.0 (N) | 24 | Settings.Global | — | light doze added (`mLightState`, `mLightEnabled`) | — |
| 10 | 29 | Settings.Global | — | `QUICK_DOZE_DELAY` state | — |
| **12 (S)** | **31** | **DeviceConfig** `device_idle` | whitelist→allowlist, added `_ms` suffix | `quick_doze_delay_to`, `motion_inactive_to_flex`, `flex_time_short`, `pre_idle_factor_long`, `pre_idle_factor_short`, `use_window_alarms` | removed Settings.Global reading |
| 13 | 33 | DeviceConfig `device_idle` | (same as 12) | minor | — |
| 14 | 34 | DeviceConfig `device_idle` | (same as 12) | minor | — |
| **15 (V)** | **35** | **DeviceConfig** `device_idle` | — | `light_idle_to_initial_flex`, `light_max_idle_to_flex`, `light_idle_increase_linearly`, `light_idle_linear_increase_factor_ms`, `light_idle_flex_linear_increase_factor_ms`, `use_mode_manager` | — |

Source (Android 15 full key list): https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/apex/jobscheduler/service/java/com/android/server/DeviceIdleController.java

### `sensing_to`: NOT removed in any version

`KEY_SENSING_TIMEOUT = "sensing_to"` is confirmed present in Android 12, 13, 14, and 15 source.  
Setting `sensing_to=0` (or `device_config put device_idle sensing_to 0`) skips the motion-sensing phase of deep doze.

### Key rename table (Android ≤11 vs Android 12+)

| Old key (≤ Android 11) | New key (Android 12+) |
|------------------------|----------------------|
| `max_temp_app_whitelist_duration` | `max_temp_app_allowlist_duration_ms` |
| `mms_temp_app_whitelist_duration` | `mms_temp_app_allowlist_duration_ms` |
| `sms_temp_app_whitelist_duration` | `sms_temp_app_allowlist_duration_ms` |
| `notification_whitelist_duration` | `notification_allowlist_duration_ms` |

### Android 12 state machine addition

`STATE_QUICK_DOZE_DELAY` (integer 7, string `"QUICK_DOZE_DELAY"`) was first added in Android 10 but became significant in Android 12 with the activation of Quick Doze by default. When Quick Doze is active (`mQuickDozeActivated=true`), the device skips SENSING/LOCATING and enters doze faster.

### Android 12+ sync lock (prevent cloud reset of device_config)

Google Play Services can reset `device_config` values pushed via ADB (DeviceConfig is backed by a GMS-synced store on Google devices):

```sh
# Disable cloud sync (persist across reboots):
device_config set_sync_disabled_for_tests persistent

# Check sync disabled status:
device_config is_sync_disabled_for_tests

# Re-enable:
device_config set_sync_disabled_for_tests none
```

Source: https://xdaforums.com/t/improve-idle-drain-by-tweaking-android-doze-parameters.4479005/

### Note on Android 14 "reboot required"

Some users report that `device_config put device_idle` values only take effect after reboot on some Android 14 devices/ROMs (e.g., LineageOS 21). This is not universal and may be a ROM-specific behavior. On stock Android 14, values are applied immediately via the `DeviceConfig.OnPropertiesChangedListener` callback.

Source: https://github.com/Akylas/EnforceDoze/issues/6

---

## Finding 6 — Complete Key Reference (Android 12–15)

All keys under `DeviceConfig.NAMESPACE_DEVICE_IDLE` (string value: `"device_idle"`):

| Key string | Default (Android 12) | Description |
|-----------|---------------------|-------------|
| `flex_time_short` | 60,000 ms | Short flex time for alarms |
| `light_after_inactive_to` | 240,000 ms (4 min) | Light doze: delay after inactivity |
| `light_idle_to` | 300,000 ms (5 min) | Light idle initial period |
| `light_idle_factor` | 2.0 | Light idle exponential factor |
| `light_max_idle_to` | 900,000 ms (15 min) | Light idle max period |
| `light_idle_maintenance_min_budget` | 60,000 ms | Min maintenance window |
| `light_idle_maintenance_max_budget` | 300,000 ms | Max maintenance window |
| `min_light_maintenance_time` | 5,000 ms | Min light maintenance period |
| `min_deep_maintenance_time` | 30,000 ms | Min deep maintenance period |
| `inactive_to` | 1,800,000 ms (30 min) | Time before deep doze begins |
| `sensing_to` | 240,000 ms (4 min) | Motion sensing timeout |
| `locating_to` | 30,000 ms | Location fix timeout |
| `location_accuracy` | 20.0 m | Required GPS accuracy |
| `motion_inactive_to` | 600,000 ms (10 min) | Post-motion inactivity time |
| `motion_inactive_to_flex` | 60,000 ms | Flex for motion inactive |
| `idle_after_inactive_to` | 1,800,000 ms (30 min) | Time in INACTIVE before IDLE |
| `idle_pending_to` | 300,000 ms (5 min) | Initial pending idle period |
| `max_idle_pending_to` | 600,000 ms (10 min) | Max pending idle period |
| `idle_pending_factor` | 2.0 | Pending idle exponential factor |
| `quick_doze_delay_to` | 60,000 ms | Quick doze delay |
| `idle_to` | 3,600,000 ms (1 hr) | Deep idle initial period |
| `max_idle_to` | 21,600,000 ms (6 hr) | Deep idle max period |
| `idle_factor` | 2.0 | Deep idle exponential factor |
| `min_time_to_alarm` | 1,800,000 ms (30 min) | Min alarm time to allow idle |
| `max_temp_app_allowlist_duration_ms` | 300,000 ms | Max temp allowlist duration |
| `mms_temp_app_allowlist_duration_ms` | 60,000 ms | MMS temp allowlist duration |
| `sms_temp_app_allowlist_duration_ms` | 20,000 ms | SMS temp allowlist duration |
| `notification_allowlist_duration_ms` | 30,000 ms | Notification allowlist duration |
| `wait_for_unlock` | true | Wait for screen unlock |
| `use_window_alarms` | true | Use windowed alarms |
| `use_mode_manager` | false | Use mode manager (Android 15+) |
| `light_idle_to_initial_flex` | — | Initial flex for light idle (Android 15+) |
| `light_max_idle_to_flex` | — | Max flex for light idle (Android 15+) |
| `light_idle_increase_linearly` | false | Linear increase mode (Android 15+) |
| `light_idle_linear_increase_factor_ms` | — | Linear increase factor (Android 15+) |
| `light_idle_flex_linear_increase_factor_ms` | — | Flex linear increase (Android 15+) |

Source: https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-15.0.0_r1/apex/jobscheduler/service/java/com/android/server/DeviceIdleController.java  
Source: https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-12.0.0_r1/apex/jobscheduler/service/java/com/android/server/DeviceIdleController.java

---

## Risks & Unknowns

1. **`settings put global device_idle_constants` on Android 12+ silently succeeds but has zero effect.** A script that doesn't version-check will appear to work but accomplish nothing. Always detect API level first.
2. **`device_config` values reset by GMS on Google-certified devices.** Use `device_config set_sync_disabled_for_tests persistent` to prevent this (requires ADB or root; this command itself is not persistent across factory resets).
3. **`dumpsys deviceidle` vs `cmd deviceidle` on older Android:** On Android 6.0–6.0.1, only `dumpsys deviceidle` exists; `cmd deviceidle` requires Android 7.0+.
4. **Android 14 some ROMs need reboot** for `device_config` changes to take effect — runtime applicability is not guaranteed on all OEM builds.
5. **`mLightEnabled` / `mDeepEnabled` field format:** They appear on the SAME LINE separated by spaces in the verbatim output, not on separate lines. Regex must account for this: `grep -oP '(?<=mDeepEnabled=)\S+'`.
6. **KEY_SENSING_TIMEOUT (`sensing_to`) still present but 0 is a valid value** meaning "skip sensing entirely." Do not conflate `sensing_to=0` with "key removed."
7. **Small battery devices:** Android 12+ `DeviceIdleController` checks `ActivityManager.isSmallBatteryDevice()` and defaults `inactive_to` and `idle_after_inactive_to` to 15 min (vs 30 min) — any custom setting overrides this.

---

## Recommendation

For a POSIX sh root module targeting Android 12–15:

```sh
SDK=$(getprop ro.build.version.sdk)

if [ "$SDK" -ge 31 ]; then
    # Android 12+: use device_config
    device_config set_sync_disabled_for_tests persistent
    device_config put device_idle inactive_to 30000
    device_config put device_idle light_after_inactive_to 15000
    device_config put device_idle sensing_to 0
    device_config put device_idle motion_inactive_to 0
    device_config put device_idle idle_after_inactive_to 0
    device_config put device_idle idle_pending_to 60000
    device_config put device_idle max_idle_pending_to 120000
    device_config put device_idle idle_factor 2.0
    device_config put device_idle min_time_to_alarm 60000
    device_config put device_idle max_temp_app_allowlist_duration_ms 10000
    device_config put device_idle notification_allowlist_duration_ms 10000
elif [ "$SDK" -ge 23 ]; then
    # Android 6–11: use settings global
    settings put global device_idle_constants \
      'inactive_to=30000,light_after_inactive_to=15000,sensing_to=0,motion_inactive_to=0,idle_after_inactive_to=0,idle_pending_to=60000,max_idle_pending_to=120000,idle_factor=2.0,min_time_to_alarm=60000,max_temp_app_whitelist_duration=10000,notification_whitelist_duration=10000'
fi

# Probe deviceidle presence:
service list 2>/dev/null | grep -q 'deviceidle' || { echo "deviceidle not present"; exit 1; }

# Programmatic enabled check:
ENABLED=$(cmd deviceidle enabled deep 2>/dev/null)
[ "$ENABLED" = "0" ] && cmd deviceidle enable deep
```

Use `cmd deviceidle force-idle deep` only for testing; never force-idle in production modules (it interferes with normal device operation).
