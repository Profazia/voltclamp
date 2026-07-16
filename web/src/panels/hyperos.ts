/* ============================================================================
 * VoltClamp — MIUI / HyperOS panel (FE_2)
 * Bounded HyperOS tweaks exposed as LABELED selectors (never raw ints).
 * Shown only when MIUI/HyperOS is detected via caps. Each control caps/available
 * gated; thermal_profile 0 is the safe stock default (§3.3 — no "disable all").
 * These are `settings put global` writes; some reset on reboot (noted in UI).
 * ==========================================================================*/
import "./panels.css";
import { registerPanel } from "../registry";
import { h, clear, mount, Card, Select, Field, Banner } from "../ui";
import { caps } from "../caps";
import { vcGet, vcSet } from "../vc";
import type { MiuiEnumKey, MiuiGet } from "../types";
import { apply, statusLine, unsupportedBanner, errMessage, Disposers } from "./_util";

const LABELS: Record<string, Record<number, string>> = {
  "miui.thermal_profile": { 0: "Default (stock)", 1: "Performance", 2: "Balanced", 3: "Power Save" },
  "miui.speed_mode": { 0: "Off", 1: "High-FPS / Performance" },
  "miui.power_5g_save": { 0: "Off", 1: "On (5G power saving)" },
};
/** Selecting a non-zero value on these relaxes throttling / raises aggression. */
const AGGRESSIVE_NONZERO = new Set(["miui.thermal_profile", "miui.speed_mode"]);

registerPanel({
  id: "miui",
  title: "HyperOS",
  icon: "sparkle",
  order: 6,
  available: (c) => Boolean(c?.miui?.supported),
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

      if (!c || !c.miui?.supported) {
        mount(
          container,
          h("div", { class: "vcp-empty" }, [
            h("p", { class: "vcp-empty-title", text: "MIUI / HyperOS not detected" }),
            h("p", {
              class: "vcp-empty-sub",
              text: "These vendor tweaks are only available on Xiaomi MIUI / HyperOS devices.",
            }),
          ]),
        );
        return;
      }

      let g: MiuiGet | null = null;
      try {
        g = await vcGet("miui");
      } catch (e) {
        mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
      }

      const children: Node[] = [
        Banner({
          tone: "info",
          text: "Vendor power tweaks applied via system settings. Some (e.g. High-FPS mode) are reset by HyperOS on reboot.",
        }),
      ];

      children.push(
        tweakField({
          key: "miui.thermal_profile",
          label: "Thermal profile",
          hint: "Relaxes vendor thermal throttling. Default (0) is the safe stock behaviour; higher profiles run hotter.",
          tweak: g?.thermal_profile,
          gated: !caps.isSupported("miui.thermalProfile"),
          status,
        }),
      );
      children.push(
        tweakField({
          key: "miui.speed_mode",
          label: "Speed mode",
          hint: "Unlocks high-FPS / performance behaviour. Resets on reboot.",
          tweak: g?.speed_mode,
          status,
        }),
      );
      children.push(
        tweakField({
          key: "miui.power_5g_save",
          label: "5G power saving",
          hint: "Reduces 5G radio power draw.",
          tweak: g?.power_5g_save,
          status,
        }),
      );

      mount(container, Card({ title: "HyperOS tweaks", children }));
    })().catch((e) => {
      clear(container);
      mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
    });

    return () => disposers.dispose();
  },
});

function tweakField(o: {
  key: string;
  label: string;
  hint: string;
  tweak?: MiuiEnumKey;
  gated?: boolean;
  status: ReturnType<typeof statusLine>;
}): HTMLElement {
  const unavailable = o.gated || !o.tweak || !o.tweak.available || !o.tweak.supported?.length;
  if (unavailable) {
    return Field({
      label: o.label,
      hint: o.hint,
      control: unsupportedBanner(o.label),
      unsupported: true,
    });
  }
  const tweak = o.tweak as MiuiEnumKey;
  const labelMap = LABELS[o.key] ?? {};
  const options = tweak.supported.map((n) => ({
    value: String(n),
    label: labelMap[n] ?? String(n),
  }));
  const current = tweak.value != null ? String(tweak.value) : options[0].value;

  const aggTag = h("span", { class: "vcp-tag vcp-tag-amber", text: "aggressive" });
  const showAgg = (v: string) => {
    aggTag.style.display = AGGRESSIVE_NONZERO.has(o.key) && v !== "0" ? "" : "none";
  };
  const sel = Select({
    options,
    value: current,
    onChange: (v) => {
      showAgg(v);
      void apply(o.status, () => vcSet(o.key, v), `${o.label} updated`);
    },
  });
  showAgg(current);
  return Field({
    label: o.label,
    hint: o.hint,
    control: h("div", { class: "vcp-stack" }, [aggTag, sel.el]),
  });
}
