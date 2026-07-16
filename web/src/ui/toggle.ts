import { h } from "./dom";

export interface ToggleOpts {
  checked: boolean;
  onChange: (value: boolean) => void;
  disabled?: boolean;
  /** Optional visible label to the left of the switch. */
  label?: string;
  id?: string;
}

export interface ToggleHandle {
  el: HTMLElement;
  set(value: boolean): void;
  setDisabled(disabled: boolean): void;
  value(): boolean;
}

/** Accessible switch (role=switch) with a native checkbox for keyboard/SR. */
export function Toggle(o: ToggleOpts): ToggleHandle {
  const id = o.id ?? `sw-${Math.random().toString(36).slice(2, 8)}`;
  const input = h("input", {
    id,
    class: "vc-switch__input",
    attrs: { type: "checkbox", role: "switch" },
    on: {
      change: () => {
        track.dataset.on = String(input.checked);
        o.onChange(input.checked);
      },
    },
  });
  input.checked = o.checked;
  input.disabled = Boolean(o.disabled);

  const track = h("span", { class: "vc-switch__track", attrs: { "aria-hidden": "true" } }, [
    h("span", { class: "vc-switch__thumb" }),
  ]);
  track.dataset.on = String(o.checked);

  const control = h("label", { class: "vc-switch", attrs: { for: id } }, [input, track]);

  const el = o.label
    ? h("div", { class: "vc-switch-row" }, [
        h("span", { class: "vc-switch-row__label", text: o.label }),
        control,
      ])
    : control;

  return {
    el,
    set(value: boolean) {
      input.checked = value;
      track.dataset.on = String(value);
    },
    setDisabled(disabled: boolean) {
      input.disabled = disabled;
      el.classList.toggle("is-disabled", disabled);
    },
    value: () => input.checked,
  };
}
