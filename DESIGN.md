# DESIGN.md — visual direction for the WebUI control panel

**Intent:** a serious, dark, dense-but-legible power-tool console. This is a root-level
system utility, not a consumer lifestyle app — the vibe is "cockpit / diagnostics panel,"
confident and precise, never cutesy. Think dark SaaS dashboard crossed with a hardware
monitor. Primary target device: **desktop/large-screen 1280×800** (a control panel), but it
MUST reflow cleanly to phone width since it renders inside the on-device WebUI.

Final brand name + accent palette are the Designer's call — this file defines the SYSTEM and
the semantic token vocabulary. WS4 sets concrete values in the WebUI's main stylesheet
(`webroot/css/tokens.css`) as CSS custom properties, and reaches for them by semantic name;
raw hex/px literals are allowed only where a token genuinely can't reach (an SVG fill, a
one-off gradient stop).

## Semantic tokens (define in webroot/css/tokens.css)
Color (dark-first):
- `--bg` app background (near-black, e.g. #0B0E13-ish — Designer confirms exact)
- `--surface` / `--surface-2` raised card / nested panel
- `--border` hairline dividers
- `--text` primary / `--text-muted` secondary / `--text-faint` labels
- `--primary` brand accent (interactive, active states) + `--primary-contrast`
- `--success` (safe/applied), `--warning` (caution), `--danger` (Extreme / destructive)
- `--track` / `--fill` for gauges, sliders, freq bars

Type:
- `--font-sans` UI, `--font-mono` for values/freqs/paths (monospace = "this is telemetry")
- scale: `--fs-xs .75rem` `--fs-sm .875` `--fs-base 1` `--fs-lg 1.25` `--fs-xl 1.75`

Space/shape:
- 4px base spacing scale `--s-1..--s-8`; radius `--r-sm 6px` `--r-md 10px` `--r-lg 14px`

## Component vocabulary (WS4 builds these classes)
- Domain **panels** (cards): CPU, GPU, Charging, Thermal, Doze, Wakelock, Network, Screen, Bloat.
- **Profile switcher** header: Balanced / Battery / Extreme (segmented), + Scheduled toggle.
- Value rows: label (muted) + monospace current value + control (slider/select/toggle).
- **Extreme gate**: any Extreme control is behind a red-bordered confirmation modal that
  states the liability disclaimer verbatim (see CONTRACT §9.8) and requires an explicit toggle.
- Live status uses `--success`/`--warning`/`--danger` dots; unavailable-on-device nodes render
  disabled + "not supported on this device" (from code 44), never a broken control.

## Tone rules
- Every destructive/hardware write is visually louder than a safe toggle.
- No emoji in the control surface. Icons: simple line icons only.
- Dark mode is the default and primary; a light variant is optional, not required for v1.
