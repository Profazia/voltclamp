/* ============================================================================
 * VoltClamp — SAFE DOM render helper (M11 / THREAT-MODEL §4).
 *
 * The WebView holds a root-capable bridge. There is NO innerHTML with
 * interpolated data anywhere in this codebase. Every element is built with
 * DOM APIs; all text is set via textContent (auto-escaped); every handler is
 * attached with addEventListener (never an inline on* attribute).
 *
 * FE_2 MUST render through these helpers — do not hand-write innerHTML.
 * ==========================================================================*/

export type Child = Node | string | number | false | null | undefined;

export interface HProps {
  /** class attribute (string or list of tokens). */
  class?: string | (string | false | null | undefined)[];
  /** Text content — set via textContent, auto-escaped. */
  text?: string | number;
  /** Plain attributes (values are set as strings). NEVER accepts markup. */
  attrs?: Record<string, string | number | boolean | null | undefined>;
  /** Event listeners attached with addEventListener (no inline handlers). */
  on?: Partial<Record<keyof HTMLElementEventMap, (e: Event) => void>> &
    Record<string, (e: Event) => void>;
  /** Inline style properties. */
  style?: Partial<CSSStyleDeclaration>;
  /** data-* attributes. */
  dataset?: Record<string, string>;
  /** ARIA attributes without the "aria-" prefix, e.g. { label: "Close" }. */
  aria?: Record<string, string | number | boolean>;
  /** Element id. */
  id?: string;
  /** Element title (native tooltip). */
  title?: string;
  /** role attribute. */
  role?: string;
  /** tabindex. */
  tabIndex?: number;
}

function classString(cls: HProps["class"]): string {
  if (Array.isArray(cls)) return cls.filter(Boolean).join(" ");
  return cls ?? "";
}

/** Create an element with safe props and children. THE render primitive. */
export function h<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  props?: HProps,
  children?: Child | Child[],
): HTMLElementTagNameMap[K] {
  const el = document.createElement(tag);
  if (props) {
    if (props.class !== undefined) el.className = classString(props.class);
    if (props.id !== undefined) el.id = props.id;
    if (props.title !== undefined) el.title = props.title;
    if (props.role !== undefined) el.setAttribute("role", props.role);
    if (props.tabIndex !== undefined) el.tabIndex = props.tabIndex;
    if (props.text !== undefined) el.textContent = String(props.text);
    if (props.attrs) {
      for (const [k, v] of Object.entries(props.attrs)) {
        if (v === null || v === undefined || v === false) continue;
        el.setAttribute(k, v === true ? "" : String(v));
      }
    }
    if (props.aria) {
      for (const [k, v] of Object.entries(props.aria)) {
        el.setAttribute(`aria-${k}`, String(v));
      }
    }
    if (props.dataset) {
      for (const [k, v] of Object.entries(props.dataset)) el.dataset[k] = v;
    }
    if (props.style) Object.assign(el.style, props.style);
    if (props.on) {
      for (const [evt, fn] of Object.entries(props.on)) {
        el.addEventListener(evt, fn as EventListener);
      }
    }
  }
  if (children !== undefined) appendChildren(el, children);
  return el;
}

function appendChildren(el: HTMLElement, children: Child | Child[]): void {
  const list = Array.isArray(children) ? children : [children];
  for (const c of list) {
    if (c === null || c === undefined || c === false) continue;
    if (c instanceof Node) el.appendChild(c);
    else el.appendChild(document.createTextNode(String(c)));
  }
}

/** Remove all children from an element. */
export function clear(el: HTMLElement): void {
  while (el.firstChild) el.removeChild(el.firstChild);
}

/** Append nodes/text to a parent (strings become text nodes — escaped). */
export function mount(parent: HTMLElement, ...nodes: Child[]): void {
  appendChildren(parent, nodes);
}

/** Replace all children of a parent with the given nodes. */
export function replace(parent: HTMLElement, ...nodes: Child[]): void {
  clear(parent);
  appendChildren(parent, nodes);
}

const SVG_NS = "http://www.w3.org/2000/svg";
const XLINK_NS = "http://www.w3.org/1999/xlink";

/**
 * Render an icon by referencing a <symbol> from the bundled local sprite.
 * The sprite id set is fixed at build time — no remote fetch, no user markup.
 */
export function icon(symbolId: string, cls = ""): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("class", ["vc-icon", cls].filter(Boolean).join(" "));
  svg.setAttribute("width", "24");
  svg.setAttribute("height", "24");
  svg.setAttribute("aria-hidden", "true");
  svg.setAttribute("focusable", "false");
  const use = document.createElementNS(SVG_NS, "use");
  // Only a bare fragment identifier — never a URL.
  use.setAttributeNS(XLINK_NS, "xlink:href", `#${symbolId}`);
  use.setAttribute("href", `#${symbolId}`);
  svg.appendChild(use);
  return svg;
}
