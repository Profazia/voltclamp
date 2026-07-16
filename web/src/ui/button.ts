import { h, icon } from "./dom";

export type ButtonVariant = "primary" | "ghost" | "danger" | "amber" | "subtle";

export interface ButtonOpts {
  label: string;
  variant?: ButtonVariant;
  onClick?: (e: Event) => void;
  disabled?: boolean;
  /** Sprite symbol id rendered before the label. */
  icon?: string;
  type?: "button" | "submit";
  /** Stretch to full width. */
  full?: boolean;
  /** Accessible label override (defaults to `label`). */
  ariaLabel?: string;
}

/** Themed button. Feedback + focus states come from styles.css. */
export function Button(o: ButtonOpts): HTMLButtonElement {
  const btn = h(
    "button",
    {
      class: [
        "vc-btn",
        `vc-btn--${o.variant ?? "primary"}`,
        o.full && "vc-btn--full",
      ],
      attrs: { type: o.type ?? "button" },
      aria: { label: o.ariaLabel ?? o.label },
      on: o.onClick ? { click: o.onClick } : undefined,
    },
    [o.icon ? icon(o.icon, "vc-btn__icon") : null, h("span", { text: o.label })],
  );
  btn.disabled = Boolean(o.disabled);
  return btn;
}
