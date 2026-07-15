# Android 12–15 Package Management (pm) — Authoritative Reference
## For POSIX sh Root Modules

**Researcher:** Researcher_7 (parallel peer group)  
**Date:** 2025  
**Scope:** `pm list packages`, `pm disable-user`, `pm enable`, `pm hide`, `pm suspend`, `dumpsys package` enabled-state checking, Android 12–15 caveats  

---

## TL;DR Summary

1. `pm list packages` outputs one `package:<name>` line per package; flags **filter** the set shown — `-e` enabled, `-d` disabled, `-3` third-party, `-s` system.
2. `pm disable-user --user 0 <pkg>` sets COMPONENT_ENABLED_STATE_DISABLED_USER (int=3); outputs `Package <pkg> new state: disabled-user`; **does NOT require root** for ordinary packages via ADB shell; protected/OEM-locked packages throw SecurityException or silently return `new state: default`.
3. `pm enable [--user 0] <pkg>` outputs `Package <pkg> new state: enabled`; `--user 0` is optional but recommended for explicitness.
4. Check enabled state via `dumpsys package <pkg>` → look for `enabled=N` in the `User 0:` line (0=default, 1=enabled, 2=disabled, 3=disabled-user, 4=disabled-until-used).
5. No fundamental `pm disable-user` behavior change in stock AOSP 12–15; restrictions are OEM/vendor-specific overlays. Key stock constraint: `pm disable` (state=2) always requires root even from ADB shell.
6. `pm suspend` is a separate, weaker mechanism — app stays visible in launcher, shows a dialog on tap, may not persist across reboots; use `pm disable-user` for robust bloat suppression.

---

## Findings

### 1. `pm list packages` — Exact Output Format & Flags

**Source:** AOSP `PackageManagerShellCommand.java` (master / Android 14):  
https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/pm/PackageManagerShellCommand.java

**Base output (one line per package):**
```
package:<packageName>
```
Example:
```
package:com.android.chrome
package:com.google.android.gms
```

**Optional per-line additions (cumulative, same line):**

| Flag | Appended to line |
|------|-----------------|
| `-f` | `package:<sourceDir>=<packageName>` — e.g. `package:/system/app/Chrome/Chrome.apk=com.android.chrome` |
| `--show-versioncode` | ` versionCode:<longVersionCode>` |
| `--show-stopped` | ` stopped=true` or ` stopped=false` |
| `-i` | `  installer=<installerPackageName>` (two spaces before) |
| `-U` / `--uid` | ` uid:<uid>` |

**Filter flags (change which packages appear, not line format):**

| Flag | Effect | Internal check |
|------|--------|----------------|
| `-e` | Enabled only | `applicationInfo.enabled == true` |
| `-d` | Disabled only | `applicationInfo.enabled == false` |
| `-s` | System packages only | `ApplicationInfo.FLAG_SYSTEM != 0` |
| `-3` | Third-party (non-system) only | `ApplicationInfo.FLAG_SYSTEM == 0` |
| `-u` | Include uninstalled packages | `MATCH_UNINSTALLED_PACKAGES` |
| `-q` | Quarantined only (Android 15+) | `isPackageQuarantinedForUser()` |
| `--user USER_ID` | Packages for a specific user | Required on some OEM builds (e.g., Samsung Galaxy S22 with Android 12+) |

**Combined example (filter + format):**
```sh
pm list packages -d -f
# Output:
# package:/system/priv-app/Bloat/Bloat.apk=com.oem.bloat
```

**Source confirming CTS test parsing prefix `"package:"` length:**  
https://android.googlesource.com/platform/cts/+/master/tests/tests/content/src/android/content/pm/cts/PackageManagerTest.java

---

### 2. `pm disable-user --user 0 <pkg>` — Exact Syntax & Behavior

**Source:** AOSP `Pm.java` (Android 8.0 r4, logic unchanged through 14):  
https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-cts-8.0_r4/cmds/pm/src/com/android/commands/pm/Pm.java

#### Exact syntax
```sh
pm disable-user [--user USER_ID] <PACKAGE_OR_COMPONENT>
```
- For a **package**: `pm disable-user --user 0 com.example.app`
- For a **component**: `pm disable-user --user 0 com.example.app/.SomeActivity`
- `--user 0` is technically optional (defaults to `UserHandle.USER_SYSTEM` = 0) but **always include it** for clarity and correctness in multi-user environments.

#### Output on success (package)
```
Package com.example.app new state: disabled-user
```

#### Output on success (component)
```
Component {com.example.app/.SomeActivity} new state: disabled-user
```

#### Output if package is ALREADY disabled-user
The method calls `setApplicationEnabledSetting()` unconditionally, then reads back the current state with `getApplicationEnabledSetting()`. **There is no special "already disabled" branch.** If the package is already in `DISABLED_USER` state, the call is effectively a no-op and the output is still:
```
Package com.example.app new state: disabled-user
```
(Idempotent — safe to call twice.)

#### Root vs. shell user
- **`pm disable-user` (state=3):** Works from ADB shell (no root) for most ordinary system packages.
- **`pm disable` (state=2):** Requires root. Shell user (ADB) gets:
  ```
  Exception occurred while executing 'disable':
  java.lang.SecurityException: Shell cannot change component state for <pkg> to 2
  ```
  Source: Multiple confirmed reports on Pixel 5/Android 12, confirmed by AOSP `PackageManagerService.java` comment:  
  `// Shell can only change whole packages between ENABLED and DISABLED_USER states`  
  https://android.googlesource.com/platform/frameworks/base/+/refs/heads/master/services/core/java/com/android/server/pm/PackageManagerService.java

#### `pm disable` vs. `pm disable-user` — key differences

| Aspect | `pm disable` | `pm disable-user` |
|--------|-------------|-------------------|
| COMPONENT_ENABLED_STATE set | `DISABLED` = **2** | `DISABLED_USER` = **3** |
| Root required? | **Yes** (shell gets SecurityException) | **No** (ADB shell sufficient) |
| Scope | System-wide, all users | Per-user (specify with `--user`) |
| Can user re-enable via Settings UI? | No (hard disable) | Yes (if not OEM-protected) |
| Works on individual components? | Yes (activities, services, etc.) | Yes |
| Preferred for bloat removal? | Only if you have root and need hard disable | **Yes — this is the standard method** |

Source: `Pm.java` command→state mapping:
```java
case "disable":       → COMPONENT_ENABLED_STATE_DISABLED   (2)
case "disable-user":  → COMPONENT_ENABLED_STATE_DISABLED_USER (3)
case "enable":        → COMPONENT_ENABLED_STATE_ENABLED     (1)
```

#### When `pm disable-user` fails — protected packages
Some packages cannot be disabled even via ADB shell. The failure modes are:

**Mode A — SecurityException (hard fail):**
```
Exception occurred while executing 'disable-user':
java.lang.SecurityException: Cannot disable a protected package: com.oculus.updater
```
or (Vivo/BBK):
```
java.lang.SecurityException: Cannot disable com.vivo.website no root permission
```
Sources:  
https://forums.jtechforums.org/t/how-to-set-device-owner-via-adb-on-meta-quest-without-losing-developer-mode/5229  
https://github.com/0x192/universal-android-debloater/issues/813

**Mode B — Silent failure (returns `default`, not `disabled-user`):**
Observed on ColorOS 13 (Android 13) and some Oppo/OnePlus devices:
```
pm disable-user --user 0 com.oplus.ota
Package com.oplus.ota new state: default
```
The package is NOT actually disabled — the OEM's PM overrides the request silently.  
Source: https://xdaforums.com/t/disable-system-packages-adb-android-13.4563057/  
Also: https://github.com/0x192/universal-android-debloater/issues/749

**To detect silent failure in a shell script:**
```sh
out=$(pm disable-user --user 0 "$pkg")
case "$out" in
  *"new state: disabled-user"*) echo "OK: disabled" ;;
  *"new state: default"*)       echo "WARN: protected, not disabled" ;;
  *SecurityException*)          echo "ERROR: SecurityException" ;;
  *) echo "UNKNOWN: $out" ;;
esac
```

---

### 3. `pm enable <pkg>` — Exact Syntax & Output

**Source:** AOSP `Pm.java` (same `runSetEnabledSetting` method as disable):

#### Exact syntax
```sh
pm enable [--user USER_ID] <PACKAGE_OR_COMPONENT>
```
- `--user 0` is **optional** (defaults to user 0).  
- For re-enabling a package disabled with `--user 0`: `pm enable --user 0 com.example.app` is the safest form.  
- XDA/community confirm `pm enable com.example.app` (no `--user`) also works in most cases.

#### Output on success
```
Package com.example.app new state: enabled
```

#### Output when state stays at DEFAULT
If the package was never explicitly disabled (it's in `COMPONENT_ENABLED_STATE_DEFAULT`) and you `pm enable` it, it sets state=1 (ENABLED) — the command still outputs:
```
Package com.example.app new state: enabled
```
But if the OEM or PM resets it to DEFAULT before the read-back (rare), you may see:
```
Package com.example.app new state: default
```
Source: https://github.com/shmilee/huawei-phone-notes (observed on Huawei/Oppo OEM ROM)

#### Does `pm enable` need root?
No — shell user (ADB) can enable packages (state=1). The AOSP restriction is only that shell cannot set state=2 (`DISABLED`); setting state=1 (`ENABLED`) or state=3 (`DISABLED_USER`) is allowed.

---

### 4. Checking Enabled/Disabled State from Shell

#### Method A: `pm list packages` filter flags
```sh
# Check if enabled:
pm list packages -e | grep -Fx "package:com.example.app"

# Check if disabled (any disabled state):
pm list packages -d | grep -Fx "package:com.example.app"
```
**Caveat:** `-d` matches packages where `applicationInfo.enabled == false`, which covers `DISABLED` (2), `DISABLED_USER` (3), and `DISABLED_UNTIL_USED` (4) but NOT necessarily `DEFAULT` (0) where the manifest says disabled. Most system packages default to enabled, so this is generally reliable.

#### Method B: `dumpsys package <pkg>` — exact field format

```sh
dumpsys package com.example.app | grep "enabled="
```

**The field appears in the `User N:` line of the per-package dump:**
```
User 0: ceDataInode=1155675 installed=true hidden=false suspended=false stopped=true notLaunched=false enabled=0
```

**`enabled=` numeric values:**

| Value | Constant | Meaning |
|-------|----------|---------|
| `0` | `COMPONENT_ENABLED_STATE_DEFAULT` | Uses manifest value (typically means enabled) |
| `1` | `COMPONENT_ENABLED_STATE_ENABLED` | Explicitly enabled |
| `2` | `COMPONENT_ENABLED_STATE_DISABLED` | Hard disabled (usually requires root to set) |
| `3` | `COMPONENT_ENABLED_STATE_DISABLED_USER` | Disabled by user/`pm disable-user` |
| `4` | `COMPONENT_ENABLED_STATE_DISABLED_UNTIL_USED` | Disabled until a component explicitly enables it |

Sources:  
- Constants: https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/core/java/android/content/pm/PackageManager.java  
- Example output format: https://dev.to/larsonzhong/most-complete-adb-commands-4pcg  
- Also shown in: https://mazhuang.org/awesome-adb/README.en.html

**Shell script snippet to check if a package is disabled-user:**
```sh
enabled=$(dumpsys package com.example.app | grep -E "^    User 0:" | grep -oE "enabled=[0-9]" | cut -d= -f2)
case "$enabled" in
  0) echo "default (probably enabled by manifest)" ;;
  1) echo "explicitly enabled" ;;
  2) echo "disabled (hard)" ;;
  3) echo "disabled-user" ;;
  4) echo "disabled-until-used" ;;
  *) echo "unknown or package not found" ;;
esac
```

**Also useful — the `hidden` and `suspended` fields in the same line:**
```
hidden=false   # set by pm hide; true means hidden
suspended=false # set by pm suspend; true means suspended
```

---

### 5. Android 12–15 Caveats

#### 5.1 Stock AOSP — No Breaking Change to `pm disable-user`
In stock AOSP, `pm disable-user` behavior has **not changed** from Android 12 through 15. The shell-UID restriction ("Shell can only change between ENABLED and DISABLED_USER") has been present since at least Android 8 and remains unchanged.  
Source: AOSP `PackageManagerService.java` comment, confirmed at:  
https://android.googlesource.com/platform/frameworks/base/+/refs/heads/master/services/core/java/com/android/server/pm/PackageManagerService.java

#### 5.2 Android 12: App Hibernation — Separate from `pm disable-user`
Android 12 introduced **app hibernation** (unused apps auto-revoke permissions + go into "hibernated" state). This is **completely separate** from `pm disable-user`. A hibernated package is NOT the same as a disabled package and does not interfere with explicit `pm disable-user` calls.  
Source: https://billauer.se/blog/2022/09/android-12-opt-out-hibernation/

#### 5.3 `--user 0` Required on Some Android 12+ OEM Builds
On certain OEM builds (e.g., Samsung Galaxy S22 running Android 12+), `pm list packages` without `--user 0` throws a SecurityException. Always include `--user 0` for robustness on Android 12+.  
Source: https://xdaforums.com/t/why-does-pm-list-packages-command-require-the-user-0-argument.4695683/

#### 5.4 OEM-Protected Packages — ColorOS 12/13, Vivo, Amazon, Samsung
Several OEMs have added per-package protection from Android 11 onward:
- **Oppo/OnePlus (ColorOS 12/13):** `pm disable-user` silently returns `new state: default` for OEM-core packages.
- **Vivo/BBK:** SecurityException with `"Cannot disable <pkg> no root permission"`.
- **Amazon Fire OS:** Amazon locked `pm disable-user` entirely in firmware 7.2.7.3+.
- **Meta Quest:** `"Cannot disable a protected package: com.oculus.updater"` even via ADB.
- **Samsung (some ROMs):** Samsung security policy blocks shell from changing component state; `pm disable` gets SecurityException even with Magisk root.

Root access (actual uid=0 via `su`) bypasses these OEM shell restrictions in most cases (but not all — some OEMs use `ProtectedPackages` checks that reject even root).

#### 5.5 Android 15 — New `suspend-quarantine` Command
Android 15 added `pm suspend-quarantine [--user USER_ID] TARGET-PACKAGE` as a stricter variant of suspend. Not relevant for `disable-user`-based bloat removal.  
Source: AOSP `PackageManagerShellCommand.java` (main branch)

#### 5.6 `pm disable` (state=2) Still Requires Root Across All Versions
This is consistently enforced. Shell user always fails on `pm disable` regardless of Android version (12–15). Use `pm disable-user` for shell scripts; escalate to `su` for `pm disable` only when you need to prevent system services from re-enabling the package.

---

### 6. `pm suspend --user 0 <pkg>` — Valid Alternative?

**Syntax:**
```sh
pm suspend [--user USER_ID] TARGET-PACKAGE
pm unsuspend [--user USER_ID] TARGET-PACKAGE
```

**Output on success:**
```
Package com.example.app new suspended state: true
```

**Output on unsuspend:**
```
Package com.example.app new suspended state: false
```

Source: AOSP `PackageManagerShellCommand.java` (`runSuspend` method):  
https://android.googlesource.com/platform/frameworks/base/+/android-8.0.0_r4/services/core/java/com/android/server/pm/PackageManagerShellCommand.java

#### What `pm suspend` does differently from `pm disable-user`

| Aspect | `pm disable-user` | `pm suspend` |
|--------|------------------|--------------|
| API called | `setApplicationEnabledSetting(DISABLED_USER)` | `setPackagesSuspendedAsUser()` |
| App visible in launcher? | **No** — removed from drawer | **Yes** — icon stays but is greyed/marked |
| App launch behavior | Blocked entirely | Blocked; system shows a "this app is suspended" dialog |
| Persistence across reboot | **Yes** — stored in `/data/system/users/0/package-restrictions.xml` | **May be reset** after a reboot (Digital Wellbeing-linked; non-persistent in some cases) |
| Digital Wellbeing prompt | No | Yes — may trigger Digital Wellbeing UI on tap |
| `dumpsys package` field | `enabled=3` | `suspended=true` (separate field) |
| Suitable for bloat removal? | **Yes** — recommended | **No** — not reliable for root modules; reverts |

Sources:  
https://ezme.neocities.org/android/adb_pm (suspend may be disabled after reboots)  
https://android.stackexchange.com/questions/247092/how-to-list-suspended-apps (suspend vs. disable behavioral comparison)

**Verdict:** `pm suspend` is **NOT a valid alternative** for a root module targeting permanent bloat suppression. Use `pm disable-user --user 0 <pkg>` for reliable, persistent disablement without root; use `pm disable <pkg>` with `su` for hard disablement.

---

## Risks & Unknowns

1. **OEM silent failure** — `pm disable-user` returning `"new state: default"` gives exit code 0 with no visible error. Always verify with `pm list packages -d | grep <pkg>` or `dumpsys package <pkg> | grep "enabled="` after disabling.

2. **System auto-re-enable** — Some core apps (notably Google Play Services sub-components) re-enable themselves after disable. UAD-NG notes this explicitly. Workaround: use `pm disable` via `su` (state=2) or `pm uninstall --user 0` instead.

3. **Factory reset wipes disablement** — `pm disable-user` state is stored in `/data/system/users/0/package-restrictions.xml`. A factory reset restores all packages. Package states survive OTA updates but NOT factory resets.

4. **`pm enable` re-enables to state=1 (ENABLED), not state=0 (DEFAULT)** — This means an app previously in DEFAULT state will now be explicitly ENABLED (1) after `pm enable`. Usually harmless.

5. **Multi-user devices** — `--user 0` only affects user 0. Work profiles (user 10/11) are unaffected. On automotive AAOS, system user (user 0) restrictions may differ.

6. **`pm list packages -e` vs `pm list packages -d` completeness** — `-d` only shows packages where `applicationInfo.enabled == false`. Packages set to `DISABLED` (2) or `DISABLED_USER` (3) will appear. Packages in `DEFAULT` (0) where the manifest says `android:enabled="false"` may or may not appear depending on AOSP version; don't rely on this edge case.

---

## Recommendation

For a POSIX sh root module targeting Android 12–15 bloat removal:

```sh
# Disable a package (no root needed, works via ADB shell or root shell)
pm disable-user --user 0 com.example.bloat

# Verify success (check for state=3)
dumpsys package com.example.bloat | grep -E "^\s+User 0:" | grep "enabled=3"

# Re-enable
pm enable --user 0 com.example.bloat

# If pm disable-user silently fails (returns "default"), escalate with root:
su -c "pm disable com.example.bloat"
# or remove for the user:
su -c "pm uninstall --user 0 com.example.bloat"

# Check all disabled packages:
pm list packages -d

# List by state in a script:
enabled=$(dumpsys package com.example.bloat | grep -E "^\s+User 0:" | grep -oE "enabled=[0-9]")
```

**Priority order for disabling packages in a root module:**
1. `pm disable-user --user 0 <pkg>` — try first (works without root, reversible)
2. Verify result; if `new state: default` or package still in `-e` list, escalate
3. `su -c "pm disable <pkg>"` — hard disable with root (irreversible via Settings)
4. `su -c "pm uninstall --user 0 <pkg>"` — per-user uninstall (strong, but harder to undo)

---

## Key Sources

| # | Claim | URL |
|---|-------|-----|
| 1 | `pm list packages` output format, flags | https://android.googlesource.com/platform/frameworks/base/+/master/services/core/java/com/android/server/pm/PackageManagerShellCommand.java |
| 2 | `pm list packages` CTS prefix `"package:"` parse | https://android.googlesource.com/platform/cts/+/master/tests/tests/content/src/android/content/pm/cts/PackageManagerTest.java |
| 3 | `pm disable-user` / `pm enable` output strings, state mapping | https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-cts-8.0_r4/cmds/pm/src/com/android/commands/pm/Pm.java |
| 4 | Shell UID restriction: ENABLED↔DISABLED_USER only | https://android.googlesource.com/platform/frameworks/base/+/refs/heads/master/services/core/java/com/android/server/pm/PackageManagerService.java |
| 5 | `pm suspend` output format, command routing | https://android.googlesource.com/platform/frameworks/base/+/android-8.0.0_r4/services/core/java/com/android/server/pm/PackageManagerShellCommand.java |
| 6 | COMPONENT_ENABLED_STATE constants (0–4) | https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/core/java/android/content/pm/PackageManager.java |
| 7 | `pm disable` requires root — SecurityException confirmed | https://billauer.se/blog/2022/08/android-turn-off-system-update/ |
| 8 | `pm disable-user` "new state: default" silent failure (ColorOS 13) | https://xdaforums.com/t/disable-system-packages-adb-android-13.4563057/ |
| 9 | `pm disable-user` "Cannot disable a protected package" (Meta Quest) | https://forums.jtechforums.org/t/how-to-set-device-owner-via-adb-on-meta-quest-without-losing-developer-mode/5229 |
| 10 | UAD-NG: disable vs uninstall state differences, Android 6+ requirement | https://github.com/Universal-Debloater-Alliance/universal-android-debloater-next-generation/wiki/FAQ |
| 11 | `dumpsys package` `enabled=` field format, `User 0:` line | https://dev.to/larsonzhong/most-complete-adb-commands-4pcg |
| 12 | `pm suspend` non-persistence across reboots, Digital Wellbeing | https://ezme.neocities.org/android/adb_pm |
| 13 | `--user 0` required on Samsung Galaxy S22 for `pm list packages` | https://xdaforums.com/t/why-does-pm-list-packages-command-require-the-user-0-argument.4695683/ |
| 14 | `pm disable-user` output confirmed across many devices | https://www.xda-developers.com/disable-system-app-bloatware-android/ |
| 15 | `pm enable` output `"new state: enabled"` confirmed | https://github.com/Pinaki82/adb-shell-android-bloatware-removal |
