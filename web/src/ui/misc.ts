import { h, icon } from "./dom";
import type { Child } from "./dom";

export type Tone = "cold" | "ok" | "warm" | "hot" | "neutral";

export interface StatOpts {
  label: string;
  value: string;
  unit?: string;
  tone?: Tone;
}

export interface StatHandle {
  el: HTMLElement;
  set(value: string, tone?: Tone): void;
}

/** Big mono numeric readout with a caption — telemetry never shifts layout. */
export function Stat(o: StatOpts): StatHandle {
  const value = h("span", { class: "vc-stat__value vc-mono", text: o.value });
  const unit = o.unit ? h("span", { class: "vc-stat__unit", text: o.unit }) : null;
  const el = h("div", { class: ["vc-stat", `vc-tone--${o.tone ?? "neutral"}`] }, [
    h("div", { class: "vc-stat__row" }, [value, unit]),
    h("span", { class: "vc-stat__label", text: o.label }),
  ]);
  return {
    el,
    set(v: string, tone?: Tone) {
      value.textContent = v;
      if (tone) {
        el.className = `vc-stat vc-tone--${tone}`;
      }
    },
  };
}

export type BannerTone = "info" | "warn" | "danger" | "success";

export interface BannerOpts {
  tone: BannerTone;
  text: string;
  icon?: string;
  action?: { label: string; onClick: () => void };
}

const BANNER_ICON: Record<BannerTone, string> = {
  info: "info",
  warn: "warn",
  danger: "warn",
  success: "check",
};

/** Inline status banner (role=status), used for warnings and notices. */
export function Banner(o: BannerOpts): HTMLElement {
  return h(
    "div",
    { class: ["vc-banner", `vc-banner--${o.tone}`], role: "status" },
    [
      icon(o.icon ?? BANNER_ICON[o.tone], "vc-banner__icon"),
      h("span", { class: "vc-banner__text", text: o.text }),
      o.action
        ? h("button", {
            class: "vc-banner__action",
            attrs: { type: "button" },
            text: o.action.label,
            on: { click: o.action.onClick },
          })
        : null,
    ],
  );
}

export interface EmptyOpts {
  title: string;
  body?: string;
  icon?: string;
  action?: Child;
}

/** Empty/placeholder state. */
export function EmptyState(o: EmptyOpts): HTMLElement {
  return h("div", { class: "vc-empty" }, [
    icon(o.icon ?? "info", "vc-empty__icon"),
    h("h3", { class: "vc-empty__title", text: o.title }),
    o.body ? h("p", { class: "vc-empty__body", text: o.body }) : null,
    o.action ?? null,
  ]);
}

/** Indeterminate loading spinner with an accessible label. */
export function Spinner(label = "Loading"): HTMLElement {
  return h("div", { class: "vc-spinner", role: "status", aria: { label } }, [
    h("span", { class: "vc-spinner__ring", attrs: { "aria-hidden": "true" } }),
  ]);
}
