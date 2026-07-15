# KernelSU Module WebUI — Mechanism Deep-Dive

**Prepared:** 2025  
**Sources:** Official KernelSU docs, KernelSU GitHub source (`tiann/KernelSU`), MMRL docs, `5ec1cff/KsuWebUIStandalone`, WXU/MMRL-X documentation

---

## TL;DR (5-Bullet Summary)

- **webroot/ auto-detection:** KernelSU enables the WebUI button for a module *solely* by the presence of a `webroot/index.html` directory — no `module.prop` flag required. The manager serves files from `/data/adb/modules/<id>/webroot/` via `WebViewAssetLoader` at the synthetic HTTPS origin `https://mui.kernelsu.org/`.
- **JavaScript bridge is `window.ksu`:** The Android manager injects a `@JavascriptInterface` object named `ksu` into the WebView. The npm package `kernelsu` wraps it with a callback/Promise layer. Key methods: `exec()` (async, returns `{errno, stdout, stderr}`), `spawn()` (returns a streaming `ChildProcess`), `toast()`, `fullScreen()`, `enableEdgeToEdge()`, `moduleInfo()`, `listPackages()`, `getPackagesInfo()`, `exit()`.
- **Security model:** `allowFileAccess = false`; files are read by the manager itself with root (libsu / SuFile) and served at a fixed synthetic HTTPS origin. There is no CSP set by KernelSU itself; CORS headers (`Access-Control-Allow-Origin: *`) are only added to `ksu://icon/` responses. Remote debugging is disabled by default.
- **Magisk compatibility requires a third-party app:** Native Magisk has no built-in WebUI runner. Module authors can use `5ec1cff/KsuWebUIStandalone` (archived), **MMRL** (built-in WebUI support), or **WebUI X Portable** (`MMRLApp/WebUI-X-Portable`) — all implement the same `window.ksu` interface and serve `webroot/` using the identical mechanism.
- **ONE webroot works everywhere** because the spec is simply `webroot/index.html` + the `window.ksu` bridge. Presence-check `typeof ksu !== 'undefined'` at runtime lets you guard feature calls. MMRL's WebUI X adds extended APIs (`wx:fs`, `wx:pty`, etc.) via an opt-in DEX plugin, but the core `ksu` bridge surface is identical.

---

## 1. The `webroot/` Directory Convention

### Location in the Module

```
/data/adb/modules/<module_id>/
├── module.prop           ← required
├── webroot/              ← WebUI root (presence enables the WebUI button)
│   └── index.html        ← REQUIRED entry point
│   ├── styles.css
│   ├── bundle.js
│   └── (any static assets)
├── service.sh
├── post-fs-data.sh
└── ...
```

**Source:** [kernelsu.org/guide/module-webui.html](https://kernelsu.org/guide/module-webui.html)

**Detection:** The KernelSU manager enables the "WebUI" button for a module **if and only if** the directory `/data/adb/modules/<id>/webroot/` exists. There is no `module.prop` flag (e.g., `webui=true`) — presence of the directory is sufficient.

**Permissions/SELinux:** On module install, KernelSU **automatically** sets the correct permissions and SELinux context for the `webroot/` directory. Do **not** set permissions manually from your install scripts — doing so can break the serving mechanism.

### How the Manager Serves `webroot/`

KernelSU uses **AndroidX `WebViewAssetLoader`** — there is **no standalone HTTP server process**. The serving pipeline is:

1. Manager creates a root shell via `libsu` (`com.topjohnwu.superuser`).
2. A `SuFilePathHandler` (implements `WebViewAssetLoader.PathHandler`) is registered at path prefix `/` with domain `mui.kernelsu.org`.
3. `SuFilePathHandler` uses `SuFile` / `SuFileInputStream` to read files from `/data/adb/modules/<id>/webroot/` with root privileges.
4. `WebViewAssetLoader` intercepts all WebView requests and routes them through `SuFilePathHandler.handle()`.
5. The resulting `WebResourceResponse` is returned to the WebView.

**Origin served to the WebView:** `https://mui.kernelsu.org/`  
(Files in `webroot/` map to `https://mui.kernelsu.org/<path>`)

**Source:** `SuFilePathHandler.java`, `WebViewHelper.kt` — [`tiann/KernelSU`](https://github.com/tiann/KernelSU/tree/main/manager/app/src/main/java/me/weishu/kernelsu/ui/webui)

### Special Internal Paths

| Request path | Response |
|---|---|
| `https://mui.kernelsu.org/internal/insets.css` | CSS variables for safe-area insets (enables edge-to-edge) |
| `https://mui.kernelsu.org/internal/colors.css` | Monet/Material You color vars (empty string on standalone apps) |
| `ksu://icon/<packageName>` | PNG app icon (512 px), CORS `Access-Control-Allow-Origin: *` |

`ksu://icon/` is handled by a separate `shouldInterceptRequest` check before falling through to the asset loader.

### Path Traversal / Security in File Serving

`SuFilePathHandler` enforces:
- **Forbidden roots:** rejects any `directory` argument that starts with `/data/data` or `/data/system`.
- **Path traversal prevention:** `getCanonicalFileIfChild()` resolves the requested path canonically and verifies it is a descendant of `webroot/`; returns `null` (→ HTTP 404) if it escapes.
- **External storage:** not supported (documented explicitly).

---

## 2. Full JavaScript API

### Package

```bash
yarn add kernelsu
# or
npm install kernelsu
```

The `kernelsu` npm package ([GitHub: `tiann/KernelSU/js/`](https://github.com/tiann/KernelSU/tree/main/js)) is a thin wrapper over `window.ksu` (the Android `@JavascriptInterface` object).

### How the Bridge Works

The Android manager calls `webView.addJavascriptInterface(WebViewInterface(state), "ksu")` — so **`window.ksu`** is the raw Android interface. The npm package wraps it with Promises and event emitters.

For async methods:
- A unique callback name is generated: `` `exec_callback_${Date.now()}_${counter++}` ``
- The callback function is stored on `window[callbackName]`
- Android invokes `window[callbackName](errno, stdout, stderr)` when done
- The function is deleted from `window` after invocation

---

### `exec(command, options?)` → `Promise<{errno, stdout, stderr}>`

**Signature:**
```typescript
exec(command: string, options?: { cwd?: string; env?: Record<string, string> }): Promise<{ errno: number; stdout: string; stderr: string }>
```

**Under the hood:** Calls `ksu.exec(command, JSON.stringify(options), callbackFuncName)` on the native side, which runs the command synchronously in a **new root shell** (`withNewRootShell(true)`), then invokes the JS callback.

**Returns:** A Promise that resolves to:
- `errno` — exit code (0 = success)
- `stdout` — full stdout as a single string (lines joined with `\n`)
- `stderr` — full stderr as a single string (lines joined with `\n`)

```javascript
import { exec } from 'kernelsu';

const { errno, stdout, stderr } = await exec('getprop ro.product.model');
// errno: 0
// stdout: "Pixel 8"
// stderr: ""

// With options:
const result = await exec('ls -la', { cwd: '/data/local/tmp', env: { MY_VAR: 'hello' } });
```

---

### `spawn(command, args?, options?)` → `ChildProcess`

**Signature:**
```typescript
spawn(
  command: string,
  args?: string[],
  options?: { cwd?: string; env?: Record<string, string> }
): ChildProcess
```

Also accepts `spawn(command, options)` (two-arg form — `args` can be omitted).

**Returns:** a `ChildProcess` instance with:

| Member | Type | Description |
|---|---|---|
| `stdout` | `Stdio` (custom event emitter) | Emit `'data'` per line of stdout output |
| `stderr` | `Stdio` (custom event emitter) | Emit `'data'` per line of stderr output |
| `on('exit', cb)` | `(code: number) => void` | Fired when process ends |
| `on('error', cb)` | `(err: Error) => void` | Fired on non-zero exit; `err.exitCode` is set |

**Under the hood:** The Android side uses `createRootShell(true)`, enqueues the job with `.enqueue()`, and calls `.emit('data', line)` on the JS `ChildProcess` object (stored at `window[callbackName]`) for each line of stdout/stderr. When done, calls `.emit('exit', code)`.

```javascript
import { spawn } from 'kernelsu';

const proc = spawn('logcat', ['-d', '-v', 'brief']);
proc.stdout.on('data', (line) => console.log('out:', line));
proc.stderr.on('data', (line) => console.error('err:', line));
proc.on('exit', (code) => console.log('Exited:', code));
proc.on('error', (err) => console.error('Error:', err.exitCode, err.message));
```

---

### `toast(message)` → `void`

```typescript
toast(message: string): void
```

Shows a `Toast.LENGTH_SHORT` Android toast on the UI thread.

```javascript
import { toast } from 'kernelsu';
toast('Settings saved!');
```

---

### `fullScreen(enable)` → `void`

```typescript
fullScreen(enable: boolean): void
```

Hides/shows system UI bars (status bar + navigation bar). When `enable = true`, also calls `enableEdgeToEdge(true)`.

```javascript
import { fullScreen } from 'kernelsu';
fullScreen(true);   // enter full screen
fullScreen(false);  // restore system bars
```

---

### `enableEdgeToEdge(enable)` → `void`

```typescript
enableEdgeToEdge(enable?: boolean): void
```

Sets WebView padding to 0 (`enable = true`) or restores `safeDrawing` insets. **Disabled by default.**  
Auto-enabled when your page requests `internal/insets.css`:

```html
<link rel="stylesheet" type="text/css" href="/internal/insets.css" />
```

---

### `moduleInfo()` → `object`

```typescript
moduleInfo(): {
  id: string;
  moduleDir: string;        // e.g. "/data/adb/modules/my_module"
  updateJson?: string;
  enabled: boolean;
  update: boolean;
  remove: boolean;
  // …plus all fields from module.prop
}
```

> **Note:** There is no standalone `moduleDir()` function. The module directory is returned inside the `moduleInfo()` result object as `moduleDir`.

```javascript
import { moduleInfo } from 'kernelsu';
const info = moduleInfo();
console.log(info.moduleDir);  // "/data/adb/modules/my_battery_module"
console.log(info.id);         // "my_battery_module"
```

---

### `listPackages(type)` → `string[]`

```typescript
listPackages(type: 'user' | 'system' | 'all'): string[]
```

Returns an array of package name strings (e.g., `["com.android.settings", ...]`).

---

### `getPackagesInfo(packages)` → `PackagesInfo[]`

```typescript
interface PackagesInfo {
  packageName: string;
  versionName: string;
  versionCode: number;
  appLabel: string;
  isSystem: boolean;
  uid: number;
}

getPackagesInfo(packages: string[]): PackagesInfo[]
```

---

### `exit()` → `void`

Closes the WebUI Activity (equivalent to the user pressing Back).

---

### Complete API Import Example

```javascript
import { exec, spawn, toast, fullScreen, enableEdgeToEdge,
         moduleInfo, listPackages, getPackagesInfo, exit } from 'kernelsu';
```

---

## 3. Running Shell Commands — Sync vs Async

### Pattern 1: One-shot command, full output (recommended)

```javascript
import { exec } from 'kernelsu';

async function getBatteryLevel() {
  const { errno, stdout, stderr } = await exec(
    'cat /sys/class/power_supply/battery/capacity'
  );
  if (errno !== 0) throw new Error(stderr);
  return parseInt(stdout.trim(), 10);
}
```

### Pattern 2: Long-running / streaming output

```javascript
import { spawn } from 'kernelsu';

function tailLog(path) {
  const proc = spawn('tail', ['-f', path]);
  proc.stdout.on('data', (line) => appendToUI(line));
  proc.stderr.on('data', (line) => console.error(line));
  proc.on('exit', (code) => console.log('tail ended:', code));
  return proc; // caller can keep reference
}
```

### Pattern 3: Multiple sequential commands (use semicolons or a heredoc)

```javascript
const { stdout } = await exec(`
  dumpsys battery | grep level;
  cat /sys/class/thermal/thermal_zone0/temp
`);
```

### Pattern 4: Command with environment and working directory

```javascript
const { stdout } = await exec('./my_script.sh', {
  cwd: moduleInfo().moduleDir,
  env: { CONFIG_PATH: '/data/local/tmp/config.json' }
});
```

> **Key distinction:** `exec` collects output entirely before resolving; `spawn` streams each line as it arrives. For commands that produce megabytes of output or that run indefinitely, always use `spawn`.

---

## 4. Security Model

| Aspect | Value |
|---|---|
| JavaScript enabled | Yes (`javaScriptEnabled = true`) |
| DOM Storage | Yes (`domStorageEnabled = true`) |
| File access via `file://` | **Disabled** (`allowFileAccess = false`) |
| Origin served | `https://mui.kernelsu.org/` (synthetic, via WebViewAssetLoader) |
| Content Security Policy | **None set by KernelSU itself** |
| CORS | Only on `ksu://icon/` responses (`Access-Control-Allow-Origin: *`). Asset loader responses carry no CORS header |
| Remote debugging | **Off by default**; toggled via `Settings → enable_web_debugging` SharedPref |
| Sandboxing | Standard Android WebView sandbox (separate process, no native code execution from JS) |
| Root shell access | Only through the `ksu` JS bridge — the WebUI JS cannot escape to arbitrary root commands except via `exec()`/`spawn()` which are always mediated by the bridge |
| Path traversal | Blocked by `SuFilePathHandler.getCanonicalFileIfChild()` |
| Forbidden paths | `/data/data`, `/data/system` blocked at file handler level |

**Key design choice:** Because `allowFileAccess = false`, the WebUI cannot read arbitrary device files via `file://` URIs. All file access goes through the root-privileged bridge, which means only commands explicitly called via `exec()`/`spawn()` can touch sensitive paths.

**No CORS lockdown on outbound requests:** The WebView can make network requests to arbitrary URLs (standard WebView behavior), as no `WebViewClient.shouldOverrideUrlLoading` network block is in place.

---

## 5. Magisk Compatibility — Three Options for a Single `webroot/`

Native Magisk has **no built-in WebUI runner**. Three apps implement the identical `window.ksu` bridge for Magisk modules:

### Option A: `5ec1cff/KsuWebUIStandalone` (archived)

- **Repo:** [github.com/5ec1cff/KsuWebUIStandalone](https://github.com/5ec1cff/KsuWebUIStandalone)
- **Status:** Archived (read-only as of July 2025); last release v1.0 (Oct 2024)
- **Language:** Kotlin 65.5% / Java 34.5% (same stack as KernelSU manager)
- **How it works:** Standalone APK that lists installed Magisk/KernelSU/APatch modules, lets you tap to open their `webroot/`, and injects the same `window.ksu` bridge
- **`internal/colors.css`:** Returns empty string (no Monet/Material You theming available outside the KernelSU manager's Compose context)
- **Recommendation:** Use WebUI X Portable instead (actively maintained)

### Option B: MMRL (Magisk Module Repo Loader)

- **Repo:** [github.com/MMRLApp/MMRL](https://github.com/MMRLApp/MMRL)
- **Docs:** [mmrl.dev](https://mmrl.dev)
- **Supported root managers:** Magisk 24.0+, KernelSU 0.5.1+, APatch 10253+
- **Built-in WebUI:** MMRL includes WebUI X as a first-class feature — any module with `webroot/index.html` gets a WebUI button in the module list
- **WebUI X** extends the base `ksu` API with additional modules via an opt-in DEX plugin system (see §5c)
- **Compatibility:** MMRL exposes the **same `window.ksu` bridge** as native KernelSU, so existing WebUI modules work without changes

### Option C: WebUI X Portable (recommended for Magisk-only)

- **Repo:** [github.com/MMRLApp/WebUI-X-Portable](https://github.com/MMRLApp/WebUI-X-Portable)
- **Play Store:** "WebUI X: Portable" (`com.dergoogler.mmrl.wx`)
- **Status:** Actively maintained (29 releases as of May 2025)
- **Supported root managers:** Magisk, KernelSU, APatch (same tripartite compatibility)
- **Extra APIs vs native KernelSU:** Adds CSP controls, kill-shell, SPA history fallback, auto Eruda console injection, Pull-to-Refresh, dynamic theming — all backwards-compatible

### Compatibility Shim Pattern (JavaScript side)

Since all three options expose `window.ksu`, no explicit shim is needed for the core API. Use a feature detection guard:

```javascript
// Check if running inside a KSU-compatible WebUI host
if (typeof ksu === 'undefined') {
  // Fallback for running in a plain browser (dev/testing only)
  window.ksu = {
    exec: (cmd, opts, cb) => { cb(1, '', 'Not in KSU environment'); },
    toast: (msg) => console.log('[toast]', msg),
    moduleInfo: () => JSON.stringify({ id: 'dev', moduleDir: '/tmp' }),
    // …etc.
  };
}
```

For MMRL WebUI X extended features, check for `global.require`:

```javascript
// Extended MMRL/WebUI X API (opt-in, requires WXU DEX plugin)
if (typeof global !== 'undefined' && typeof global.require === 'function') {
  const pty = global.require('wx:pty');   // streaming shell (WebUI X v213+)
  const fs  = global.require('wx:fs');    // filesystem
  const mod = global.require('wx:module'); // module directory paths
}
```

### WXU (WebUI X Utility) Extended Module API

Requires `config.json` in `webroot/`:

```json
{
  "dexFiles": [
    {
      "type": "dex",
      "path": "plugins/webui.dex",
      "className": "dev.mmrl.Global"
    }
  ]
}
```

Available `global.require()` modules:

| Module | Interface | Notes |
|---|---|---|
| `wx:fs` | `FileSystem` | File read/write with root |
| `wx:process` | `Process` | Process management |
| `wx:module` | `Module` | `getModuleDir()`, `getWebRootDir()`, etc. |
| `wx:pm` | `PackageManager` | Package queries |
| `wx:reflect` | `Reflect` | Java reflection |
| `wx:pty` | `Pty.Shell` | PTY shell (requires WebUI X v213+) |

`Module` interface methods (all return `string`):

```typescript
interface Module {
  getId(): string;             // module ID
  getModuleDir(): string;      // /data/adb/modules/<id>
  getWebRootDir(): string;     // /data/adb/modules/<id>/webroot
  getModulesDir(): string;     // /data/adb/modules
  getModuleConfigDir(): string; // /data/adb/modules/<id>/config
  getConfigDir(): string;      // config directory
  getAdbDir(): string;         // /data/adb
  getSystemDir(): string;      // <moduleDir>/system
  getPropFile(): string;       // path to module.prop
}
```

**Source:** [docs.mmrl.dev/interfaces/WebUI_X_Utility_Plugin.Module.html](https://docs.mmrl.dev/interfaces/WebUI_X_Utility_Plugin.Module.html), [github.com/MMRLApp/WXU](https://github.com/MMRLApp/WXU)

---

## 6. `module.prop` Fields and Manifest Structure

### Mandatory Fields

```ini
id=my_battery_module
name=My Battery Module
version=v1.0.0
versionCode=1
author=YourName
description=Optimizes battery on HyperOS/MIUI devices
```

**Field constraints:**
- `id` must match regex `^[a-zA-Z][a-zA-Z0-9._-]+$`
- `versionCode` must be an integer
- All fields are single-line strings
- File **must** use **UNIX (LF)** line endings — Windows line endings (CRLF) break parsing

### Optional Fields Relevant to WebUI

```ini
updateJson=https://example.com/update.json   # auto-update endpoint
webuiIcon=icon/webui.png                     # custom icon for WebUI button (relative to MODDIR)
actionIcon=icon/action.png                   # custom icon for Action button (relative to MODDIR)
```

> **`webuiIcon`** — optional path to a PNG/WebP icon shown on the WebUI shortcut button in the KernelSU Manager module list. Relative to the module root (e.g., `webuiIcon=icon/icon.png` → `/data/adb/modules/<id>/icon/icon.png`).

> **There is NO `webui=true` flag or `minKernelSU=` version field.** WebUI is activated purely by directory presence. The manager detects the `webroot/` directory at runtime.

### Minimum Viable Module Structure for WebUI

```
my_module/
├── module.prop          ← required (fields above)
├── META-INF/
│   └── com/google/android/
│       ├── update-binary     ← Magisk-compatible installer
│       └── updater-script    ← "#MAGISK" marker
└── webroot/
    └── index.html           ← required
```

The `META-INF/` Magisk installer structure ensures the zip is flashable via Magisk Recovery as well.

### Optional: `banner.png` / `banner.webp`

Placed at module root (or optionally inside `webroot/`), shown as a module card banner in KernelSU-Next and modern managers.

---

## 7. Key Implementation Files (for Reference)

| File | Path in `tiann/KernelSU` | Purpose |
|---|---|---|
| `WebViewHelper.kt` | `manager/…/ui/webui/WebViewHelper.kt` | WebView setup, asset loader, JS interface registration |
| `WebViewInterface.kt` | `manager/…/ui/webui/WebViewInterface.kt` | All `@JavascriptInterface` methods |
| `SuFilePathHandler.java` | `manager/…/ui/webui/SuFilePathHandler.java` | Root-privileged file serving |
| `WebUIActivity.kt` | `manager/…/ui/webui/WebUIActivity.kt` | Activity shell; reads `moduleId` from intent query param `?id=` |
| `Insets.kt` | `manager/…/ui/webui/Insets.kt` | Edge-to-edge insets CSS/JS injection |
| `js/index.js` | `js/index.js` | npm `kernelsu` package — Promise/event wrappers |
| `js/index.d.ts` | `js/index.d.ts` | TypeScript types |

---

## 8. Risks and Unknowns

1. **No CSP by default** — KernelSU itself sets no Content-Security-Policy on the WebView. A malicious or compromised WebUI module could call `exec()` with arbitrary root commands. MMRL WebUI X adds optional CSP; if targeting MMRL, consider it.

2. **`localStorage` tied to manager app** — Data in `localStorage` is lost if the KernelSU Manager APK is reinstalled or cleared. For persistent config, write to `/data/adb/modules/<id>/` (via `exec`) or use a dedicated config directory.

3. **`internal/colors.css` not universally available** — Returns empty string on `KsuWebUIStandalone` and `WebUI X Portable` (not all managers implement Monet/Material You theming). Don't rely on it for functional behavior.

4. **KsuWebUIStandalone is archived** — The original `5ec1cff/KsuWebUIStandalone` repository is archived and no longer maintained. Direct users to MMRL or WebUI X Portable instead.

5. **Root shell per `exec()` call is expensive** — Each `exec()` call spawns a new root shell (`withNewRootShell(true)`). For multiple sequential commands, batch them (semicolons/shell functions) or use `spawn()` with a persistent shell.

6. **`minKernelSU` does not exist** — There is no version-gating field in `module.prop`. If your WebUI requires a specific API version (e.g., `getPackagesInfo`), detect it in JS at runtime: `typeof ksu.getPackagesInfo === 'function'`.

7. **Magisk WebUI** is **not** built into native Magisk — users on stock Magisk without MMRL/WebUI X will see no WebUI button. If targeting Magisk users, instruct them to install MMRL or WebUI X Portable.

---

## 9. Recommendation

For a module that targets **both KernelSU and Magisk** with a single `webroot/`:

1. Use the standard `webroot/index.html` structure — no `module.prop` flags needed.
2. Import from the `kernelsu` npm package for the core API; bundle with Parcel or Vite.
3. Include a runtime feature-detect for the `ksu` bridge (guard against plain-browser dev builds).
4. For Magisk users: recommend MMRL or WebUI X Portable. Do not depend on the archived `KsuWebUIStandalone`.
5. If you need file-system or PTY access beyond `exec()`/`spawn()`, include the WXU DEX plugin via `config.json` — but make that code path optional (check `typeof global !== 'undefined'`).
6. Do **not** manually set permissions or SELinux labels on `webroot/` — KernelSU handles this at install time.
7. Persistent storage → write to `/data/adb/modules/<id>/config/` via `exec('mkdir -p …; echo … > …')`, not `localStorage`.

---

## Sources

1. [kernelsu.org/guide/module-webui.html](https://kernelsu.org/guide/module-webui.html) — Official WebUI documentation
2. [kernelsu.org/guide/module.html](https://kernelsu.org/guide/module.html) — Module structure & `module.prop` fields
3. [github.com/tiann/KernelSU/blob/main/js/index.js](https://github.com/tiann/KernelSU/blob/main/js/index.js) — npm `kernelsu` package source (Promise/event wrappers)
4. [github.com/tiann/KernelSU/blob/main/js/README.md](https://github.com/tiann/KernelSU/blob/main/js/README.md) — API documentation
5. [github.com/tiann/KernelSU/…/webui/SuFilePathHandler.java](https://github.com/tiann/KernelSU/blob/main/manager/app/src/main/java/me/weishu/kernelsu/ui/webui/SuFilePathHandler.java) — File serving implementation
6. [github.com/tiann/KernelSU/…/webui/WebViewInterface.kt](https://github.com/tiann/KernelSU/blob/main/manager/app/src/main/java/me/weishu/kernelsu/ui/webui/WebViewInterface.kt) — Android JS bridge
7. [github.com/tiann/KernelSU/…/webui/WebViewHelper.kt](https://github.com/tiann/KernelSU/blob/main/manager/app/src/main/java/me/weishu/kernelsu/ui/webui/WebViewHelper.kt) — WebView configuration
8. [github.com/5ec1cff/KsuWebUIStandalone](https://github.com/5ec1cff/KsuWebUIStandalone) — Standalone WebUI app for Magisk (archived)
9. [github.com/MMRLApp/MMRL](https://github.com/MMRLApp/MMRL) — MMRL module manager with built-in WebUI X
10. [mmrl.dev/guide/webuix/](https://mmrl.dev/guide/webuix/) — WebUI X documentation
11. [docs.mmrl.dev/interfaces/WebUI_X_Utility_Plugin.Module.html](https://docs.mmrl.dev/interfaces/WebUI_X_Utility_Plugin.Module.html) — MMRL Module interface
12. [github.com/MMRLApp/WXU](https://github.com/MMRLApp/WXU) — WXU DEX plugin API
13. [github.com/MMRLApp/WebUI-X-Portable](https://github.com/MMRLApp/WebUI-X-Portable) — WebUI X Portable (KsuWebUIStandalone replacement)
14. [github.com/NKU100/zygisk-module-webui-template/blob/master/DEVELOPMENT_NOTES.md](https://github.com/NKU100/zygisk-module-webui-template/blob/master/DEVELOPMENT_NOTES.md) — Independent KSU WebUI implementation notes
15. [github.com/barsikus007/ksu-webui-module-template](https://github.com/barsikus007/ksu-webui-module-template) — Multi-manager module template
