/* ============================================================================
 * VoltClamp — Screen panel (FE_2)
 * Refresh rate, resolution (from supported modes), brightness — all caps-gated.
 * No hardcoded modes; options + current values come from vc get screen.
 * ==========================================================================*/
import "./panels.css";
import { registerPanel } from "../registry";
import { h, clear, mount, Card, Select, Slider, Field } from "../ui";
import { caps } from "../caps";
import { vcGet, vcSet } from "../vc";
import type { ScreenGet } from "../types";
import { apply, statusLine, unsupportedBanner, errMessage, Disposers } from "./_util";
import { binControl } from "./_controls";

registerPanel({
  id: "screen",
  title: "Screen",
  icon: "screen",
  order: 4,
  mount(root: HTMLElement) {
    const disposers = new Disposers();
    clear(root);
    const status = statusLine();
    const container = h("div", { class: "vcp-stack" });
    mount(root, container, status.el);

    (async () => {
      await caps.ready;
      const c = caps.get();
      clear(container);
      if (!c) {
        mount(container, unsupportedBanner("Device capabilities"));
        return;
      }
      if (!c.screen.supported) {
        mount(container, unsupportedBanner("Display control"));
        return;
      }

      let g: ScreenGet | null = null;
      try {
        g = await vcGet("screen");
      } catch (e) {
        mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
      }

      const children: Node[] = [];

      /* Refresh rate */
      const refreshModes = g?.refresh.supported?.length ? g.refresh.supported : c.screen.refresh.modes;
      if (caps.isSupported("screen.refresh") && refreshModes.length) {
        const modes = [...refreshModes].sort((a, b) => a - b);
        const cur = g?.refresh.value ?? modes[modes.length - 1];
        const ctl = binControl({
          label: "Refresh rate",
          hint: "Higher refresh feels smoother but uses more power.",
          bins: modes,
          value: cur,
          aggressiveFromIndex: modes.length - 1,
          format: (hz) => `${hz} Hz`,
          onCommit: (hz) => void apply(status, () => vcSet("screen.refresh", String(hz)), `Refresh → ${hz} Hz`),
        });
        children.push(ctl.field);
      } else {
        children.push(unsupportedBanner("Refresh rate"));
      }

      /* Resolution */
      const resModes = g?.resolution.supported?.length ? g.resolution.supported : [];
      if (caps.isSupported("screen.resolution") && resModes.length) {
        const cur = g?.resolution.value && resModes.includes(g.resolution.value) ? g.resolution.value : resModes[0];
        const sel = Select({
          options: resModes.map((m) => ({ value: m, label: prettyRes(m) })),
          value: cur,
          ariaLabel: "Resolution",
          onChange: (v) => void apply(status, () => vcSet("screen.resolution", v), `Resolution → ${v}`),
        });
        children.push(
          Field({ label: "Resolution", hint: "Lower resolution reduces GPU load and battery use.", control: sel.el }),
        );
      }

      /* Brightness */
      if (caps.isSupported("screen.brightness") && g?.brightness.available) {
        const min = g.brightness.min;
        const max = g.brightness.max;
        const cur = g.brightness.value ?? Math.round((min + max) / 2);
        const slider = Slider({
          min,
          max,
          step: Math.max(1, Math.round((max - min) / 100)),
          value: Math.min(max, Math.max(min, cur)),
          ariaLabel: "Brightness",
          format: (v) => brightnessLabel(Math.round(v), min, max),
          onChange: (v) =>
            void apply(status, () => vcSet("screen.brightness", String(Math.round(v))), "Brightness applied"),
        });
        children.push(
          Field({ label: "Brightness", hint: "Manual override of the panel backlight level.", control: slider.el }),
        );
      }

      if (!children.length) children.push(unsupportedBanner("Display tuning"));
      mount(container, Card({ title: "Display", children }));
    })().catch((e) => {
      clear(container);
      mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
    });

    return () => disposers.dispose();
  },
});

function prettyRes(wxh: string): string {
  const m = /^(\d+)x(\d+)$/.exec(wxh);
  if (!m) return wxh;
  const short = Math.min(Number(m[1]), Number(m[2]));
  const tag = short >= 1400 ? "QHD" : short >= 1000 ? "FHD" : short >= 700 ? "HD" : "";
  return tag ? `${wxh}  ·  ${tag}` : wxh;
}
function brightnessLabel(v: number, min: number, max: number): string {
  const pct = max > min ? Math.round(((v - min) / (max - min)) * 100) : 0;
  return `${v}  ·  ${pct}%`;
}
