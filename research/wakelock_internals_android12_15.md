# Android 12–15 Wakelock Internals — Authoritative Research Report
**Scope:** POSIX sh root module; Android 12–15; kernel 5.10 / 5.15 / 6.1 (GKI)  
**Sources:** AOSP kernel source (android.googlesource.com), kernel.org ABI docs, Android AOSP framework source

---

## TL;DR — 5-Bullet Summary

1. **`/sys/power/wake_lock`** is live on all Android 12–15 GKI kernels (`CONFIG_PM_WAKELOCKS=y` in every GKI defconfig). Write `"name"` to lock, `"name NANOS"` for a timed lock; reading returns a space-separated list of currently-active wakelock names.
2. **`/proc/wakelocks`** is **gone** on GKI Android 12–15 kernels — it was gated by `CONFIG_WAKELOCK_STAT` (old out-of-tree Android wakelock subsystem) which is absent from mainline/GKI kernels 5.10+. Do not rely on it.
3. **`/sys/kernel/debug/wakeup_sources`** has 10 tab-separated columns; `active_since > 0` identifies currently-active (held) wakelocks. Requires debugfs mounted — may need explicit mount in production root modules.
4. **`dumpsys power`** prints `Wake Locks: size=N` followed by one `<LOCK_TYPE> 'tag' (uid=U, pid=P, ws=…)` line per lock; grep `"PARTIAL_WAKE_LOCK"` or `"WAKE_LOCK"` to extract them.
5. **For a root sh script, `dumpsys power` is the most reliable single source** on Android 12–15: stable framework ABI, no mount dependencies, no CONFIG_ variability, works across all GKI versions.

---

## Findings

### 1. `/sys/power/wake_lock` and `/sys/power/wake_unlock`

#### Write format
| Intent | Command |
|---|---|
| Acquire (permanent) | `echo "mylockname" > /sys/power/wake_lock` |
| Acquire with timeout | `echo "mylockname 5000000000" > /sys/power/wake_lock` |
| Release | `echo "mylockname" > /sys/power/wake_unlock` |

- The name must be a **single token without internal whitespace**.
- The optional second field (after a space/whitespace) is the **timeout in nanoseconds** (not milliseconds, not seconds — nanoseconds). It is set regardless of the current state of the source.
- Writing to `wake_unlock` deactivates the named source if it exists and is active.

**Source:** kernel.org ABI doc  
https://www.kernel.org/doc/Documentation/ABI/testing/sysfs-power  
Mirrored at AOSP:  
https://android.googlesource.com/kernel/msm/+/android-wear-5.0.2_r0.1/Documentation/ABI/testing/sysfs-power

#### Reading — what it returns
- **`cat /sys/power/wake_lock`** → space-separated list of names of wakeup sources **created via this file** that are **currently active** (held).  
- **`cat /sys/power/wake_unlock`** → space-separated list of names of wakeup sources created via this file that are **currently inactive** (released).
- **Important:** only sources explicitly created through this sysfs interface are listed here; kernel-internal wakelocks (from drivers/subsystems) are NOT listed.

**Source:** same ABI doc above.

#### Availability on Android 12–15 / CONFIG_ gating
- Gated by **`CONFIG_PM_WAKELOCKS`** (depends on `CONFIG_PM_SLEEP`); implemented in `kernel/power/wakelock.c`.
- The android12-5.10 GKI defconfig contains: `CONFIG_PM_WAKELOCKS=y`
  https://android.googlesource.com/kernel/common/+/refs/heads/android12-5.10/arch/arm64/configs/gki_defconfig
- The android13-5.15 GKI defconfig also contains: `CONFIG_PM_WAKELOCKS=y`
  https://android.googlesource.com/kernel/common/+/refs/heads/android13-5.15/arch/arm64/configs/gki_defconfig
- Additional sub-options (present in both GKI defconfigs):
  - `CONFIG_PM_WAKELOCKS_LIMIT=0` (no limit on user-created sources)
  - `# CONFIG_PM_WAKELOCKS_GC is not set` (garbage collector disabled in GKI)
- The **old** `CONFIG_WAKELOCK` / `CONFIG_USER_WAKELOCK` options (pre-mainline Android wakelock patches) are **absent** from GKI 5.10+ kernels.

**Source (Kconfig definition):**  
https://android.googlesource.com/kernel/common/+/refs/heads/android12-5.10/kernel/power/Kconfig  
**Source (kernelconfig.io description):**  
https://www.kernelconfig.io/CONFIG_PM_WAKELOCKS  
**Source (wakelock.c for android12-5.10):**  
https://android.googlesource.com/kernel/common/+/refs/heads/android12-5.10/kernel/power/wakelock.c

---

### 2. `/proc/wakelocks` — Status on Android 12–15

**Status: ABSENT / DEPRECATED on all GKI Android 12–15 kernels.**

`/proc/wakelocks` was implemented in the **old out-of-tree Android wakelock subsystem** under `CONFIG_WAKELOCK_STAT` (which depended on `CONFIG_WAKELOCK`). This entire subsystem was upstreamed/replaced by the `CONFIG_PM_WAKELOCKS` mainline mechanism, and the old code was removed from GKI kernels.

Evidence:
- The old `kernel/power/wakelock.c` (pre-GKI era, e.g., `bcmdhd-3.10` branch) contained `proc_create("wakelocks", …)` guarded by `#ifdef CONFIG_WAKELOCK_STAT`.
- The modern `kernel/power/wakelock.c` on android12-5.10 contains **no `proc_create` call, no `/proc/wakelocks`, no `CONFIG_WAKELOCK_STAT`** — only the sysfs-based `pm_show_wakelocks()` function.
- The GKI Kconfig for android12-5.10 has no `WAKELOCK` or `WAKELOCK_STAT` option.
- Confirmed missing in practice: BetterBatteryStats bug reports show `neither /proc/wakelocks nor /d/wakeup_sources exists` on modern devices.
  https://github.com/asksven/BetterBatteryStats/issues/880

**Historical columns (for reference only, pre-Android 5.x kernels):**
```
name  count  expire_count  wake_count  active_since  total_time  sleep_time  max_time  last_change
```
Values were in **nanoseconds**. This format is irrelevant for Android 12–15.

**Source (old implementation):**  
https://android.googlesource.com/kernel/common/+/a7827a2a60218b25f222b54f77ed38f57aebe08b/kernel/power/wakelock.c  
**Source (modern — no /proc/wakelocks):**  
https://android.googlesource.com/kernel/common/+/refs/heads/android12-5.10/kernel/power/wakelock.c

---

### 3. `/sys/kernel/debug/wakeup_sources`

#### Requires debugfs — mount command
```sh
mount -t debugfs debugfs /sys/kernel/debug
```
**Note for Android 12+ production builds:** debugfs is **not automatically mounted** (and access may be SELinux-restricted on some production builds). A root module must check/mount it:
```sh
[ -f /sys/kernel/debug/wakeup_sources ] || mount -t debugfs debugfs /sys/kernel/debug
```
**Source (Android 12 debugfs guidance):**  
https://source.android.com/docs/core/architecture/kernel/using-debugfs-12

#### Columns — exact header (tab-separated)
```
name	active_count	event_count	wakeup_count	expire_count	active_since	total_time	max_time	last_change	prevent_suspend_time
```

#### Column descriptions
| # | Column | Type | Description |
|---|---|---|---|
| 1 | `name` | string | Wakeup source name |
| 2 | `active_count` | ulong | Times the source was activated |
| 3 | `event_count` | ulong | Wakeup events signalled |
| 4 | `wakeup_count` | ulong | Times it prevented system suspend |
| 5 | `expire_count` | ulong | Times it auto-expired via timeout |
| 6 | `active_since` | lld (ms) | **Non-zero = currently active/held** (ms since activation; 0 = inactive) |
| 7 | `total_time` | lld (ms) | Cumulative active time (ms) |
| 8 | `max_time` | lld (ms) | Longest single hold (ms) |
| 9 | `last_change` | lld (ms) | Monotonic timestamp of last state change (ms) |
| 10 | `prevent_suspend_time` | lld (ms) | Time spent blocking system suspend (ms) |

All time values are in **milliseconds** (converted from ktime via `ktime_to_ms()`).

**Source (kernel implementation — android12-5.10):**  
https://android.googlesource.com/kernel/common/+/refs/heads/android12-5.10/drivers/base/power/wakeup.c

#### Parsing active wakelocks from a sh script
```sh
# Skip header line; print name where active_since (col 6) > 0
awk 'NR > 1 && $6 > 0 { print $1 }' /sys/kernel/debug/wakeup_sources
```
This catches ALL kernel wakeup sources (drivers, subsystems, user-created via wake_lock sysfs) that are currently held.

---

### 4. `dumpsys power` — Grep Patterns and Output Format

#### Command
```sh
dumpsys power
```
(Requires shell access; as root on a rooted device this always works.)

#### Output structure (relevant section)
```
Wake Locks: size=N
PARTIAL_WAKE_LOCK 'tag' (uid=NNNN, pid=NNNN, ws=null)
SCREEN_BRIGHT_WAKE_LOCK 'WindowManager' ON_AFTER_RELEASE (uid=1000, pid=389, ws={WorkSource: uids=[10070]})
```

#### Confirmed sample line (from Google Issue Tracker #37095446)
```
Wake Locks: size=1
PARTIAL_WAKE_LOCK '*backup*' (uid=1000, pid=28819, ws=null)
```

#### Confirmed sample line (Qiita article, real device output)
```
SCREEN_BRIGHT_WAKE_LOCK 'WindowManager' ON_AFTER_RELEASE (uid=1000, pid=389, ws={WorkSource: uids=[10070]})
```

#### Format per lock line
```
<LOCK_TYPE>  '<tag>'  [FLAGS]  (uid=<UID>, pid=<PID>, ws=<WorkSource>)
```
- `<LOCK_TYPE>` is one of: `PARTIAL_WAKE_LOCK`, `SCREEN_DIM_WAKE_LOCK`, `SCREEN_BRIGHT_WAKE_LOCK`, `FULL_WAKE_LOCK`, `PROXIMITY_SCREEN_OFF_WAKE_LOCK`, `DOZE_WAKE_LOCK`, `DRAW_WAKE_LOCK`
- `<tag>` is the app-supplied string (often includes `*` characters for system wakelocks)
- `ws=null` or `ws={WorkSource: uids=[…]}` provides attribution

#### Reliable grep patterns for a root sh script
```sh
# Show the Wake Locks section header (tells you count)
dumpsys power | grep 'Wake Locks:'

# List all currently-held wakelocks (any type)
dumpsys power | grep -E 'PARTIAL_WAKE_LOCK|FULL_WAKE_LOCK|SCREEN_BRIGHT_WAKE_LOCK|SCREEN_DIM_WAKE_LOCK|PROXIMITY_SCREEN_OFF_WAKE_LOCK|DRAW_WAKE_LOCK|DOZE_WAKE_LOCK'

# Show header + all wake lock lines together
dumpsys power | grep -E 'Wake Locks:|WAKE_LOCK'

# PARTIAL_WAKE_LOCK only (most common; keeps CPU awake without screen)
dumpsys power | grep 'PARTIAL_WAKE_LOCK'
```

**Source (AOSP PowerManagerService.java — master):**  
https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/power/PowerManagerService.java  
**Source (older reference, same format):**  
https://android.googlesource.com/platform/frameworks/base/+/84e2756c0f3794c6efe5568a9d09101ba689fb39/services/java/com/android/server/power/PowerManagerService.java  
**Source (confirmed real output from issue tracker):**  
https://issuetracker.google.com/issues/37095446

---

### 5. Most Reliable Source for a Root sh Script on Android 12–15

**Answer: `dumpsys power` — and secondarily, `/sys/kernel/debug/wakeup_sources`.**

#### Why `dumpsys power` is #1

| Criterion | `dumpsys power` | `/sys/power/wake_lock` | `/sys/kernel/debug/wakeup_sources` | `/proc/wakelocks` |
|---|---|---|---|---|
| Present on all Android 12–15 | ✅ Yes | ✅ Yes | ⚠️ Needs mount | ❌ No |
| Lists userspace PM wakelocks | ✅ Yes (full list) | ⚠️ Only user-created via sysfs | ✅ Yes | ❌ N/A |
| Lists kernel driver wakelocks | ❌ No (PM only) | ❌ No | ✅ Yes | ❌ N/A |
| No CONFIG_ dependency | ✅ Yes | Needs PM_WAKELOCKS=y | Needs debugfs CONFIG | ❌ Removed |
| No mount operation needed | ✅ Yes | ✅ Yes | ❌ May need mount | ❌ N/A |
| Stable ABI (Android version) | ✅ Framework ABI | ✅ Kernel ABI | ⚠️ Kernel-version | ❌ Gone |
| Works on rooted production builds | ✅ Yes | ✅ Yes | ⚠️ SELinux risk | ❌ N/A |

**Conclusion:** Use `dumpsys power | grep WAKE_LOCK` as the primary method. It requires only root shell, no mount operations, no CONFIG_ checks, and lists all PowerManager-tracked wakelocks with tag, uid, and pid.

**For kernel-level / driver wakelocks** (e.g., to see what's keeping the SoC awake at the driver level), supplement with `/sys/kernel/debug/wakeup_sources` — but always guard with a mount check first.

#### Recommended sh snippet combining both
```sh
#!/system/bin/sh
# List active wakelocks — authoritative two-source method

echo "=== PowerManager (userspace) wakelocks ==="
dumpsys power | grep -E 'Wake Locks:|WAKE_LOCK'

echo ""
echo "=== Kernel wakeup sources (active_since > 0) ==="
WAKEUP_F=/sys/kernel/debug/wakeup_sources
if [ ! -f "$WAKEUP_F" ]; then
    mount -t debugfs debugfs /sys/kernel/debug 2>/dev/null
fi
if [ -f "$WAKEUP_F" ]; then
    awk 'NR==1 { print; next } $6 > 0 { print }' "$WAKEUP_F"
else
    echo "wakeup_sources not available"
fi
```

---

## Risks and Unknowns

1. **`/sys/kernel/debug/wakeup_sources` SELinux restriction on Android 12+:** Google tightened debugfs access policies starting Android 12. On production GKI builds without `userdebug`/`eng` flags, SELinux may deny reads even as root. The `using-debugfs-12` AOSP page confirms this restriction. Testing on the target device is required.  
   https://source.android.com/docs/core/architecture/kernel/using-debugfs-12

2. **`dumpsys power` format stability:** The `Wake Locks: size=N` section and per-lock format have been stable since Android 4.x but are not a formally versioned API. Minor formatting changes (spacing, WorkSource serialization) could occur across Android versions. The `PARTIAL_WAKE_LOCK` type string itself comes from `PowerManager.wakeLockLevelToString()` and is a Java enum name — very stable.

3. **`/sys/power/wake_lock` only shows user-sysfs-created wakelocks:** Kernel driver wakelocks (e.g., from Wi-Fi, Bluetooth, alarm subsystem) do NOT appear here. For complete visibility, `/sys/kernel/debug/wakeup_sources` is necessary.

4. **Timeout units are nanoseconds, not milliseconds:** A common bug in scripts. `echo "lock 5000000000" > /sys/power/wake_lock` = 5-second timeout. `echo "lock 5000"` = 5-microsecond timeout.

5. **OEM deviations:** Some OEM kernels (especially Qualcomm, MediaTek) may add or remove `CONFIG_PM_WAKELOCKS` in their vendor branches. GKI compliance mandates it enabled, but devices not passing GKI certification may differ. Check with `[ -w /sys/power/wake_lock ] && echo present`.

---

## Recommendation

For a POSIX sh root module targeting Android 12–15:

1. **Primary:** Use `dumpsys power | grep -E 'Wake Locks:|WAKE_LOCK'` for listing/detecting active PowerManager wakelocks. No prerequisites, fully stable.
2. **Supplementary:** Use `/sys/kernel/debug/wakeup_sources` with `awk 'NR>1 && $6>0'` for kernel/driver wakelocks. Always guard with a mount check and a file-existence check.
3. **Avoid `/proc/wakelocks`** entirely — it does not exist on GKI Android 12–15 kernels.
4. **Use `/sys/power/wake_lock`** for acquiring/releasing wakelocks from your module script, not for reading active wakelocks held by other processes.

---
*Research completed using: AOSP kernel source (android.googlesource.com), kernel.org ABI docs, Android GKI defconfigs, PowerManagerService.java AOSP source.*
