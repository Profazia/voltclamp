# Bootloop Escape & Safe Mode (CSO control C3)

VoltClamp writes to real hardware nodes (charging, thermal, CPU/GPU). If a
persisted setting ever makes a device unstable at boot, the user must be able to
recover **without** root access, adb, or the WebUI. That is what the escape file
provides.

## For users — how to recover a misbehaving device

1. Reboot to a state where you can reach the shared storage (`/sdcard`). Any of:
   - the device booting normally but sluggish/unstable,
   - a file manager in recovery/TWRP,
   - `adb shell` if it comes up,
   - mounting the userdata/sdcard partition from another OS.
2. Create an **empty file** named exactly:

   ```
   /sdcard/.voltclamp_safe
   ```

   (Fallback path, same effect: `/storage/emulated/0/.voltclamp_safe`.)
3. Reboot.

On the next boot VoltClamp detects the file and enters **safe mode**: it skips
**every** risky hardware write and does not start the scheduler. The device
boots in stock condition. Delete the file (or uninstall the module) once
recovered.

Two more manager-level kill switches are also honored, in case you cannot reach
`/sdcard`:

- Disabling the module in Magisk/KernelSU (creates `disable` in the module dir).
- Removing the module (creates `remove` in the module dir) — takes effect next boot.

## For integrators — the shared helper

`engine/lib/safemode.sh` is the single source of truth. Boot scripts source it
and gate on it:

```sh
. "$MODDIR/engine/lib/safemode.sh"
if safe_mode_active; then
    log WARN "safe mode active ($(safe_mode_reason)) — skipping risky writes"
    exit 0
fi
```

### Public interface

| Function | Behavior |
|----------|----------|
| `safe_mode_active` | exit 0 (true) if the escape file **or** a Magisk `disable`/`remove` flag is present |
| `safe_mode_reason` | echoes `escape-file` / `module-disabled` / `module-remove` / `none` |
| `safemode_modid` | resolves the module id from `$MODID` or `module.prop` (never hardcoded) |
| `safemode_escape_file` | echoes the canonical escape-file path |
| `safemode_arm [reason]` | creates the escape file (watchdog use) |
| `safemode_disarm` | removes the escape file(s) — idempotent |
| `safemode_self_disable` | writes `$MODDIR/disable` (watchdog kill-switch) |

### Watchdog / clean-boot handshake

`post-fs-data.sh` / `service.sh` (WS5) implement the clean-boot handshake using
`overrides.pendingCommit` in `config/settings.json`: a risky apply arms
`pendingCommit` before writing and clears it only after a settled boot. If a
previous boot armed it but never cleared it (a suspected bootloop), the next
boot **disarms** — it resets `extremeConfirmed=false`, removes `pendingCommit`,
and applies only safe writes. `safemode.sh` provides the escape-file/kill-switch
primitives that back this up.

### Testing (device-free)

`test/safemode_test.sh` proves the whole mechanism with zero device. It
redirects the escape-file base dirs via `$SAFEMODE_SDCARD` / `$SAFEMODE_STORAGE`
(unset on a real device, so `/sdcard` is used) and, when `service.sh` is present,
runs `VOLTCLAMP_TEST=1 sh service.sh` to assert the stale-`pendingCommit` disarm.
Run it as part of `test/run_all.sh`.
