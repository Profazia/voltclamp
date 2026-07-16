import { h } from "./dom";
import type { Child } from "./dom";

export interface CardOpts {
  title?: string;
  subtitle?: string;
  /** Nodes placed in the card header, right-aligned (e.g. a toggle). */
  actions?: Child[];
  children?: Child[];
  danger?: boolean;
  muted?: boolean;
}

/** Elevated surface with an optional titled header. */
export function Card(o: CardOpts): HTMLElement {
  const header =
    o.title || o.subtitle || o.actions
      ? h("div", { class: "vc-card__header" }, [
          h("div", { class: "vc-card__titles" }, [
            o.title ? h("h3", { class: "vc-card__title", text: o.title }) : null,
            o.subtitle ? h("p", { class: "vc-card__subtitle", text: o.subtitle }) : null,
          ]),
          o.actions ? h("div", { class: "vc-card__actions" }, o.actions) : null,
        ])
      : null;

  return h(
    "section",
    { class: ["vc-card", o.danger && "vc-card--danger", o.muted && "vc-card--muted"] },
    [header, o.children ? h("div", { class: "vc-card__body" }, o.children) : null],
  );
}

export interface SectionOpts {
  label: string;
  children?: Child[];
}

/** Uppercase tracked section label + grouped content. */
export function Section(o: SectionOpts): HTMLElement {
  return h("section", { class: "vc-section" }, [
    h("h2", { class: "vc-section__label", text: o.label }),
    o.children ? h("div", { class: "vc-section__body" }, o.children) : null,
  ]);
}

export interface FieldOpts {
  label: string;
  hint?: string;
  control: HTMLElement;
  /** When true the field is greyed out (feature unsupported on this device). */
  unsupported?: boolean;
  /** Message shown when unsupported. */
  unsupportedText?: string;
}

/** Label + control row. Greys out and disables interaction when unsupported. */
export function Field(o: FieldOpts): HTMLElement {
  const row = h(
    "div",
    { class: ["vc-field", o.unsupported && "vc-field--unsupported"] },
    [
      h("div", { class: "vc-field__meta" }, [
        h("span", { class: "vc-field__label", text: o.label }),
        o.unsupported
          ? h("span", {
              class: "vc-field__hint",
              text: o.unsupportedText ?? "Not supported on this device",
            })
          : o.hint
            ? h("span", { class: "vc-field__hint", text: o.hint })
            : null,
      ]),
      h("div", { class: "vc-field__control" }, [o.control]),
    ],
  );
  if (o.unsupported) row.setAttribute("aria-disabled", "true");
  return row;
}
