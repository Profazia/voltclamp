/* ============================================================================
 * VoltClamp — panel registry (the shell ↔ panels mount seam).
 *
 * FE_2's feature panels + dashboard self-register at module load by calling
 * registerPanel({...}). The shell (app.ts) reads getPanels(), builds the tab
 * nav, and mounts the active panel into its container, calling the returned
 * cleanup on leave.
 * ==========================================================================*/

import type { CapsService } from "./caps";
import type { Store } from "./store";
import type { Caps } from "./types";

/** Global shell state shared with panels (panels may ignore it). */
export interface AppState {
  /** id of the currently active panel/tab. */
  activeTab: string;
  /** Whether caps have finished loading. */
  capsReady: boolean;
  /** Detected host kind (kernelsu | mmrl | apatch | mock). */
  hostKind: string;
  /** Whether the shell↔vc contract version matches (S4). */
  contractOk: boolean;
}

/** Context handed to every panel's mount(). */
export interface PanelContext {
  caps: CapsService;
  store: Store<AppState>;
  /** Show a transient toast (host toast when available, in-app otherwise). */
  toast(message: string, tone?: "info" | "success" | "warn" | "danger"): void;
}

export type PanelKind = "feature" | "dashboard";

export interface PanelDef {
  /** Stable kebab id; used as the hash route (#/<id>) and tab key. */
  id: string;
  /** Tab label. */
  title: string;
  /** Sprite symbol id in public/icons.svg (optional). */
  icon?: string;
  /** "dashboard" is pinned first; default "feature". */
  kind?: PanelKind;
  /** Sort order within its kind (ascending). */
  order?: number;
  /**
   * Optional visibility predicate evaluated by the shell AFTER caps.ready and
   * BEFORE the nav is built. Return false to hide the tab entirely on devices
   * that lack the feature (e.g. `(c) => c.miui.supported`). When caps failed
   * to load, predicated panels are hidden (fail-safe). Omit to always show.
   */
  available?: (caps: Caps) => boolean;
  /**
   * Render the panel into `el`. Return an optional cleanup callback invoked
   * when the panel is unmounted (tab switch / teardown).
   */
  mount(el: HTMLElement, ctx: PanelContext): void | (() => void);
}

const panels: PanelDef[] = [];
const ids = new Set<string>();

/** Register a panel with the shell. Duplicate ids replace the prior def. */
export function registerPanel(def: PanelDef): void {
  if (!def || !def.id || typeof def.mount !== "function") {
    throw new Error("registerPanel: def requires { id, mount }");
  }
  if (ids.has(def.id)) {
    const i = panels.findIndex((p) => p.id === def.id);
    if (i >= 0) panels[i] = def;
    return;
  }
  ids.add(def.id);
  panels.push(def);
}

/** All registered panels, sorted: dashboard first, then by order, then title. */
export function getPanels(): PanelDef[] {
  const rank = (p: PanelDef) => (p.kind === "dashboard" ? 0 : 1);
  return [...panels].sort((a, b) => {
    if (rank(a) !== rank(b)) return rank(a) - rank(b);
    const oa = a.order ?? 100;
    const ob = b.order ?? 100;
    if (oa !== ob) return oa - ob;
    return a.title.localeCompare(b.title);
  });
}

/** Find a panel by id. */
export function getPanel(id: string): PanelDef | undefined {
  return panels.find((p) => p.id === id);
}
