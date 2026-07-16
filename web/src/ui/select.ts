import { h, clear } from "./dom";

export interface SelectOption {
  value: string;
  label: string;
}

export interface SelectOpts {
  options: SelectOption[];
  value?: string;
  onChange: (value: string) => void;
  disabled?: boolean;
  placeholder?: string;
  ariaLabel?: string;
}

export interface SelectHandle {
  el: HTMLElement;
  set(value: string): void;
  setOptions(options: SelectOption[]): void;
  setDisabled(disabled: boolean): void;
  value(): string;
}

/** Native <select> wrapped for consistent theming (accessible by default). */
export function Select(o: SelectOpts): SelectHandle {
  const select = h("select", {
    class: "vc-select__el",
    aria: o.ariaLabel ? { label: o.ariaLabel } : {},
    on: { change: () => o.onChange(select.value) },
  });
  select.disabled = Boolean(o.disabled);

  const fill = (options: SelectOption[]) => {
    clear(select);
    if (o.placeholder) {
      const ph = h("option", {
        text: o.placeholder,
        attrs: { value: "", disabled: true },
      });
      select.appendChild(ph);
    }
    for (const opt of options) {
      select.appendChild(h("option", { text: opt.label, attrs: { value: opt.value } }));
    }
    if (o.value !== undefined) select.value = o.value;
    else if (o.placeholder) select.value = "";
  };
  fill(o.options);

  const el = h("div", { class: "vc-select" }, [
    select,
    h("span", { class: "vc-select__chevron", attrs: { "aria-hidden": "true" }, text: "▾" }),
  ]);

  return {
    el,
    set(value: string) {
      select.value = value;
    },
    setOptions(options: SelectOption[]) {
      const prev = select.value;
      fill(options);
      if (options.some((x) => x.value === prev)) select.value = prev;
    },
    setDisabled(disabled: boolean) {
      select.disabled = disabled;
      el.classList.toggle("is-disabled", disabled);
    },
    value: () => select.value,
  };
}
