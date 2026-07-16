/* ============================================================================
 * VoltClamp — reusable composite controls (FE_2)
 * Built on FE_1's UI primitives. No innerHTML/eval.
 * ==========================================================================*/
import { h, clear, mount, Slider, Field } from "../ui";
import { debounce } from "./_util";

/* ---- Discrete "bin" slider (snaps to an allowed value set) ---------------- */
export interface BinControl {
  field: HTMLElement;
  setBins(bins: number[], value: number): void;
  setDisabled(d: boolean): void;
  valueRaw(): number | null;
}

export function binControl(o: {
  label: string;
  hint?: string;
  bins: number[]; // allowed raw values, ascending
  value: number; // current raw value
  format: (raw: number) => string;
  /** index (into bins) at/above which the value is flagged aggressive (amber). */
  aggressiveFromIndex?: number;
  disabled?: boolean;
  onCommit: (raw: number) => void;
}): BinControl {
  let bins = [...o.bins].sort((a, b) => a - b);

  const nearestIndex = (raw: number): number => {
    if (!bins.length) return 0;
    let best = 0;
    let bestD = Infinity;
    for (let i = 0; i < bins.length; i++) {
      const d = Math.abs(bins[i] - raw);
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    return best;
  };

  const tag = h("span", { class: "vcp-tag vcp-tag-amber", text: "aggressive" });
  const head = h("div", { class: "vcp-slider-head" }, [tag]);
  head.style.display = "none";

  const updateReadout = (idx: number) => {
    const aggressive =
      o.aggressiveFromIndex != null && idx >= o.aggressiveFromIndex;
    head.style.display = aggressive ? "" : "none";
  };

  const slider = Slider({
    min: 0,
    max: Math.max(0, bins.length - 1),
    step: 1,
    value: nearestIndex(o.value),
    ariaLabel: o.label,
    disabled: o.disabled || bins.length < 2,
    format: (i: number) => (bins.length ? o.format(bins[Math.round(i)]) : "—"),
    onInput: (i: number) => updateReadout(Math.round(i)),
    onChange: (i: number) => {
      const raw = bins[Math.round(i)];
      if (raw != null) o.onCommit(raw);
    },
  });

  updateReadout(nearestIndex(o.value));

  const control = h("div", { class: "vcp-stack" }, [head, slider.el]);
  const field = Field({
    label: o.label,
    hint: o.hint,
    control,
    unsupported: bins.length === 0,
  });

  return {
    field,
    setBins(newBins, value) {
      bins = [...newBins].sort((a, b) => a - b);
      slider.setRange(0, Math.max(0, bins.length - 1), 1);
      const idx = nearestIndex(value);
      slider.set(idx);
      slider.setDisabled(bins.length < 2);
      updateReadout(idx);
    },
    setDisabled(d) {
      slider.setDisabled(d || bins.length < 2);
    },
    valueRaw() {
      return bins.length ? bins[Math.round(slider.value())] : null;
    },
  };
}

/* ---- Searchable, scrollable list ------------------------------------------ */
export interface SearchList<T> {
  el: HTMLElement;
  setItems(items: T[]): void;
}

export function searchList<T>(o: {
  placeholder: string;
  items: T[];
  searchText: (item: T) => string;
  row: (item: T) => HTMLElement;
  emptyText?: string;
}): SearchList<T> {
  let items = o.items;
  let query = "";

  const listEl = h("div", { class: "vcp-list", attrs: { role: "list" } });
  const input = h("input", {
    class: "vcp-search",
    attrs: {
      type: "search",
      placeholder: o.placeholder,
      "aria-label": o.placeholder,
      autocomplete: "off",
      autocapitalize: "none",
      spellcheck: "false",
    },
  }) as HTMLInputElement;

  const render = () => {
    clear(listEl);
    const q = query.trim().toLowerCase();
    const filtered = q
      ? items.filter((it) => o.searchText(it).toLowerCase().includes(q))
      : items;
    if (!filtered.length) {
      mount(
        listEl,
        h("div", { class: "vcp-empty" }, [
          h("p", {
            class: "vcp-empty-sub",
            text: q
              ? `No matches for “${query.trim()}”.`
              : o.emptyText || "Nothing to show.",
          }),
        ]),
      );
      return;
    }
    mount(listEl, ...filtered.map((it) => o.row(it)));
  };

  const onInput = debounce(() => {
    query = input.value;
    render();
  }, 120);
  input.addEventListener("input", onInput);

  render();
  const el = h("div", { class: "vcp-stack" }, [input, listEl]);

  return {
    el,
    setItems(next) {
      items = next;
      render();
    },
  };
}
