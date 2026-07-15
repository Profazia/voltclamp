# Android 12–15 Network/Radio Control — Shell Reference for Root Modules

**Scope:** POSIX sh root module (Magisk/KernelSU/APatch service.sh context)  
**Sources:** AOSP source (android.googlesource.com), Android developer docs, verified community references  
**Date compiled:** 2025

---

## TL;DR (5-bullet summary)

- **`cmd netpolicy`** uses `add/remove restrict-background-blacklist <UID>` to block/unblock per-UID metered background data; there is NO per-UID read — only `list restrict-background-blacklist` (lists all) and `get restrict-background` (global). The keys `background_data` and `global_background_data` are legacy/deprecated.
- **`svc data enable/disable`** and **`svc wifi enable/disable`** are silent on success, print an error to stderr on failure, require root (MODIFY_PHONE_STATE / system Wi-Fi permission) on Android 9+, and have NO built-in state-read subcommand.
- **Airplane mode** requires TWO steps: write `settings put global airplane_mode_on 1|0` AND broadcast `am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true|false` — the `--ez state` value MUST match the setting (`true` for on, `false` for off); this requires root from shell.
- **State reading** uses `settings get global mobile_data` (1/0), `settings get global wifi_on` (1/0), `settings get global airplane_mode_on` (1/0), `dumpsys wifi | grep "Wi-Fi is"`, and `dumpsys telephony.registry | grep mDataConnectionState`.
- **Screen-off toggling** in a root module is done via a polling loop in `service.sh` on `dumpsys power | grep "Display Power: state"` — there is no shell-native event-listener for `ACTION_SCREEN_OFF`.

---

## Findings

### 1. `cmd netpolicy` — Complete Subcommand Reference

**Source (AOSP master):**  
https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/net/NetworkPolicyManagerShellCommand.java

#### 1a. Set/clear background restriction for a UID

```sh
# BLOCK a UID from metered background data (adds to blacklist / POLICY_REJECT_METERED_BACKGROUND)
cmd netpolicy add restrict-background-blacklist <UID>

# UNBLOCK a UID (removes from blacklist, resets to POLICY_NONE)
cmd netpolicy remove restrict-background-blacklist <UID>

# ALLOW a UID on metered background even when global Data Saver is ON (whitelist)
cmd netpolicy add restrict-background-whitelist <UID>

# REMOVE from whitelist
cmd netpolicy remove restrict-background-whitelist <UID>
```

`<UID>` must be the numeric integer UID of the package.  
`remove` will error with `"Error: UID <X> not blacklisted"` if the UID was never added.

#### 1b. Read current policy per UID / global

There is **NO single-UID query** — only list-all commands:

```sh
# List all UIDs currently on the blacklist (background blocked)
cmd netpolicy list restrict-background-blacklist

# List all UIDs on the whitelist (background allowed even in Data Saver)
cmd netpolicy list restrict-background-whitelist

# Get global Data Saver (restrict-background) state
cmd netpolicy get restrict-background
# Output: "Restrict background status: enabled" or "Restrict background status: disabled"

# Get restricted-mode state
cmd netpolicy get restricted-mode

# Toggle global Data Saver on/off
cmd netpolicy set restrict-background true
cmd netpolicy set restrict-background false
```

To check if a specific UID is blocked, parse the list:
```sh
cmd netpolicy list restrict-background-blacklist | grep -w "<UID>"
```

#### 1c. Full subcommand table

| Verb   | Object                              | Arg                   |
|--------|-------------------------------------|-----------------------|
| `add`  | `restrict-background-blacklist`     | `<UID>`               |
| `add`  | `restrict-background-whitelist`     | `<UID>`               |
| `add`  | `app-idle-whitelist`                | `<UID>`               |
| `remove` | `restrict-background-blacklist`   | `<UID>`               |
| `remove` | `restrict-background-whitelist`   | `<UID>`               |
| `remove` | `app-idle-whitelist`              | `<UID>`               |
| `get`  | `restrict-background`              | —                     |
| `get`  | `restricted-mode`                  | —                     |
| `set`  | `restrict-background`              | `true` \| `false`     |
| `set`  | `metered-network`                  | `<ID> undefined\|true\|false` |
| `set`  | `sub-plan-owner`                   | `<subId> [pkg]`       |
| `list` | `restrict-background-whitelist`    | —                     |
| `list` | `restrict-background-blacklist`    | —                     |
| `list` | `app-idle-whitelist`               | —                     |
| `list` | `wifi-networks`                    | `[true\|false]`       |
| `start-watching` | —                        | `<UID>`               |
| `stop-watching`  | —                        | —                     |

#### 1d. `settings global` keys related to background data

| Key                   | Namespace         | Values | Notes |
|-----------------------|-------------------|--------|-------|
| `background_data`     | `Settings.Secure` | 1/0    | **DEPRECATED since API 14 (ICS)**. Was `Settings.Secure.BACKGROUND_DATA`. Not `global`. Do not use. |
| `global_background_data` | —              | —      | **Does NOT exist in AOSP**. Not a standard Android settings key. May be OEM extension. |

The correct Data Saver gate in Android 7+ is `cmd netpolicy get/set restrict-background`, not any `settings` key.  
Source: https://android.googlesource.com/platform/frameworks/base/+/95a6c89/core/java/android/provider/Settings.java (shows `BACKGROUND_DATA` as `@Deprecated`)

---

### 2. `svc data enable` / `svc data disable`

**Source (AOSP):**  
https://android.googlesource.com/platform/frameworks/base/+/add9526/cmds/svc/src/com/android/commands/svc/DataCommand.java

#### Exact syntax
```sh
svc data enable     # enables mobile data via ITelephony.enableDataConnectivity()
svc data disable    # disables mobile data via ITelephony.disableDataConnectivity()
```

#### Root required?
**Yes.** Calls `ITelephony` binder methods that enforce `MODIFY_PHONE_STATE` permission, which is a system/root-level permission. Without root, the process is killed ("Killed" output, no stderr message from the shell). With root (`su -c`), it succeeds silently.

#### Output
- **Success**: No output (completely silent on stdout and stderr)
- **Failure (binder error)**: Prints to stderr: `"Mobile data operation failed: <RemoteException>"`
- **Invalid arg**: Prints `longHelp()` (usage) to stderr
- **Without root**: Process receives SIGKILL → shell prints `Killed`

#### State reading
`svc data` has **no state-read subcommand**. Use:
```sh
settings get global mobile_data
# Returns: 1 (enabled) or 0 (disabled)
```
Or for detailed state (0=disconnected, 1=connecting, 2=connected):
```sh
dumpsys telephony.registry | grep mDataConnectionState
```

---

### 3. `svc wifi enable` / `svc wifi disable`

**Source (AOSP):**  
https://android.googlesource.com/platform/frameworks/base/+/8aeade4/cmds/svc/src/com/android/commands/svc/WifiCommand.java

#### Exact syntax
```sh
svc wifi enable     # enables Wi-Fi via IWifiManager.setWifiEnabled("com.android.shell", true)
svc wifi disable    # disables Wi-Fi via IWifiManager.setWifiEnabled("com.android.shell", false)
```

#### Root required?
**Yes on Android 9+ (Pie).** Google removed the non-root path in API 28+. `IWifiManager.setWifiEnabled()` now requires the caller to hold `CHANGE_WIFI_STATE` at the system level. From an `adb shell` session without root, it is **Killed**. With root (`su -c svc wifi disable`), succeeds silently.  
Source confirming root requirement: https://stackoverflow.com/questions/10033757/how-to-turn-off-wifi-via-adb (top answer, confirmed Android 11/12)

#### Output
- **Success**: No output (silent on stdout)
- **Failure – service not found**: Prints to stderr: `"Wi-Fi service is not ready"`
- **Failure – binder error**: Prints to stderr: `"Wi-Fi operation failed: <RemoteException>"`
- **Invalid arg**: Prints usage/longHelp() to stderr
- **Without root (Android 9+)**: `Killed`

#### State reading
`svc wifi` has **no state-read subcommand**. Use:
```sh
settings get global wifi_on
# Returns: 1 (enabled) or 0 (disabled)
```
Or:
```sh
dumpsys wifi | grep "Wi-Fi is"
# Output: "Wi-Fi is enabled" or "Wi-Fi is disabled"
```

---

### 4. Airplane Mode

**Source (AOSP `AirplaneModeEnabler.java`):**  
https://android.googlesource.com/platform/packages/apps/Settings/+/refs/heads/master/src/com/android/settings/AirplaneModeEnabler.java

The Java source is:
```java
Settings.Global.putInt(cr, Settings.Global.AIRPLANE_MODE_ON, enabling ? 1 : 0);
Intent intent = new Intent(Intent.ACTION_AIRPLANE_MODE_CHANGED);
intent.putExtra("state", enabling);   // boolean: true=on, false=off
sendBroadcastAsUser(intent, UserHandle.ALL);
```

The shell equivalent:

#### Enable airplane mode
```sh
settings put global airplane_mode_on 1
am broadcast -a android.intent.action.AIRPLANE_MODE --ez state true
```

#### Disable airplane mode
```sh
settings put global airplane_mode_on 0
am broadcast -a android.intent.action.AIRPLANE_MODE --ez state false
```

> ⚠️ **CRITICAL**: The `--ez state` flag must match the intent: `true` when turning ON, `false` when turning OFF. Several blog posts incorrectly use `--ez state true` for both — this is wrong per AOSP source. The `state` boolean extra tells receivers whether airplane mode is now ON or OFF.

#### Root required?
**Yes** — `settings put global` requires root (or ADB) for the `airplane_mode_on` key. The `am broadcast` command also requires appropriate permission from a non-ADB shell. In a Magisk root module, run both commands as root.

#### Reading airplane mode state
```sh
settings get global airplane_mode_on
# Returns: 0 (off) or 1 (on)
```

#### Does the broadcast alone work?
No. You MUST write the settings key first. The broadcast is what notifies `ConnectivityService`, `TelephonyService`, and other components. Without the `settings put`, some receivers will ignore the broadcast or re-read the stale value.

---

### 5. Screen-off Network Toggling (Root Module Pattern)

There is **no shell-native event listener** for `ACTION_SCREEN_OFF` in a POSIX sh context without an Android app component. The recommended shell-scriptable approach is a **polling loop in `service.sh`** reading the screen state via `dumpsys power`.

#### Reading screen state from shell
```sh
dumpsys power | grep "Display Power: state"
# Returns line like: "  Display Power: state=ON" or "  Display Power: state=OFF"
```
Or more robustly:
```sh
dumpsys power | grep -o "Display Power: state=[A-Z]*" | cut -d= -f3
# Returns: "ON" or "OFF"
```
Source: https://gist.github.com/vrendina/c8dd3f4983d09b1e4877b271ada29058

#### Recommended Magisk module pattern (service.sh)
```sh
#!/system/bin/sh
# Disable network on screen-off, restore on screen-on
MODDIR=${0%/*}
PREV_STATE=""

while true; do
    STATE=$(dumpsys power | grep -o "Display Power: state=[A-Z]*" | cut -d= -f3)

    if [ "$STATE" != "$PREV_STATE" ]; then
        if [ "$STATE" = "OFF" ]; then
            svc wifi disable
            svc data disable
        elif [ "$STATE" = "ON" ]; then
            svc wifi enable
            svc data enable
        fi
        PREV_STATE="$STATE"
    fi

    sleep 2
done &
```

**Key notes:**
- `service.sh` runs as root on boot in Magisk modules
- The `&` backgrounds the loop so `service.sh` returns immediately
- `sleep 2` gives a 2-second polling interval; tune as needed
- `dumpsys power` may show `mScreenOn=true` on older devices — add fallback: `dumpsys power | grep -E "Display Power: state=|mScreenOn="`
- For Android 12+ Doze, `Display Power: state=DOZE` may appear — treat as OFF

#### Why not `am monitor`?
`am monitor` is a debugging tool that blocks stdin and requires an interactive terminal loop to parse — not usable in a headless `service.sh`. There is no `am broadcast-listen` equivalent for POSIX sh.

---

### 6. Reading Current State — Quick Reference

| What to check           | Command                                                                 | Output             |
|-------------------------|-------------------------------------------------------------------------|--------------------|
| Wi-Fi on/off            | `settings get global wifi_on`                                           | `1` or `0`         |
| Wi-Fi on/off (verbose)  | `dumpsys wifi \| grep "Wi-Fi is"`                                        | `Wi-Fi is enabled` |
| Mobile data on/off      | `settings get global mobile_data`                                       | `1` or `0`         |
| Mobile data state       | `dumpsys telephony.registry \| grep mDataConnectionState`                | `mDataConnectionState=2` (2=connected, 0=disconnected) |
| Airplane mode           | `settings get global airplane_mode_on`                                  | `0` or `1`         |
| Screen state            | `dumpsys power \| grep "Display Power: state"`                           | `state=ON` / `state=OFF` |
| Data Saver (global)     | `cmd netpolicy get restrict-background`                                 | `enabled`/`disabled` |
| Blacklisted UIDs        | `cmd netpolicy list restrict-background-blacklist`                      | Space-separated UIDs |

**`dumpsys telephony.registry` `mDataConnectionState` values:**  
- `-1` = Unknown  
- `0` = Disconnected (no data)  
- `1` = Connecting  
- `2` = Connected (data active)  

Source: http://android-test-tw.blogspot.com/2012/10/dumpsys-information-android-open-source.html  
AOSP telephony registry: https://android.googlesource.com/platform/frameworks/base/+/master/telephony/java/android/telephony/TelephonyManager.java

---

## Risks / Unknowns

1. **`svc wifi` on Android 13+ with Wi-Fi subsystem APEX**: Wi-Fi is now in a mainline APEX module. `IWifiManager.setWifiEnabled()` path is unchanged but OEMs may add extra policy checks on top. Test on target device.

2. **`svc data` on multi-SIM devices**: `ITelephony.disableDataConnectivity()` acts on the default data SIM. There is no per-SIM argument in `DataCommand.java`. For multi-SIM control, use `cmd phone data-enable <subId>` (Android 12+) — needs verification.

3. **`--ez state` flag**: Several widely cited guides use `--ez state true` for BOTH on and off — this is incorrect per AOSP. Using the wrong value means receivers like `TelephonyManager` and `NfcService` get mismatched state and may not respond correctly.

4. **`background_data` / `global_background_data` settings keys**: These do not function as on/off switches for modern background data control. Do not use them; use `cmd netpolicy`.

5. **Doze / screen state ambiguity**: `dumpsys power` may show `DOZE` or `DOZE_SUSPEND` on Android 12–15 when the screen dims for always-on-display. Add explicit handling for these states in screen-off logic.

6. **Root enforcement changes**: Android 14+ (GKI 2.0) tightens binder permission enforcement. If a device uses SELinux enforcing with restricted shell domain, even root `svc` commands can fail with audit denials. Use `getenforce` to check and inspect `dmesg | grep avc` for denials.

---

## Recommendation

For a production Magisk/KernelSU root module:

1. **Per-UID background data block**: Use `cmd netpolicy add restrict-background-blacklist <UID>` — it is the authoritative, AOSP-backed mechanism.  
2. **System-wide radio off on screen-off**: Use `svc wifi disable && svc data disable` in a polling loop reading `dumpsys power`.  
3. **Airplane mode toggle**: Always write the setting first, then broadcast with the matching `--ez state true|false`.  
4. **State checks before acting**: Gate all toggles on current state reads (`settings get global wifi_on`, etc.) to avoid redundant operations and log noise.  
5. **Avoid deprecated keys**: `background_data`, `global_background_data` — use `cmd netpolicy` instead.

---

## Source URLs

1. AOSP `NetworkPolicyManagerShellCommand.java` (master): https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/net/NetworkPolicyManagerShellCommand.java  
2. AOSP `DataCommand.java`: https://android.googlesource.com/platform/frameworks/base/+/add9526/cmds/svc/src/com/android/commands/svc/DataCommand.java  
3. AOSP `WifiCommand.java`: https://android.googlesource.com/platform/frameworks/base/+/8aeade4/cmds/svc/src/com/android/commands/svc/WifiCommand.java  
4. AOSP `AirplaneModeEnabler.java` (Settings app): https://android.googlesource.com/platform/packages/apps/Settings/+/refs/heads/master/src/com/android/settings/AirplaneModeEnabler.java  
5. Android Developer docs — Data Saver / `cmd netpolicy`: https://developer.android.com/develop/connectivity/network-ops/data-saver  
6. AOSP `Settings.java` (`BACKGROUND_DATA` deprecated): https://android.googlesource.com/platform/frameworks/base/+/95a6c89/core/java/android/provider/Settings.java  
7. `svc wifi` root requirement confirmation (Android 11/12): https://stackoverflow.com/questions/10033757/how-to-turn-off-wifi-via-adb  
8. `dumpsys wifi | grep "Wi-Fi is"` confirmed by AOSP platform tests: https://android.googlesource.com/platform/platform_testing/+/c39728bf4a27e4c93fd71b7a2889f3a56cf01438%5E%21/  
9. `settings get global mobile_data` — confirmed via AOSP connectivity tests: https://android.googlesource.com/platform//tools/test/connectivity/+/refs/tags/aml_wif_341410080%5E1..refs/tags/aml_wif_341410080/  
10. Screen state via `dumpsys power`: https://gist.github.com/vrendina/c8dd3f4983d09b1e4877b271ada29058  
11. `mDataConnectionState` values in `dumpsys telephony.registry`: http://android-test-tw.blogspot.com/2012/10/dumpsys-information-android-open-source.html  
12. Airplane mode intent action `android.intent.action.AIRPLANE_MODE` confirmed in AOSP Telephony: https://android.googlesource.com/platform/packages/services/Telephony/+/master/src/com/android/phone/PhoneGlobals.java  
13. Airplane mode command syntax (community, cross-checked with AOSP): https://falconia.org/blog/archives/468  
14. `svc data` requires root: https://dev.to/larsonzhong/most-complete-adb-commands-4pcg
