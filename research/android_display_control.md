# Android 12–15 Screen/Display Control — Authoritative Research Report
**Scope:** POSIX sh root module. All commands run as root inside `adb shell` or a Magisk module script.  
**Sources:** AOSP source (android.googlesource.com / cs.android.com), Android developer docs, verified technical write-ups.

---

## TL;DR (5 bullets)

- `peak_refresh_rate` and `min_refresh_rate` are the exact, unchanged key names (Android 11–15); float format `60.0`; delete the key (do not set to 0) to reset.
- `wm size` prints `Physical size: WxH` and optionally `Override size: WxH`; `wm density` mirrors this with `Physical density: N` / `Override density: N`.
- `screen_brightness` is an integer 0–255, but PowerManagerService **clamps** the applied value to `config_screenBrightnessSettingMinimum` (AOSP default **10**); `0` does **not** turn the screen off.
- Sysfs brightness paths are device-specific; the two most common are `/sys/class/leds/lcd-backlight/brightness` (older Qualcomm) and `/sys/class/backlight/panel0-backlight/brightness` (newer Qualcomm); always read `max_brightness` from the same directory.
- Supported refresh rates are reliably parsed from `dumpsys display` via the `mSupportedModes=` block; each entry is `DisplayModeRecord{mMode={id=N, width=W, height=H, fps=F}}`.

---

## Findings

### 1. Refresh Rate Settings

#### 1.1 Exact Key Names
Confirmed from AOSP `Settings.java`:

```java
public static final String PEAK_REFRESH_RATE = "peak_refresh_rate";
public static final String MIN_REFRESH_RATE  = "min_refresh_rate";
```

Both live in `Settings.System` (table: `system`).

**Sources:**
- String constant definition commit: https://android.googlesource.com/platform/frameworks/base/+/e79bd4da196c56cd5610032e705f1261d97f6559/core/java/android/provider/Settings.java  
- Cross-referenced in: https://android.googlesource.com/platform/frameworks/base/+/8e6b83f6f5e299f4d9ef6686671a7fb929886024%5E2..8e6b83f6f5e299f4d9ef6686671a7fb929886024/

#### 1.2 Float Format
The setting is read via `Settings.System.getFloatForUser(...)` internally. The value stored is a standard Java `float` string, e.g. `"60.0"`, `"90.0"`, `"120.0"`, `"120.00001"` (hardware quirk). You must use a decimal point — `settings put system peak_refresh_rate 60` also works (coerced to float), but `60.0` is canonical.

#### 1.3 Commands

```sh
# Read current value (returns "null" if not set)
settings get system peak_refresh_rate
settings get system min_refresh_rate

# Write
settings put system peak_refresh_rate 120.0
settings put system min_refresh_rate  60.0

# Reset to device default (DELETE the key — do NOT set to 0)
settings delete system peak_refresh_rate
settings delete system min_refresh_rate
```

#### 1.4 Default Values and Reset Behavior
From `DisplayModeDirector.java` (the reader of these settings):

```java
// peak_refresh_rate: falls back to mDefaultPeakRefreshRate when key is absent
float peakRefreshRate = Settings.System.getFloatForUser(cr,
    Settings.System.PEAK_REFRESH_RATE, mDefaultPeakRefreshRate, cr.getUserId());

// min_refresh_rate: falls back to 0f when key is absent
float minRefreshRate = Settings.System.getFloatForUser(cr,
    Settings.System.MIN_REFRESH_RATE, 0f, cr.getUserId());
```

- `mDefaultPeakRefreshRate` is device-specific, sourced from `R.integer.config_defaultPeakRefreshRate`.  
  AOSP HEAD default for that resource: **`0`** (meaning "no cap, use highest available").  
  Android 10 shipped it as **`60`**; Android 11+ changed it to **`0`**.
- Deleting `peak_refresh_rate` → device returns to its hardware-maximum rate (governed by `config_defaultPeakRefreshRate`).
- Deleting `min_refresh_rate` → no minimum constraint (`0.0 Hz`).

**Sources:**
- DisplayModeDirector read logic: https://android.googlesource.com/platform//frameworks/base/+/a92ec8fa2665eab0c811ea794393366bfb785feb/services/core/java/com/android/server/display/DisplayModeDirector.java  
- config.xml default value: https://android.googlesource.com/platform/frameworks/base/+/HEAD/core/res/res/values/config.xml  
- AOSP multiple-refresh-rate doc: https://source.android.com/docs/core/graphics/multiple-refresh-rate

#### 1.5 Android Version Caveats
| Android | `peak_refresh_rate` key | `min_refresh_rate` key | Notes |
|---------|------------------------|----------------------|-------|
| 11 (R)  | `peak_refresh_rate` ✓  | `min_refresh_rate` ✓ | Introduced with multi-refresh-rate feature |
| 12 (S)  | unchanged              | unchanged            | No key changes |
| 13 (T)  | unchanged              | unchanged            | No key changes |
| 14 (U)  | unchanged              | unchanged            | No key changes |
| 15 (V)  | unchanged              | unchanged            | No key changes |

The key names have been **stable since Android 11**. Earlier (Android 10), only `peak_refresh_rate` existed on some OEM builds; `min_refresh_rate` was added later in R.

---

### 2. Resolution (`wm size` / `wm density`)

#### 2.1 Exact Output Format
Source: `WindowManagerShellCommand.java` — `printInitialDisplaySize()` / `printInitialDisplayDensity()`

```
# wm size — no override active:
Physical size: 1080x1920

# wm size — override active:
Physical size: 1080x1920
Override size: 720x1280

# wm density — no override active:
Physical density: 420

# wm density — override active:
Physical density: 420
Override density: 320
```

Exact strings: `"Physical size: "`, `"Override size: "`, `"Physical density: "`, `"Override density: "` (note trailing space, then value).

**Source:** https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/wm/WindowManagerShellCommand.java

#### 2.2 Commands

```sh
# Read
wm size           # Physical size: WxH [+ Override size: WxH]
wm density        # Physical density: N [+ Override density: N]

# Write resolution (integers, joined by 'x')
wm size 1080x1920

# Write density (integer, minimum 72 enforced by the tool itself)
wm density 320

# Reset to physical
wm size reset
wm density reset

# Target specific display (Android 12+, optional)
wm size -d 0 1080x1920
wm density -d 0 320
```

#### 2.3 Parsing Override vs Physical

```sh
phys=$(wm size | awk '/Physical size:/{print $3}')
over=$(wm size | awk '/Override size:/{print $3}')   # empty string if no override
phys_dpi=$(wm density | awk '/Physical density:/{print $3}')
over_dpi=$(wm density | awk '/Override density:/{print $3}')

# Effective resolution: use override if set, else physical
eff=${over:-$phys}
```

#### 2.4 Accepted Input Formats
- `WxH` — integers, no suffix (parsed directly)
- `WpxxHpx` — with `px` suffix (stripped, parsed as integer)
- `WdpxHdp` — with `dp` suffix (converted: `dp * density / 160`)

---

### 3. Brightness

#### 3.1 `screen_brightness` Setting

**Key:** `screen_brightness` in `Settings.System`.  
**Type:** Integer, stored as string in the database.  
**Nominal range:** 0–255.  
**Validity check in AOSP:** `return value >= 0 && value <= 255;`

```sh
# Read
settings get system screen_brightness      # returns integer 0-255

# Write
settings put system screen_brightness 128   # midpoint
settings put system screen_brightness 255   # maximum
settings put system screen_brightness 1     # near-minimum (safe floor)
```

**Source:**
- `PowerManagerService.java` (older): https://android.googlesource.com/platform/frameworks/base/+/84e2756c0f3794c6efe5568a9d09101ba689fb39/services/java/com/android/server/power/PowerManagerService.java

#### 3.2 Is 0 Truly Off?
**No.** `PowerManagerService` clamps the applied brightness:

```java
screenBrightness = Math.max(
    Math.min(screenBrightness, mScreenBrightnessSettingMaximum),
    mScreenBrightnessSettingMinimum   // ← enforced floor
);
```

`mScreenBrightnessSettingMinimum` is read from:
```java
mContext.getResources().getInteger(
    com.android.internal.R.integer.config_screenBrightnessSettingMinimum);
```

AOSP default (AOSP HEAD `config.xml`): **`10`**.  
OEMs commonly override this (some set it to 1, others to 20 or higher).  
Writing `screen_brightness 0` will be clamped to at least 10 (or OEM minimum). **Screen off is a separate power state**, not a brightness value.

`PowerManager` also defines (for internal/HAL use):
- `BRIGHTNESS_OFF = 0` — screen off state flag (not the `screen_brightness` setting)
- `BRIGHTNESS_ON = 255` — fully on

**Source:**
- `PowerManager.java` constants: https://android.googlesource.com/platform/frameworks/base/+/master/core/java/android/os/PowerManager.java  
- `config_screenBrightnessSettingMinimum` default: https://android.googlesource.com/platform/frameworks/base/+/HEAD/core/res/res/values/config.xml

#### 3.3 `screen_brightness_mode` Setting

**Key:** `screen_brightness_mode` in `Settings.System`.  
**Values:**
- `0` = `SCREEN_BRIGHTNESS_MODE_MANUAL` → manual control
- `1` = `SCREEN_BRIGHTNESS_MODE_AUTOMATIC` → auto-brightness (requires sensor)

```sh
settings get system screen_brightness_mode
settings put system screen_brightness_mode 0   # manual
settings put system screen_brightness_mode 1   # auto
```

**Source:** `PowerManagerService.java` `mScreenBrightnessModeSetting` reads: https://android.googlesource.com/platform/frameworks/base/+/84e2756c0f3794c6efe5568a9d09101ba689fb39/services/java/com/android/server/power/PowerManagerService.java

#### 3.4 Android 12+ Float Brightness (Internal)
Android 12+ internally uses float brightness (0.0–1.0). A hidden key `screen_brightness_float` (in `Settings.System`) is written by `DisplayPowerController`. It is `@hide` and **not** intended for external use, but it exists and is observed in logs. The integer `screen_brightness` (0–255) remains the public, supported API and continues to work on Android 12–15.

**Source:** `DisplayPowerController.java` main branch: https://android.googlesource.com/platform/frameworks/base.git/+/master/services/core/java/com/android/server/display/DisplayPowerController.java

#### 3.5 Sysfs Backlight Paths

These are **kernel/HAL driver paths** and are **device-specific**. Root is required to write.

| Path | Common devices |
|------|---------------|
| `/sys/class/leds/lcd-backlight/brightness` | Older Qualcomm (Xiaomi, Redmi, POCO, Realme) |
| `/sys/class/backlight/panel0-backlight/brightness` | Newer Qualcomm SoCs, Pixels |
| `/sys/class/backlight/backlight/brightness` | Some NXP, Amlogic boards |
| `/sys/class/backlight/*/brightness` | Glob — catches any above |

**Evidence from production scripts:**
- RisingTreble init script (Android 14 tree): https://github.com/ItsLynix/RisingTreble/blob/android-14.0/rw-system.sh

##### Detecting Which Path Exists

```sh
BL_PATH=""
for candidate in \
    /sys/class/leds/lcd-backlight \
    /sys/class/backlight/panel0-backlight \
    /sys/class/backlight/backlight \
    /sys/class/backlight/*; do
    if [ -f "${candidate}/brightness" ]; then
        BL_PATH="$candidate"
        break
    fi
done

if [ -z "$BL_PATH" ]; then
    echo "No sysfs backlight node found"
    exit 1
fi
```

##### Reading `max_brightness`

```sh
MAX_BL=$(cat "${BL_PATH}/max_brightness")
# Typical values: 255, 1023, 2047, 4095 (device-dependent)
```

**Note:** The sysfs max_brightness does NOT necessarily correspond to Settings.System `screen_brightness` max (255). They are separate scales. The sysfs value maps to the kernel backlight driver range.

##### Writing Brightness via Sysfs (root)

```sh
# Set to 50% of sysfs range (root required)
HALF=$(( MAX_BL / 2 ))
echo "$HALF" > "${BL_PATH}/brightness"

# Direct write (integer in [0, max_brightness])
echo 128 > /sys/class/backlight/panel0-backlight/brightness
```

**SELinux caveat (Android 12+):** The sysfs node may have label `u:object_r:sysfs:s0`, which blocks writes even from root in enforcing mode. A Magisk/KernelSU module may need to:
```sh
chcon u:object_r:sysfs_lcd_writable:s0 "${BL_PATH}/brightness"
chmod 0644 "${BL_PATH}/brightness"
```
Or run with SELinux temporarily set to permissive (risky, OEM-specific).

**Source:** kernel backlight ABI documentation: https://github.com/ArrowOS-Devices/android_kernel_xiaomi_lmi/blob/arrow-12.0/Documentation/ABI/stable/sysfs-class-backlight  
**Source:** kernel.org backlight docs: https://docs.kernel.org/gpu/backlight.html

---

### 4. Detecting Display Capabilities

#### 4.1 `dumpsys display` — Supported Refresh Rates

**Primary method.** Works on Android 10–15 without root.

```sh
dumpsys display | grep -A 20 "mSupportedModes"
```

**Output format** (from `LocalDisplayAdapter.java` `dumpLocked()` + `DisplayModeRecord.toString()` + `Display.Mode.toString()`):

```
mSupportedModes=
  DisplayModeRecord{mMode={id=1, width=1080, height=2340, fps=60.0}}
  DisplayModeRecord{mMode={id=2, width=1080, height=2340, fps=90.0}}
  DisplayModeRecord{mMode={id=3, width=1080, height=2340, fps=120.00001}}
mActiveModeid=3
mDefaultModeId=1
mActiveRenderFrameRate=120.0
```

Fields in each entry (from `Display.Mode.toString()` at commit `33eb07f`):
- `id` — integer mode ID
- `width`, `height` — resolution in pixels
- `fps` — float refresh rate in Hz

**Source:** `Display.Mode.toString()`: https://android.googlesource.com/platform/frameworks/base/+/33eb07f/core/java/android/view/Display.java  
**Source:** `LocalDisplayAdapter.dumpLocked()`: https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/display/LocalDisplayAdapter.java

##### Extracting Just Supported FPS Values (shell one-liner)

```sh
# Works by splitting on commas then matching " fps=VALUE" tokens
dumpsys display | tr ',' '\n' | awk -F= '/^ fps/ { v[$2]=1 } END { for (r in v) print r }'
# Example output:
# 60.0
# 90.0
# 120.00001
```

**Source (Pixel 6 Pro, Android 12):** technique discussed at https://hanki.dev/android-refresh-rate-adb/ and r/GooglePixel thread.

##### Getting the Active Mode ID

```sh
dumpsys display | grep "mActiveModeid"
# Output: mActiveModeid=3
```

#### 4.2 `dumpsys SurfaceFlinger` — Current Refresh Rate

```sh
dumpsys SurfaceFlinger | grep "refresh-rate"
# Output: refresh-rate              : 60.000002 fps
```

This shows the **current active** refresh rate, not all supported rates. Format is consistent on older Android (10–11); on Android 12+ the output may differ. Prefer `dumpsys display` for capability detection.

**Source:** Real SurfaceFlinger output: https://gist.github.com/eseidelGoogle/d9c6ceb79d0960f6ed6de27302c9372f

#### 4.3 Getting Current `wm size` as a Capability Check

```sh
# Physical resolution (capability, not setting)
wm size | grep "Physical size" | awk '{print $3}'
# e.g.: 1080x2340

# Physical DPI
wm density | grep "Physical density" | awk '{print $3}'
# e.g.: 420
```

---

## Risks and Unknowns

1. **`config_screenBrightnessSettingMinimum` is OEM-overridable.** The AOSP default is 10, but devices may use 1, 5, 15, or 20. Writing `screen_brightness 0` is safe (won't crash) but will be clamped — always test the floor on target device.

2. **Sysfs backlight paths are hardware-specific.** There is no universally guaranteed path. The glob `/sys/class/backlight/*` covers most cases but will break if multiple backlight nodes exist (e.g., keyboard + screen). Always validate with `-f` checks and read `max_brightness` before writing.

3. **SELinux blocks sysfs writes on Android 12+ in enforcing mode.** Even root processes may be denied write access to `/sys/class/leds/lcd-backlight/brightness` unless SELinux context is correct. Magisk modules run `post-fs-data` with SELinux bypassed, but `service.d` scripts may not. Test with `getenforce`; use `chcon` if needed.

4. **`dumpsys display` format may vary by Android version.** The `mSupportedModes=` block format is confirmed Android 10–15 but relies on internal dump format (not a public API). OEMs (Samsung, MIUI) may add additional fields or change indentation. The comma-split awk trick (`tr ',' '\n' | awk -F= '/^ fps/'`) is more resilient than line-based parsing.

5. **`screen_brightness_float` (Android 12+):** If an OEM writes only float brightness internally and ignores `screen_brightness`, the integer setting may not have effect. In practice this is rare — the float setting is a parallel path, and the integer setting still triggers `SettingsObserver` callbacks in `DisplayPowerController`. No confirmed breakage found as of Android 15.

6. **`peak_refresh_rate` value `0.0`:** Some community guides write `min_refresh_rate 0` to "unlock" all apps to maximum rate. This is a valid value (same as deleting the key) because the default fallback for `min_refresh_rate` is `0f`. However, writing `peak_refresh_rate 0.0` may behave differently from deleting it on some OEM firmware (forces the value to 0 rather than letting it fall back to `mDefaultPeakRefreshRate`). **Prefer `settings delete`** for a clean reset.

---

## Recommendation

For a POSIX sh root module targeting Android 12–15:

**Refresh rate:**
```sh
# Limit to 60 Hz
settings put system peak_refresh_rate 60.0
settings put system min_refresh_rate 60.0

# Restore (DELETE — do not write 0)
settings delete system peak_refresh_rate
settings delete system min_refresh_rate
```

**Resolution / DPI:**
```sh
# Override (integers)
wm size 1080x1920
wm density 320

# Restore
wm size reset
wm density reset
```

**Brightness:**
```sh
# Disable auto-brightness, set manual level (~50%)
settings put system screen_brightness_mode 0
settings put system screen_brightness 128

# Re-enable auto-brightness
settings put system screen_brightness_mode 1
```

**Sysfs brightness (root, when Settings API is insufficient):**
```sh
BL_PATH=""
for c in /sys/class/leds/lcd-backlight /sys/class/backlight/panel0-backlight /sys/class/backlight/*; do
  [ -f "$c/brightness" ] && BL_PATH="$c" && break
done
[ -n "$BL_PATH" ] && echo "$(( $(cat "$BL_PATH/max_brightness") / 2 ))" > "$BL_PATH/brightness"
```

**Detect supported refresh rates:**
```sh
dumpsys display | tr ',' '\n' | awk -F= '/^ fps/ {v[$2]=1} END {for (r in v) print r}'
```
