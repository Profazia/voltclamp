import { h } from "./dom";

export interface SliderOpts {
  min: number;
  max: number;
  step?: number;
  value: number;
  /** Fires continuously while dragging. */
  onInput?: (value: number) => void;
  /** Fires on release / commit. */
  onChange?: (value: number) => void;
  unit?: string;
  disabled?: boolean;
  /** Custom value formatter for the readout (overrides unit). */
  format?: (value: number) => string;
  ariaLabel?: string;
}

export interface SliderHandle {
  el: HTMLElement;
  set(value: number): void;
  setRange(min: number, max: number, step?: number): void;
  setDisabled(disabled: boolean): void;
  value(): number;
}

/** Range slider with a mono numeric readout and lime fill track. */
export function Slider(o: SliderOpts): SliderHandle {
  const fmt = (v: number): string =>
    o.format ? o.format(v) : `${v}${o.unit ? ` ${o.unit}` : ""}`;

  const input = h("input", {
    class: "vc-slider__input",
    attrs: {
      type: "range",
      min: String(o.min),
      max: String(o.max),
      step: String(o.step ?? 1),
    },
    aria: o.ariaLabel ? { label: o.ariaLabel } : {},
  });
  input.value = String(o.value);
  input.disabled = Boolean(o.disabled);

  const readout = h("output", { class: "vc-slider__value vc-mono", text: fmt(o.value) });

  const paint = () => {
    const min = Number(input.min);
    const max = Number(input.max);
    const v = Number(input.value);
    const pct = max > min ? ((v - min) / (max - min)) * 100 : 0;
    input.style.setProperty("--vc-slider-fill", `${pct}%`);
    readout.textContent = fmt(v);
  };
  paint();

  input.addEventListener("input", () => {
    paint();
    o.onInput?.(Number(input.value));
  });
  input.addEventListener("change", () => {
    o.onChange?.(Number(input.value));
  });

  const el = h("div", { class: "vc-slider" }, [
    h("div", { class: "vc-slider__track" }, [input]),
    readout,
  ]);

  return {
    el,
    set(value: number) {
      input.value = String(value);
      paint();
    },
    setRange(min: number, max: number, step?: number) {
      input.min = String(min);
      input.max = String(max);
      if (step !== undefined) input.step = String(step);
      paint();
    },
    setDisabled(disabled: boolean) {
      input.disabled = disabled;
      el.classList.toggle("is-disabled", disabled);
    },
    value: () => Number(input.value),
  };
}
