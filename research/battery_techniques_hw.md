# Android Root Battery-Saving Techniques — Hardware Layer
## CPU, GPU, Charging Control, Thermal, Screen

> **Scope:** Root required; no custom kernel required. Paths valid for Android 10–14, GKI 2.0 kernels.
> **Safety rule for every write:** Always check the path exists before writing:
> ```bash
> [ -f /sys/path/to/node ] && echo value > /sys/path/to/node
> ```

---

## SUMMARY (TL;DR)

- **CPU**: Use `schedutil` or `powersave` governor; cap `scaling_max_freq` on policy0/policy4/policy7; hotplug cpu1–cpu7 (never cpu0); constrain background tasks to little cores via `/dev/cpuset/background/cpus`.
- **GPU**: Cap Adreno via `/sys/class/kgsl/kgsl-3d0/devfreq/governor` (`msm-adreno-tz` → `powersave`) and `max_gpuclk`; Mali via devfreq `min_freq`/`max_freq` and `power_policy battery_and_demand`.
- **Charging**: Write to `/sys/class/power_supply/battery/constant_charge_current_max` (µA); stop charging via `charging_enabled`; cap voltage via `voltage_max`; paths vary wildly by OEM — probe before write.
- **Thermal**: Disable individual zones via `echo disabled > /sys/class/thermal/thermal_zone<N>/mode`; replace `/vendor/etc/thermal-engine.conf` via Magisk module; stop `thermal-engine` service for testing only.
- **Screen**: `settings put system peak_refresh_rate 60.0`; `wm size` / `wm density`; `settings put system screen_brightness 80`.

---

## SECTION A — CPU

### A.1 Governor Switching

**Base sysfs path:**
```
/sys/devices/system/cpu/cpufreq/policy<N>/scaling_governor
```
Symlinked also at:
```
/sys/devices/system/cpu/cpu<N>/cpufreq/scaling_governor
```

**List available governors for a policy:**
```bash
cat /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors
```

**Apply a governor to all policies at once (root shell):**
```bash
for f in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
    echo schedutil > "$f"
done
```

**Common governors and battery-saving characteristic:**

| Governor | Best for battery? | Notes |
|---|---|---|
| `schedutil` | ✅ Yes (preferred) | Integrates with CFS scheduler, hooks `cpufreq_update_util`. GKI default since Android 10+. |
| `interactive` | ✅ Good | Legacy Qualcomm/HiSilicon default; deprecated in GKI kernels (not in mainline ≥5.10). |
| `powersave` | ✅ Extreme | Locks to minimum frequency. Aggressive — hurts responsiveness. |
| `conservative` | ⚠️ Moderate | Steps up/down slowly; poor for bursty workloads. |
| `ondemand` | ⚠️ Moderate | Classic Linux governor; spikes to max quickly. |
| `performance` | ❌ No | Locks to maximum frequency. |
| `userspace` | ↕ Manual | Allows direct frequency writes via `scaling_setspeed`. |

**Sources:**
- Linux Kernel CPUFreq docs: https://docs.kernel.org/admin-guide/pm/cpufreq.html
- Android kernel governors.txt: https://android.googlesource.com/kernel/common/+/a7827a2a60218b25f222b54f77ed38f57aebe08b/Documentation/cpu-freq/governors.txt

---

### A.2 Frequency Capping

**Enumerate available frequencies (read-only, in kHz):**
```bash
cat /sys/devices/system/cpu/cpufreq/policy0/scaling_available_frequencies
# Example output: 300000 576000 768000 1017600 1248000 1324800 1516800 1612800 1708800 1804800
```

**Set maximum frequency cap (in kHz):**
```bash
# Cap little cores (policy0) to 1.2 GHz
echo 1248000 > /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq

# Cap big/gold cores (policy4) to 1.8 GHz
echo 1804800 > /sys/devices/system/cpu/cpufreq/policy4/scaling_max_freq

# Cap prime core (policy7) to 2.4 GHz
echo 2400000 > /sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq
```

**Set minimum frequency (floor):**
```bash
echo 300000 > /sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq
```

> **Important:** All frequency values are in **kHz** as plain integer strings. `scaling_max_freq` must be ≥ current `scaling_min_freq`.

**Sources:**
- https://docs.kernel.org/admin-guide/pm/cpufreq.html
- https://askubuntu.com/questions/783183/cpu-frequency-scaling-stuck-2-80-ghz-and-its-not-going-down

---

### A.3 Core Hotplug / Disable

**Sysfs path:**
```
/sys/devices/system/cpu/cpu<N>/online
```

**Rules:**
- `cpu0` **cannot** be offlined — it is the boot CPU and kernel anchor. Writing `0` to it will return an error.
- `cpu1` through `cpu7` (or however many cores exist) can be offlined.

```bash
# Offline cpu4 through cpu7 (big cores) — aggressive power saving
for i in 4 5 6 7; do
    echo 0 > /sys/devices/system/cpu/cpu${i}/online
done

# Bring them back online
for i in 4 5 6 7; do
    echo 1 > /sys/devices/system/cpu/cpu${i}/online
done

# Check which cores are online
for i in $(seq 0 7); do
    echo -n "cpu${i}: "; cat /sys/devices/system/cpu/cpu${i}/online 2>/dev/null || echo "cannot be offlined"
done
```

**Sources:**
- https://xilinx-wiki.atlassian.net/wiki/spaces/A/pages/1417117726 (CPU Hotplug AMD/Xilinx)
- https://www.kernel.org/doc/html/v6.6/admin-guide/cgroup-v1/cpusets.html

---

### A.4 Qualcomm big.LITTLE Topology (Snapdragon 8xx)

Qualcomm Kryo CPUs use ARM big.LITTLE across 2–3 clusters. The cpu numbering follows a consistent pattern verified in Systrace traces:

| CPU#     | Cluster Role    | Snapdragon 845 | Snapdragon 855/865 | Snapdragon 8 Gen 1/2 |
|---|---|---|---|---|
| cpu0–cpu3 | LITTLE / Silver (efficiency) | 4× A55 @ ≤1.8 GHz | 4× A55 @ ≤1.8 GHz | 3–4× efficiency cores |
| cpu4–cpu6 | BIG / Gold (performance)     | 4× A75 @ ≤2.8 GHz | 3× A76 Gold @ ≤2.4 GHz | 3–4× Gold performance |
| cpu7      | Prime (peak performance)     | N/A            | 1× A76 Gold+ @ ≤2.84 GHz | 1× X2/X3 Prime @ ≤3.2 GHz |

**Corresponding CPUfreq policies (typical Snapdragon 8xx):**

```
/sys/devices/system/cpu/cpufreq/policy0/   → cpu0–cpu3 (little cluster)
/sys/devices/system/cpu/cpufreq/policy4/   → cpu4–cpu6 (gold cluster)
/sys/devices/system/cpu/cpufreq/policy7/   → cpu7      (prime cluster)
```

**Verify your device's topology:**
```bash
# Show which CPUs belong to each policy
for p in /sys/devices/system/cpu/cpufreq/policy*/; do
    echo "$p => $(cat ${p}affected_cpus)"
done
```

**Sources:**
- https://androidperformance.com/en/2019/12/21/Android-Systrace-CPU/
- https://docs.qualcomm.com/bundle/publicresource/topics/80-70014-10/2-performance-features.html
- https://www.qualcomm.com/content/dam/qcomm-martech/dm-assets/documents/Snapdragon-8-Gen-2-Product-Brief.pdf

---

### A.5 CPUset (CPU Affinity via cgroups)

Android uses cpusets (cgroup v1 cpuset subsystem) mounted at `/dev/cpuset`. These restrict which CPU cores each class of task may use.

**Default cpuset groups and CPU assignments (Google/AOSP defaults):**

| cpuset group | Path | Default CPUs |
|---|---|---|
| top-app (active foreground UI) | `/dev/cpuset/top-app/cpus` | `0-7` |
| foreground (visible non-UI) | `/dev/cpuset/foreground/cpus` | `0-7` |
| foreground/boost | `/dev/cpuset/foreground/boost/cpus` | `4-7` (big cores only) |
| background | `/dev/cpuset/background/cpus` | `0-7` |
| system-background | `/dev/cpuset/system-background/cpus` | `0-3` (little cores only) |

**Battery-saving tweak — restrict background tasks to little cores:**
```bash
# Force background tasks to little cores only (cpu0-cpu3)
echo "0-3" > /dev/cpuset/background/cpus
echo "0-3" > /dev/cpuset/system-background/cpus

# Assign a PID to a cpuset
echo <PID> > /dev/cpuset/background/tasks

# Read current assignment
cat /dev/cpuset/top-app/cpus
```

**Sources:**
- https://androidperformance.com/en/2019/12/21/Android-Systrace-CPU/
- https://android.googlesource.com/kernel/common/+/bcmdhd-3.10/Documentation/cgroups/cpusets.txt
- https://android.stackexchange.com/questions/208471/why-does-the-number-of-available-cpu-cores-change

---

## SECTION B — GPU

### B.1 Adreno GPU (Qualcomm) — kgsl-3d0

**Base sysfs path:**
```
/sys/class/kgsl/kgsl-3d0/
```

**Key control nodes:**

| Node | Path | Description |
|---|---|---|
| Current GPU clock | `/sys/class/kgsl/kgsl-3d0/gpuclk` | Current clock in Hz (read) |
| Max GPU clock cap | `/sys/class/kgsl/kgsl-3d0/max_gpuclk` | Write max allowed clock in Hz |
| devfreq governor | `/sys/class/kgsl/kgsl-3d0/devfreq/governor` | e.g., `msm-adreno-tz`, `powersave`, `performance` |
| Available frequencies | `/sys/class/kgsl/kgsl-3d0/devfreq/available_frequencies` | Or fall back to: |
| Available frequencies (alt) | `/sys/class/kgsl/kgsl-3d0/gpu_available_frequencies` | Space-separated Hz values |
| Number of power levels | `/sys/class/kgsl/kgsl-3d0/num_pwrlevels` | Integer; level 0 = highest freq |
| Min power level | `/sys/class/kgsl/kgsl-3d0/min_pwrlevel` | Higher number = lower freq |
| Max power level | `/sys/class/kgsl/kgsl-3d0/max_pwrlevel` | 0 = highest, (num_pwrlevels-1) = lowest |
| GPU bus split | `/sys/class/kgsl/kgsl-3d0/bus_split` | `0` to disable bus split for perf |
| devfreq pwrscale | `/sys/class/kgsl/kgsl-3d0/pwrscale` | `1` enabled / `0` disabled |

> **Power level numbering is INVERTED:** Level 0 = maximum frequency, level (N-1) = minimum frequency. To save power, raise `min_pwrlevel`.

**Cap Adreno GPU frequency (battery saving):**
```bash
KGSL="/sys/class/kgsl/kgsl-3d0"

# Switch to powersave governor (lowest frequency)
echo powersave > ${KGSL}/devfreq/governor

# OR: use msm-adreno-tz with a max clock cap
echo msm-adreno-tz > ${KGSL}/devfreq/governor

# Find available frequencies first
cat ${KGSL}/devfreq/available_frequencies
# Example: 180000000 257000000 342000000 414000000 525000000 596000000 670000000

# Cap to a mid-range frequency (e.g., 342 MHz)
echo 342000000 > ${KGSL}/max_gpuclk

# Force GPU to a specific power level (e.g., level 4 of 6 levels)
NUM=$(cat ${KGSL}/num_pwrlevels)
echo 4 > ${KGSL}/min_pwrlevel
echo 4 > ${KGSL}/max_pwrlevel
```

**Script to lock Adreno at a specific frequency (adapted from AOSP perf-test-scripts):**
```bash
#!/system/bin/sh
KGSL="/sys/class/kgsl/kgsl-3d0"
TARGET_FREQ=257000000   # Hz, choose from available_frequencies

# Stop competing daemons
stop thermal-engine
stop perfd

# Disable devfreq scaling
echo performance > ${KGSL}/devfreq/governor
echo -n ${TARGET_FREQ} > ${KGSL}/max_gpuclk
echo -n ${TARGET_FREQ} > ${KGSL}/gpuclk
```

**Sources:**
- AOSP set-gpu-freq script: https://android.googlesource.com/platform/frameworks/rs/+/refs/tags/android-11.0.0_r13/perf-test-scripts/set-gpu-freq
- Qualcomm debug guide (snippet): https://docs.qualcomm.com/doc/80-70018-19/topic/debug.html
- Qualcomm configure GPU guide: https://docs.qualcomm.com/doc/80-70020-10/topic/14-configure.html
- AOSP cpuinfo dump script: https://android.googlesource.com/platform/external/cpuinfo/+/refs/heads/android-s-beta-4/scripts/android-device-dump.py

---

### B.2 Mali GPU (MediaTek / Samsung Exynos / others)

Mali GPU sysfs paths are **SoC-specific** because they are platform device drivers. The base directory is under `/sys/devices/platform/<soc-address>.gpu/`.

**Mali Bifrost driver (newer Mali, e.g., MediaTek Dimensity, Exynos):**

```
# Governor
/sys/devices/platform/soc/<addr>.gpu/misc/mali0/device/devfreq/<addr>.gpu/governor

# Min/Max frequency (Hz)
/sys/devices/platform/soc/<addr>.gpu/misc/mali0/device/devfreq/<addr>.gpu/min_freq
/sys/devices/platform/soc/<addr>.gpu/misc/mali0/device/devfreq/<addr>.gpu/max_freq

# Available frequencies
/sys/devices/platform/soc/<addr>.gpu/misc/mali0/device/devfreq/<addr>.gpu/available_frequencies

# Power policy (Mali-specific)
/sys/class/misc/mali0/device/power_policy
# Valid values: always_on, coarse_demand, adaptive, demand, always_on_demand
# Battery-saving value:
echo demand > /sys/class/misc/mali0/device/power_policy
```

**Mali Panfrost driver (open-source driver, some MediaTek devices):**
```
/sys/devices/platform/soc/<addr>.gpu/devfreq/<addr>.gpu/governor
/sys/devices/platform/soc/<addr>.gpu/devfreq/<addr>.gpu/min_freq
/sys/devices/platform/soc/<addr>.gpu/devfreq/<addr>.gpu/max_freq
```

**Discovery approach (find the actual paths):**
```bash
# Find Mali devfreq governor node
find /sys/devices/platform -name "governor" 2>/dev/null | grep -i "gpu\|mali"

# Find power_policy node
find /sys -name "power_policy" 2>/dev/null

# Alternative: check /sys/class/misc/mali0
ls /sys/class/misc/mali0/device/devfreq/
```

**Battery-saving commands:**
```bash
MALI_DEVFREQ=$(find /sys/devices/platform -name "governor" 2>/dev/null | grep -i "gpu\|mali" | head -1 | xargs dirname)

# Set governor to powersave
echo powersave > ${MALI_DEVFREQ}/governor

# Cap max frequency (example: 350 MHz on Mali-G78)
echo 350000000 > ${MALI_DEVFREQ}/max_freq

# Set power policy to demand (power gating on idle)
[ -f /sys/class/misc/mali0/device/power_policy ] && \
    echo demand > /sys/class/misc/mali0/device/power_policy
```

**Available devfreq governors:** `userspace`, `powersave`, `performance`, `simple_ondemand`

**Sources:**
- https://docs.linuxfactory.or.kr/guides/overclock.html
- https://www.lei.chat/posts/android-linux-gpu-drivers-internals-and-resources/
- https://unix.stackexchange.com/questions/679194/nanopi-mali-gpu-doesnt-want-to-increase-frequency
- https://github.com/ARM-software/ComputeLibrary/issues/225

---

## SECTION C — Charging Control

### C.1 Standard Linux Power Supply Class Paths

All paths are under `/sys/class/power_supply/<node>/`. Common node names:
- `battery` — most Android devices
- `bms` — Battery Management System (Qualcomm SMB charger)
- `usb` — USB charger
- `dc` — wireless/DC charger

**Standard attribute names (from Linux power_supply_class spec, units in µA/µV/µAh):**

| Attribute | Path | Description | Unit |
|---|---|---|---|
| Charging on/off | `battery/charging_enabled` | `1`=charging, `0`=stop | boolean |
| Current limit | `battery/constant_charge_current_max` | Max charge current | µA |
| Voltage limit | `battery/constant_charge_voltage_max` | Max charge voltage | µV |
| Voltage (alt) | `battery/voltage_max` | Voltage cap (OEM variant) | µV |
| Charge limit | `battery/charge_control_limit` | SIOP/thermal current limit | integer |
| Charge limit max | `battery/charge_control_limit_max` | Maximum value of above | integer |
| Designed capacity | `battery/charge_full_design` | Factory rated capacity | µAh |
| Measured full | `battery/charge_full` | Last full charge reading | µAh |
| Input current limit | `usb/input_current_limit` | Limit from USB input | µA |

**Source:** https://android.googlesource.com/kernel/mediatek/+/android-mtk-3.18/Documentation/power/power_supply_class.txt

---

### C.2 Qualcomm (Snapdragon / PMIC) Paths

Qualcomm uses the SMB charger (PMIC-based). Paths depend on PMIC variant (PMI8998, PM8150B, etc.):

```bash
# Stop charging immediately (toggle)
echo 0 > /sys/class/power_supply/battery/charging_enabled

# Set charge current limit (e.g., 1000 mA = 1000000 µA)
echo 1000000 > /sys/class/power_supply/battery/constant_charge_current_max

# Set max charge voltage (e.g., 4.2V = 4200000 µV to limit charge to ~85%)
echo 4200000 > /sys/class/power_supply/battery/constant_charge_voltage_max
# OR on some Qualcomm devices:
echo 4200000 > /sys/class/power_supply/battery/voltage_max
echo 4200000 > /sys/class/power_supply/bms/voltage_max

# Wireless charging voltage limit (Pixel devices)
echo 9000000 > /sys/class/power_supply/wireless/voltage_max
```

**Qualcomm fast charge toggle:**
```bash
# Some Qualcomm kernels expose fast_charge via USB boost
echo 0 > /sys/class/power_supply/usb/boost_current
echo 0 > /sys/class/power_supply/charger/boost_current

# Force fast charge (kernel module path, where available)
echo 1 > /sys/kernel/fast_charge/force_fast_charge
```

---

### C.3 MediaTek Paths

MediaTek exposes charging via `/proc/`:

```bash
# Stop charging (0=stop, 1=normal)
echo "0 0" > /proc/mtk_battery_cmd/current_cmd

# Re-enable charging
echo "0 1" > /proc/mtk_battery_cmd/en_power_path

# Current control (format: "<cmd>::<value>")
# Check kernel source for exact syntax per MTK platform
cat /proc/mtk_battery_cmd/current_cmd
```

---

### C.4 OEM-Specific Variability

| OEM | Known paths | Notes |
|---|---|---|
| Samsung (Galaxy) | `battery/batt_slate_mode` | `1`=restrict charging; preferred over `store_mode` |
| Samsung (alt) | `battery/store_mode` | Stops at 70%; use `batt_slate_mode` instead |
| Samsung | `battery/siop_level` | 0–100 scale current limit |
| Xiaomi/MIUI | `battery/charging_enabled` | Standard path usually works |
| OnePlus | `battery/charging_enabled` | Standard + Warp/Dash charge toggle via vendor props |
| Google Pixel | `battery/charging_enabled`, `wireless/voltage_max` | Standard paths |

---

### C.5 Safe Probing Pattern

Always verify paths exist and are writable before any write operation:

```bash
# Safe write function
safe_write() {
    local path="$1" value="$2"
    if [ -f "$path" ] && [ -w "$path" ]; then
        echo "$value" > "$path"
        echo "[OK] $path = $value"
    else
        echo "[SKIP] $path not found or not writable"
    fi
}

# Usage:
safe_write /sys/class/power_supply/battery/constant_charge_current_max 1000000
safe_write /sys/class/power_supply/battery/charging_enabled 0
```

---

### C.6 Advanced Charging Controller (ACC) Module

**ACC** is the leading Magisk/KernelSU/APatch module for charging control. It auto-detects the correct sysfs paths for each device, handles path enumeration from a built-in database (`ctrl-files.sh`), and provides a simple config API.

```bash
# Install via Magisk/KernelSU module manager from:
# https://github.com/VR-25/acc

# After install, configure via acc daemon:
acc --set max_charging_current=1000   # mA
acc --set max_charging_voltage=4200   # mV (limits to ~85% capacity)
acc --set pause_charging_at=80        # Stop charging at 80%
acc --set resume_charging_at=20       # Resume at 20%
```

ACC supports Qualcomm, MediaTek, Samsung, and others without requiring the user to know the specific sysfs path.

**Source:** https://github.com/VR-25/acc

---

## SECTION D — Thermal Control

### D.1 Thermal Zone sysfs Interface

**Base path:** `/sys/class/thermal/thermal_zone<N>/`

**Key attributes:**

| Attribute | Path | Access | Description |
|---|---|---|---|
| Temperature | `.../temp` | RO | Current temp in **millidegrees Celsius** (37000 = 37°C) |
| Type/name | `.../type` | RO | Human-readable zone name (e.g., `tsens_tz_sensor0`) |
| Operating mode | `.../mode` | RW | `enabled` or `disabled` |
| Governor/policy | `.../policy` | RW | Thermal governor (e.g., `step_wise`, `power_allocator`) |
| Available policies | `.../available_policies` | RO | List of valid governors |

**Trip point attributes:**
```
/sys/class/thermal/thermal_zone<N>/trip_point_<M>_temp   # Temperature threshold in milli°C
/sys/class/thermal/thermal_zone<N>/trip_point_<M>_type   # Type: critical, passive, active0, active1
/sys/class/thermal/thermal_zone<N>/trip_point_<M>_hyst   # Hysteresis in milli°C
```

**Read all thermal zones:**
```bash
for zone in /sys/class/thermal/thermal_zone*/; do
    name=$(cat "${zone}type" 2>/dev/null)
    temp=$(cat "${zone}temp" 2>/dev/null)
    printf "%s  type=%-30s  temp=%s milli°C\n" "$zone" "$name" "$temp"
done
```

**Disable a specific thermal zone (prevents kernel throttling action):**
```bash
echo disabled > /sys/class/thermal/thermal_zone5/mode
```

**Raise trip point temperatures (reduce throttling threshold, dangerous):**
```bash
# Read current trip point
cat /sys/class/thermal/thermal_zone5/trip_point_0_temp

# Raise it (units: milli°C; 80000 = 80°C)
echo 80000 > /sys/class/thermal/thermal_zone5/trip_point_0_temp
```

> ⚠️ **WARNING:** Disabling thermal zones or raising trip points can cause hardware damage. Use only for debugging or with appropriate monitoring.

**Sources:**
- Linux kernel thermal sysfs API: https://docs.kernel.org/driver-api/thermal/sysfs-api.html
- Qualcomm thermal zone customization: https://docs.qualcomm.com/doc/80-80022-30/topic/thermalzone.html
- Android kernel msm thermal docs: https://android.googlesource.com/kernel/msm/+/android-7.1.0_r0.2/Documentation/thermal/sysfs-api.txt

---

### D.2 Qualcomm thermal-engine (Android ≤11 / pre-QTI HAL)

**Config file location:**
```
/vendor/etc/thermal-engine.conf
```
(also sometimes: `/system/etc/thermal-engine.conf` on older devices)

**Stop thermal-engine (runtime only — reverts on reboot):**
```bash
stop thermal-engine
# Or via setprop:
setprop ctl.stop thermal-engine
```

**Re-enable:**
```bash
start thermal-engine
```

**Replace config persistently (Magisk module approach):**
```
Module structure:
/system/vendor/etc/thermal-engine.conf  (via Magisk overlay)
```
Place a modified `thermal-engine.conf` that raises temperature thresholds or removes aggressive throttle rules. The stock file has skin temperature thresholds as low as 40°C; raising to 48–50°C reduces unnecessary throttling.

**Sources:**
- https://xdaforums.com/t/where-is-thermal-engine-conf-on-pixel-2-need-to-hack-thermal-throttling.3779715/
- https://android.googlesource.com/platform/frameworks/base/+/master/libs/hwui/tests/scripts/prep_ryu.sh
- https://gist.github.com/mightbxg/dffae219f1f1cf45bfd08c5e9246240d

---

### D.3 QTI Thermal HAL (Android 12+)

On Android 12+ with Qualcomm GKI devices, the thermal system moved from `thermal-engine` to the **QTI Thermal HAL**:

- **HAL binary:** `/vendor/bin/hw/android.hardware.thermal-service.qti`
- **RC file:** `/vendor/etc/init/android.hardware.thermal-service.qti.rc`
- **Service name:** `vendor.thermal-hal-2-0` (or `android.hardware.thermal-service.qti`)

**Stop the QTI thermal HAL service (testing only):**
```bash
# Android 12+ service name
setprop ctl.stop vendor.thermal-hal-2-0
# or
stop vendor.thermal-hal-2-0
```

**Check which thermal services are running:**
```bash
getprop | grep -i thermal
ps -A | grep -i thermal
```

**Android 12+ thermal mitigation** operates through `IThermal` HAL 2.0 which the framework queries for `ThrottlingSeverity` levels (NONE, LIGHT, MODERATE, SEVERE, CRITICAL, EMERGENCY, SHUTDOWN). The HAL reads from thermal zone sysfs nodes.

> ⚠️ Disabling the thermal HAL service on Android 12+ may trigger framework-level error logging and potentially reboot loops on some OEM builds. The safer approach is raising individual zone trip points or disabling specific zones via sysfs.

**Sources:**
- https://source.android.com/docs/core/power/thermal-mitigation
- https://github.com/AOSPA/android_hardware_qcom_thermal/blob/beryl/android.hardware.thermal-service.qti.rc
- https://android.googlesource.com/device/google/wahoo/+/5a765761461e28ddf9e2f138d176b28820af95ea

---

### D.4 Kernel thermal_core — Per-Zone Disable

Unlike stopping the userspace daemon, you can selectively disable kernel-driven thermal zones:

```bash
# Disable all thermal zones (extreme — not recommended in production)
for zone in /sys/class/thermal/thermal_zone*/mode; do
    echo disabled > "$zone"
done

# Disable only CPU thermal zones selectively
for zone in /sys/class/thermal/thermal_zone*/; do
    type=$(cat "${zone}type" 2>/dev/null)
    if echo "$type" | grep -qi "cpu\|tsens\|skin"; then
        echo disabled > "${zone}mode"
    fi
done

# Re-enable all zones
for zone in /sys/class/thermal/thermal_zone*/mode; do
    echo enabled > "$zone"
done
```

Writing `disabled` to the `mode` attribute prevents kernel thermal driver action on trip points but keeps the sensor reporting temperature values.

---

## SECTION E — Screen

### E.1 Refresh Rate Control (Android 12+)

Android 12+ exposes refresh rate as `Settings.System` keys. Values are stored as floating-point strings.

**API keys:**
- `Settings.System.PEAK_REFRESH_RATE` = `"peak_refresh_rate"`
- `Settings.System.MIN_REFRESH_RATE` = `"min_refresh_rate"`

**Commands:**
```bash
# Read current values
settings get system peak_refresh_rate
settings get system min_refresh_rate

# Force 60 Hz (battery saving)
settings put system peak_refresh_rate 60.0
settings put system min_refresh_rate 60.0

# Force 90 Hz
settings put system peak_refresh_rate 90.0
settings put system min_refresh_rate 60.0   # Allow drop to 60 Hz when idle

# Restore system default (delete the override)
settings delete system peak_refresh_rate
settings delete system min_refresh_rate
```

> **Behavior:** `peak_refresh_rate` caps the maximum. `min_refresh_rate` sets the floor. Setting both to the same value locks the rate. Android's `DisplayManager` reads `Settings.System.PEAK_REFRESH_RATE` and calls `setFrameRate()` / `setDesiredDisplayModeSpecs()` internally.

**Source:**
- AOSP multiple-refresh-rate docs: https://source.android.com/docs/core/graphics/multiple-refresh-rate
- https://xdaforums.com/t/force-change-screen-refresh-rate-to-96hz.4073867/

---

### E.2 Resolution and Density

**Window Manager (wm) commands — work without root, but root helps avoid ADB requirement:**
```bash
# Read current resolution
wm size

# Set resolution (WxH in pixels)
wm size 1080x2340

# Restore original resolution
wm size reset

# Read current density
wm density

# Set DPI (lower = larger UI elements, less GPU work)
wm density 360

# Restore original density
wm density reset
```

**Effect on battery:** Lower resolution and lower density = fewer pixels the GPU must render per frame. For example, dropping from 1440p to 1080p can reduce GPU load by ~44%.

**Source:**
- https://stackoverflow.com/questions/18500611/android-how-to-use-adb-shell-wm-to-simulate-other-devices
- https://android.stackexchange.com/questions/44480/a-way-to-get-the-current-resolution-size-and-dpi-from-the-command-line-terminal

---

### E.3 Brightness Control

**Manual brightness (requires `screen_brightness_mode` = 0 first):**
```bash
# Disable auto-brightness (mode 0 = manual, mode 1 = automatic)
settings put system screen_brightness_mode 0

# Set brightness level (0–255 scale on most devices)
settings put system screen_brightness 80     # ~31% brightness
settings put system screen_brightness 128    # 50% brightness
settings put system screen_brightness 20     # Very dim (~8%)

# Re-enable auto-brightness
settings put system screen_brightness_mode 1
```

**Read current brightness:**
```bash
settings get system screen_brightness
settings get system screen_brightness_mode
```

**Alternative sysfs path (direct backlight control — device-specific):**
```bash
# Find the backlight node
ls /sys/class/backlight/

# Read max brightness
cat /sys/class/backlight/panel0-backlight/max_brightness

# Set brightness (scale depends on max_brightness value)
echo 150 > /sys/class/backlight/panel0-backlight/brightness
```

**Source:**
- https://dev.to/larsonzhong/most-complete-adb-commands-4pcg
- https://xdaforums.com/t/change-screen-resolution.4365571/

---

## RISKS AND CAVEATS

1. **Sysfs path variability is extreme.** Every OEM, SoC vendor, and Android version can expose different paths. Always enumerate paths with `find` or `ls` rather than hard-coding them.

2. **Charging voltage manipulation is dangerous.** Writing incorrect values to `constant_charge_voltage_max` can damage the battery or cause swelling. Cap to no lower than 4050000 µV (4.05V) unless you understand your battery chemistry.

3. **Thermal zone disabling can cause hardware damage.** Raised or disabled thermal zones remove software protection from hardware. Monitor temperature independently if disabling zones.

4. **cpu0 cannot be offlined.** Writing `0` to `/sys/devices/system/cpu/cpu0/online` returns `-EINVAL` and is a no-op, but some scripts may not handle the error gracefully.

5. **thermal-engine stop is not persistent.** The service will restart on reboot. Use Magisk/KernelSU overlays for persistent config changes to `/vendor/etc/`.

6. **Android 12+ QTI thermal HAL.** Stopping the HAL service may cause logcat storms or trigger watchdog reboots on some builds. Prefer per-zone sysfs approach.

7. **Governor availability varies.** `interactive` is not present on GKI 5.10+ kernels. `schedutil` is the GKI standard. Check `scaling_available_governors` before writing.

8. **Refresh rate API needs display support.** `settings put system peak_refresh_rate` only works if the display supports the target rate — writing an unsupported value may be silently ignored.

---

## RECOMMENDATION

For a production Magisk/KernelSU module:

1. **CPU**: Default to `schedutil`; cap `scaling_max_freq` on policy0 to ≤1.5 GHz in deep-battery mode; restrict background cpuset to `0-3`.
2. **GPU (Adreno)**: Switch `devfreq/governor` to `msm-adreno-tz`; set `max_gpuclk` to mid-range; raise `min_pwrlevel` to 2–3 in battery mode.
3. **GPU (Mali)**: Set devfreq governor to `simple_ondemand` or `powersave`; write `demand` to `power_policy`.
4. **Charging**: Use ACC module for portability; if rolling your own, use `charging_enabled` toggle + `constant_charge_current_max` cap at 1000000 µA; always `[ -f path ]` check before write.
5. **Thermal**: Raise trip points on skin/cpu zones selectively (+5°C above defaults) rather than disabling entirely; use Magisk overlay for `thermal-engine.conf`.
6. **Screen**: Ship `settings put system peak_refresh_rate 60.0` + `screen_brightness_mode 0` + `screen_brightness 80` as a conservative profile; let users toggle.

---

*Research compiled by Researcher-4 | Sources triangulated across Linux kernel docs, AOSP googlesource, Qualcomm developer docs, XDA Forums, and GitHub.*
