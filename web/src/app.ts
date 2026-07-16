/* ============================================================================
 * VoltClamp — app shell: header, tab navigation, panel mounting, PANIC button,
 * navigation lock (M10), and the toast host. Panels/dashboard are provided by
 * FE_2 and registered through registry.ts; the shell reads getPanels().
 * ==========================================================================*/

import { h, clear, icon } from "./ui/dom";
import { Banner, Spinner } from "./ui/misc";
import { confirmDialog } from "./ui/modal";
import { caps } from "./caps";
import { getHostKind } from "./bridge";
import { Store } from "./store";
import { getPanels, getPanel } from "./registry";
import type { AppState, PanelContext, PanelDef } from "./registry";
import { vcPanicReset, VcError } from "./vc";

const HOST_LABEL: Record<string, string> = {
  kernelsu: "KernelSU",
  mmrl: "MMRL / WebUI-X",
  apatch: "APatch",
  mock: "Preview (mock)",
};

export class App {
  private store: Store<AppState>;
  private mountEl!: HTMLElement;
  private navEl!: HTMLElement;
  private cleanup: (() => void) | null = null;
  private ctx: PanelContext;
  private visiblePanels: PanelDef[] = [];

  constructor(private root: HTMLElement) {
    this.store = new Store<AppState>({
      activeTab: "",
      capsReady: false,
      hostKind: getHostKind(),
      contractOk: false,
    });
    this.ctx = {
      caps,
      store: this.store,
      toast: (msg, tone) => this.toast(msg, tone),
    };
  }

  /** Boot: render loading, wait for caps, build the shell, route. */
  async boot(): Promise<void> {
    this.lockNavigation();
    this.renderBoot();
    await caps.ready;

    this.store.patch({
      capsReady: caps.isReady(),
      contractOk: caps.contractOk(),
      hostKind: getHostKind(),
    });

    this.renderShell();
    this.buildNav();

    window.addEventListener("hashchange", () => this.routeFromHash());
    this.routeFromHash();
  }

  /* ---- Boot / loading screen ------------------------------------------- */
  private renderBoot(): void {
    clear(this.root);
    this.root.appendChild(
      h("div", { class: "vc-boot" }, [
        h("div", { class: "vc-boot__mark" }, [icon("bolt")]),
        h("div", {}, [
          h("h1", { class: "vc-panel-title", text: "VoltClamp" }),
          h("p", { class: "vc-panel-lead", text: "Probing device capabilities…" }),
        ]),
        Spinner("Loading capabilities"),
      ]),
    );
  }

  /* ---- Shell scaffold --------------------------------------------------- */
  private renderShell(): void {
    clear(this.root);
    const host = this.store.get().hostKind;

    const panic = h(
      "button",
      {
        class: "vc-panic",
        attrs: { type: "button" },
        aria: { label: "Panic reset — restore stock defaults" },
        title: "Panic reset — restore captured stock defaults",
        on: { click: () => void this.onPanic() },
      },
      [icon("panic"), h("span", { class: "vc-panic__label", text: "Panic" })],
    );

    const hostChip = h(
      "span",
      { class: "vc-host-chip", dataset: { mock: String(host === "mock") } },
      [
        h("span", { class: "vc-host-chip__dot", attrs: { "aria-hidden": "true" } }),
        h("span", { text: HOST_LABEL[host] ?? host }),
      ],
    );

    const header = h("header", { class: "vc-header" }, [
      h("div", { class: "vc-brand" }, [
        h("div", { class: "vc-brand__mark" }, [icon("bolt")]),
        h("div", { class: "vc-brand__text" }, [
          h("span", { class: "vc-brand__name", text: "VoltClamp" }),
          h("span", { class: "vc-brand__sub", text: "power control" }),
        ]),
      ]),
      h("div", { class: "vc-header__spacer" }),
      hostChip,
      panic,
    ]);

    this.mountEl = h("main", { class: "vc-main", id: "vc-view" });
    this.navEl = h("nav", { class: "vc-nav", aria: { label: "Feature groups" } });

    const app = h("div", { class: "vc-app" }, [header, this.mountEl, this.navEl]);
    this.root.appendChild(app);

    // Surface a loud, non-blocking warning if the contract drifted (S4).
    const err = caps.error();
    if (err && err.code === "contract_mismatch") {
      this.mountEl.appendChild(
        Banner({
          tone: "warn",
          text: `Shell version mismatch (${err.message}). Controls are disabled until versions align.`,
        }),
      );
    } else if (!caps.isReady()) {
      this.mountEl.appendChild(
        Banner({
          tone: "danger",
          text: err
            ? `Could not reach the vc backend: ${err.message}`
            : "Could not load device capabilities.",
        }),
      );
    }
  }

  /* ---- Navigation ------------------------------------------------------- */
  private buildNav(): void {
    const c = caps.get();
    this.visiblePanels = getPanels().filter((p) => {
      if (!p.available) return true;
      // Fail-safe: predicated panels are hidden when caps failed to load.
      return c ? safe(() => p.available!(c)) : false;
    });

    clear(this.navEl);
    for (const panel of this.visiblePanels) {
      const item = h(
        "button",
        {
          class: "vc-nav__item",
          attrs: { type: "button" },
          dataset: { id: panel.id },
          aria: { label: panel.title },
          on: { click: () => this.navigate(panel.id) },
        },
        [
          panel.icon ? icon(panel.icon) : icon("gauge"),
          h("span", { class: "vc-nav__label", text: panel.title }),
        ],
      );
      this.navEl.appendChild(item);
    }
  }

  private routeFromHash(): void {
    const id = location.hash.replace(/^#\/?/, "");
    const target =
      this.visiblePanels.find((p) => p.id === id) ?? this.visiblePanels[0];
    if (target) this.activate(target.id);
    else this.renderNoPanels();
  }

  private navigate(id: string): void {
    if (location.hash === `#/${id}`) this.activate(id);
    else location.hash = `#/${id}`;
  }

  private activate(id: string): void {
    const panel = getPanel(id);
    if (!panel) return;

    // Tear down the previous panel.
    if (this.cleanup) {
      safe(this.cleanup);
      this.cleanup = null;
    }
    this.store.patch({ activeTab: id });

    // Highlight nav.
    for (const item of Array.from(this.navEl.children) as HTMLElement[]) {
      item.setAttribute("aria-current", String(item.dataset.id === id));
    }

    clear(this.mountEl);
    const view = h("section", { class: "vc-view", aria: { label: panel.title } });
    this.mountEl.appendChild(view);

    try {
      const teardown = panel.mount(view, this.ctx);
      if (typeof teardown === "function") this.cleanup = teardown;
    } catch (err) {
      view.appendChild(
        Banner({ tone: "danger", text: `Panel "${panel.title}" failed to render: ${String(err)}` }),
      );
    }

    // Move focus to the view for screen-reader users on route change.
    this.mountEl.scrollTo({ top: 0 });
  }

  private renderNoPanels(): void {
    clear(this.mountEl);
    this.mountEl.appendChild(
      Banner({ tone: "info", text: "No feature panels are registered." }),
    );
  }

  /* ---- Panic reset ------------------------------------------------------ */
  private async onPanic(): Promise<void> {
    const ok = await confirmDialog({
      title: "Panic reset?",
      body:
        "This restores ALL managed nodes to captured stock defaults: re-enables thermal throttling and charging, brings CPUs back online, clears any charge bypass, and disables auto-apply. This is safe and reversible, but it discards your current live tuning.",
      confirmLabel: "Restore stock defaults",
      cancelLabel: "Cancel",
      danger: true,
    });
    if (!ok) return;
    try {
      await vcPanicReset();
      this.toast("Stock defaults restored. Reloading…", "success");
      await caps.reload();
      this.store.patch({ capsReady: caps.isReady(), contractOk: caps.contractOk() });
      this.buildNav();
      this.routeFromHash();
    } catch (err) {
      const msg = err instanceof VcError ? err.message : String(err);
      this.toast(`Panic reset failed: ${msg}`, "danger");
    }
  }

  /* ---- Toast ------------------------------------------------------------ */
  private toastHost(): HTMLElement {
    let host = document.getElementById("vc-toast-host");
    if (!host) {
      host = h("div", {
        id: "vc-toast-host",
        aria: { live: "polite" },
        role: "status",
        style: {
          position: "fixed",
          left: "50%",
          transform: "translateX(-50%)",
          bottom: "calc(96px + env(safe-area-inset-bottom, 0px))",
          zIndex: "120",
          display: "flex",
          flexDirection: "column",
          gap: "8px",
          width: "min(92vw, 420px)",
          pointerEvents: "none",
        },
      });
      document.body.appendChild(host);
    }
    return host;
  }

  private toast(message: string, tone: "info" | "success" | "warn" | "danger" = "info"): void {
    // Prefer the native host toast when available; always mirror in-app.
    try {
      const b = (globalThis as { ksu?: { toast?: (m: string) => void } }).ksu;
      if (tone !== "danger") b?.toast?.(message);
    } catch {
      /* ignore */
    }
    const host = this.toastHost();
    const el = Banner({ tone, text: message });
    el.style.pointerEvents = "auto";
    el.style.boxShadow = "var(--vc-shadow-2)";
    host.appendChild(el);
    window.setTimeout(() => {
      el.style.transition = "opacity 200ms ease, transform 200ms ease";
      el.style.opacity = "0";
      el.style.transform = "translateY(6px)";
      window.setTimeout(() => el.remove(), 220);
    }, 3600);
  }

  /* ---- Navigation lock (M10 / B5) --------------------------------------- */
  private lockNavigation(): void {
    // Block popups / external window opening.
    try {
      Object.defineProperty(window, "open", {
        configurable: true,
        value: () => null,
      });
    } catch {
      /* ignore if not configurable */
    }
    // Prevent navigation away from the local webroot via anchors.
    document.addEventListener(
      "click",
      (e) => {
        const a = (e.target as HTMLElement | null)?.closest?.("a");
        if (!a) return;
        const href = a.getAttribute("href") ?? "";
        if (href && !href.startsWith("#")) {
          e.preventDefault();
          e.stopPropagation();
        }
      },
      true,
    );
    // Block drag-drop of URLs into the WebView.
    for (const evt of ["dragover", "drop"] as const) {
      window.addEventListener(evt, (e) => e.preventDefault(), false);
    }
  }
}

/** Run a callback, swallowing (and logging) any error. */
function safe<T>(fn: () => T): T | undefined {
  try {
    return fn();
  } catch (err) {
    console.error("[app]", err);
    return undefined;
  }
}
