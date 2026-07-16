# VoltClamp — Adversarial Verification Report (QA)

**Reviewer:** Senior QA Engineer · independent verification against `CONTRACTS.md`,
`security/THREAT-MODEL.md` (M1–M14), and `design/voltclamp/tokens.css`.
**Mode:** report-only (no fixes shipped; one throwaway local rename + one throwaway
fixture flip were used ONLY to make otherwise-blank surfaces verifiable, then reverted).

## Verdict: **BLOCKED**

The security architecture, safety invariants, shell test suite, and packaging are in
excellent shape — **13.5 of the 14 MUSTs verify cleanly** and the shell suite is green.
But the product's entire reason to exist — the on-device WebUI — **renders as a blank
screen as shipped** because of a duplicate-`id` collision (Critical #1). That is a hard
ship-stopper on the primary target (mobile WebView). It is a ~1-line fix; once fixed
(plus the two console/CSP cleanups) this is ship-ready.

---

## Environment (exact commands + outcomes)

| Step | Command | Result |
|---|---|---|
| Install PW | `npm i -D playwright && npx playwright install chromium` | ✅ installed (deps were already present in `web/`) |
| Build web | `cd web && npm run build` (`tsc && vite build`) | ✅ built in ~113ms → `module/webroot/` |
| Shell suite | `sh tests/run.sh` | ✅ **80 passed, 0 failed** (see note) |
| Shellcheck | `shellcheck -s sh module/bin/vc module/bin/lib/*.sh module/bin/domains/*.sh` | ✅ **exit 0, no warnings** |
| vc smoke | `VC_SYSFS_ROOT=tests/fake-sysfs … vc --api` / `vc get cpu` | ✅ valid envelope JSON, cap-derived data |
| npm audit | `cd web && npm audit` | ✅ **found 0 vulnerabilities** |
| jq vendor | `file module/bin/vendor/jq-*` | ✅ real ARM ELF (aarch64 + 32-bit ARM, static, stripped) |
| Serve + drive | `vite preview` / `python3 -m http.server` + Playwright | ✅ every tab screenshotted & viewed |

> **Note on the shell suite (history):** at the start of my review `sh tests/run.sh`
> reported **16 passed / 64 failed** and `vc --api` failed, because
> `module/bin/domains/net.sh` and `wakelock.sh` each had an **unterminated single-quoted
> regex** (`grep -E '^[0-9]+` with no closing `$'`) — since `vc` sources the domain files,
> the parse error cascaded and broke almost every subcommand. **BackendEngineer_5 fixed
> both files mid-review**; the current tree is green and shellcheck-clean. Flagging so the
> CTO confirms the fix is committed (see Important #4).

---

## Coverage checklist (every route / flow / MUST → verdict)

### WebUI tabs (hash routes) — primary device mobile 390×844
| Tab | Route | Verdict |
|---|---|---|
| Live (telemetry dashboard) | `#/dashboard` | ⚠️→✅ blank as shipped (Crit #1); renders correctly once mount fixed |
| CPU / GPU | `#/cpu` | ⚠️→✅ same; renders correctly (cpu0 protected "BOOT" chip, sliders, governors) |
| Charging | `#/charge` | ⚠️→✅ renders; **mobile layout overlap** (Imp #3); bypass off+warning ✅ |
| Apps + Wakelock | `#/apps` | ⚠️→✅ renders (freeze/hibernate + search + type filter) |
| Screen | `#/screen` | ⚠️→✅ renders (refresh/resolution/brightness) |
| Network + Doze | `#/network` | ⚠️→✅ renders (Doze + per-app restriction) |
| HyperOS / MIUI | `#/miui` | ✅ correctly **caps-hidden** on non-Xiaomi; renders correctly when caps enable it |
| Automation | `#/automation` | ⚠️→✅ renders (profiles + schedules/triggers) |

`⚠️→✅` = **blank on the shipped build** due to Critical #1; **verified correct** after a
throwaway local mount-id fix. The blank state is what a user gets today.

### Security MUSTs (THREAT-MODEL §9)
| MUST | Where verified | Verdict |
|---|---|---|
| **M1** spawn(argv[]) only, token encode `^[A-Za-z0-9._:/-]{1,64}$` | `web/src/bridge.ts:35,83-95,150`; only file importing `kernelsu` | ✅ |
| **M2** structured body over stdin/`VC_BODY_JSON`, strict-parsed, never sourced | `bridge.ts:130-132`; `vc` reads env JSON | ✅ |
| **M3** `set -euf`, IFS reset, `LC_ALL=C`, umask 077, quoted expansions | `module/bin/lib/core.sh:13-21` | ✅ |
| **M4** per-arg §2.3 validators, fail-closed; arity + subcommand allowlist | `lib/validate.sh` (all 8 types); `vc:83,867` | ✅ (green suite exercises each) |
| **M5** single audited `write_node`, canonicalise, deny-by-default allowlist, no input path | `lib/nodes.sh:104-142,163-177` | ✅ |
| **M6** caps mandatory, ranges from device nodes, unknown ⇒ disabled/hidden | `lib/caps.sh`; HyperOS hidden via `caps.json` + `hyperos.ts:29` | ✅ |
| **M7** never cpu0, never last CPU, freq∈set, min≤max, gov∈avail | `domains/cpu.sh:229,237,164`; safety suite | ✅ |
| **M8** charge [40,100] + node-max clamp, µA, bypass guarded/watchdog/off-by-default, fault-abort | `domains/charge.sh:127-128,138,97-104,149-210` | ✅ |
| **M9** never disable all zones, safety floor, watchdog, daemon-kill not default | `domains/thermal.sh:15-22,50-62,87` | ✅ |
| **M10** offline self-contained webroot + strict CSP, connect-src none | `module/webroot/index.html:9`; zero external requests observed | ✅ *(but see Imp #2 — inline-style CSP violation)* |
| **M11** no eval/new Function/innerHTML/inline handlers | grep of `web/src` + built JS clean; `ui/dom.ts` DOM-only | ✅ |
| **M12** profile safe-name basename + strict JSON parse + re-validate every field | `vc:881,886,891`; green suite (traversal/hostile-key/value rejected whole) | ✅ |
| **M13** fail-safe boot, staged-apply, auto-disable | `service.sh:83-111`; green apply-boot fail-safe cases | ✅ |
| **M14** stock capture first-run, panic-reset, boot-survivable disable, clean uninstall | `customize.sh:159`; `uninstall.sh`; `core.sh:57-61` | ✅ |
| **S7** pinned deps + lockfile + clean audit; real vendored jq; self-contained webroot | `npm audit`=0; `file jq-*`=ARM ELF | ✅ |

### Console / network (M10 runtime)
- ✅ **No external network** — only `/`, `/assets/*.js|css`, and self-hosted `*.woff2`
  were requested. `connect-src 'none'` honored; no CDN/fetch/analytics.
- ❌ **CSP inline-style violation on every page** (Important #2).
- ➖ **`frame-ancestors` in `<meta>` ignored** — logged as an error every page (Minor #5).
- ✅ No `eval`/`new Function` errors; no page errors.

---

## Screenshots (saved + what each shows)
Rendered captures were produced against a **local mount-fix copy** (see Critical #1);
the shipped build shows a blank canvas for all of these.
- `screenshots/mobile/*-01.png` — the shipped build: **blank dark canvas (2.7 KB)**, all tabs.
- `screenshots/m/{dashboard,cpu,charge,apps,screen,network,automation}-mobile-dark-0{1,2}.png` — full render, mobile 390×844.
- `screenshots/hyperos/miui-mobile-dark-01.png` — HyperOS panel (caps-enabled), labeled selectors, safe stock default.
- `screenshots/final/panic-confirm-mobile.png` — PANIC confirm dialog (confirm-gated, danger CTA).
- `screenshots/final/dashboard-tablet.png` (768) / `dashboard-desktop.png` (1280) / `cpu-desktop.png`.
- `screenshots/final/dashboard-mobile-lightscheme.png` — renders **dark** under `colorScheme:light` → dark-only-by-design confirmed.

**Theme/telemetry checks (all ✅ on the mount-fixed build):** dark carbon + electric-lime
via semantic tokens (built CSS uses `var(--vc-*)`, no stray hex in components); numerics
in JetBrains Mono, tabular; sparklines animate at ~1 Hz (current −411→−429 mA, temp
32.4→33.1 °C, voltage, CPU freq, thermal all drift between samples); PANIC present +
confirm-gated; charge-bypass toggle OFF by default with a loud amber danger warning;
HyperOS greys/hides out under caps.

---

## CRITICAL (must fix before ship)

### C1 — WebUI renders **completely blank** as shipped (duplicate `id="app"`)
- **Where:** `web/index.html:75` `<symbol id="app">` (the "apps" grid icon in the inline
  SVG sprite) collides with the mount point `web/index.html:156` `<div id="app">`. Same
  in the built output `module/webroot/index.html:77` vs `:158`. Consumed at
  `web/src/main.ts:20` `document.getElementById("app")`.
- **Observed:** `getElementById("app")` returns the **first** element in DOM order — the
  `<symbol>`, not the `<div>`. The entire app therefore mounts *inside an SVG `<symbol>`*
  (foreign content, within `<svg style="display:none">`). DOM proof:
  `getElementById('app').tagName === "symbol"`; ancestor chain of the rendered shell is
  `BUTTON.vc-panic → HEADER.vc-header → DIV.vc-app → symbol → svg`; every element computes
  `0×0`; the page is a blank 2.7 KB dark canvas at every route and every viewport.
- **Expected:** the app mounts into the `<div id="app">`; UI renders.
- **Impact:** UX severity **4 / catastrophic** — the product is 100% non-functional for a
  user; the WebUI *is* the product. This is the primary device target (phone WebView).
- **Root cause (clean-code):** id namespace collision + `getElementById` disinformation.
- **Fix (one line, reviewer-confirmed to work):** rename the sprite symbol id (e.g.
  `id="apps-grid"`) or the mount id, or select the mount by a guaranteed-unique id. After a
  throwaway rename, all eight tabs render correctly (see screenshots) — nothing else is
  wrong with the render pipeline. Also add a build/CI guard against duplicate ids.

---

## IMPORTANT (should fix)

### I2 — Strict CSP is violated by the app's own HTML (inline `style` attribute)
- **Where:** the inline SVG sprite `<svg … style="display: none">` in
  `module/webroot/index.html` (and `web/index.html` source, ~line 24).
- **Observed:** every page logs
  `Applying inline style violates … 'style-src 'self'' … The action has been blocked.`
  The app's own strict CSP (`style-src 'self'`, correctly no `unsafe-inline`) blocks the
  inline `style` **attribute**. Fires on 8/8 pages.
- **Expected:** clean console, zero CSP violations (brief + M10).
- **Impact:** low functional risk (a non-rendering sprite; `<defs>/<symbol>` don't paint
  even without `display:none`), but it is a real, repeatable CSP violation from shipped
  code and it fails the "console must be clean" bar. The runtime DOM helper is fine — it
  uses CSSOM (`Object.assign(el.style, …)`), which CSP allows; this is the only inline
  style **attribute** in the app.
- **Fix:** move `display:none` to a CSS class (or use `hidden` / `width="0" height="0"`)
  on the sprite `<svg>`. Do **not** add `unsafe-inline` (that would weaken M10).

### I3 — Mobile layout overlap on Charging → "Charge bypass"
- **Where:** `web/src/panels/charging.ts` (bypass card); `screenshots/m/charge-mobile-dark-02.png`.
- **Observed:** at 390 px (the **primary** target) the field hint "Requires explicit
  confirmation each time it is enabled." is squeezed into a very narrow left column,
  wrapping one word per line and visually colliding with the "Bypass charging (input
  suspend)" toggle row.
- **Expected:** hint text and the switch row don't overlap at 390 px.
- **Impact:** UX severity 2–3 on the primary device; the safety-critical bypass control is
  the one place clarity matters most, so the collision undermines the (otherwise good)
  danger messaging.
- **Fix:** let the field label/hint take full width above the switch on narrow viewports,
  or cap the hint column and stack the control.

### I4 — Confirm the mid-review shell syntax-error fix is committed
- **Where:** `module/bin/domains/net.sh` (~line 110) and `module/bin/domains/wakelock.sh`.
- **Observed:** these had unterminated single-quoted regexes that broke `vc` entirely
  (16/80 tests, `vc --api` failing). They were corrected during my review by
  BackendEngineer_5; the tree is now green + shellcheck-clean.
- **Action:** ensure the corrected files are the ones committed/packaged. Add these exact
  syntax errors as a lesson — a `sh -n`/shellcheck gate in CI would have caught them
  (they make the whole root CLI non-functional).

---

## MINOR (nice to have)

- **M5 — `frame-ancestors` in the CSP `<meta>` is ignored.** Chromium logs
  `The Content Security Policy directive 'frame-ancestors' is ignored when delivered via a
  <meta> element.` on every page. `frame-ancestors` only takes effect as an HTTP response
  header; in a `file://`/WebView top-level load it provides no protection and only adds
  console noise. Consider dropping it from the meta (or documenting it as header-only).
  Everything else in the CSP string matches the threat-model verbatim.
- **M6 — WebUI is a hash-router with no "you are here" beyond the bottom nav.** Fine for a
  small app; the active tab is highlighted (lime) — good. No change required.
- **M7 — Unreachable-route fallback.** Navigating to a caps-hidden route (`#/miui` on a
  non-Xiaomi device) silently falls back to the dashboard. Correct + fail-safe, but a brief
  toast ("HyperOS not available on this device") would remove a small "huh?" moment.

---

## What I could NOT independently exercise (explicit)
- **On-device sysfs writes / real kernel behaviour** — out of scope (no device); the
  fake-sysfs harness + green safety suite are the substitute, and they pass. The §3 safety
  clamps are verified behaviourally through that suite, not on hardware.
- **Real KernelSU/MMRL host bridge** — verified only via the mock bridge (as designed); the
  real `spawn` path is code-reviewed (M1) but not executed against a live manager.

## Positives worth calling out
- Security engineering is genuinely strong: authoritative `vc` gate, deny-by-default node
  allowlist, capability-derived clamps, guarded bypass with watchdog + polarity handling,
  fail-safe boot with crash sentinel, and a real stock-capture/panic/uninstall recovery
  path. Shell is `set -euf`, quoted, shellcheck-clean.
- Offline posture is real: no external requests, self-hosted fonts, verbatim CSP, no
  eval/innerHTML anywhere, DOM-only render helpers.
- Theme + telemetry UX (once rendering) is polished and on-spec.

**Bottom line:** one duplicate id stands between "blank brick" and "ship". Fix C1, clean
up I2/I3, confirm I4 is committed → re-run this exact review and it flips to PASS.
