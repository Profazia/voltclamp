/* ============================================================================
 * VoltClamp — Network + Doze panel (FE_2)
 * Doze on/off + per-app network restrict/allow. caps-gated. Package list via
 * listPackages(); current restrictions from vc get net.
 * ==========================================================================*/
import "./panels.css";
import { registerPanel } from "../registry";
import { h, clear, mount, Card, Toggle, Field, Select } from "../ui";
import { caps } from "../caps";
import { vcGet, vcNet, vcDoze, listPackages } from "../vc";
import type { NetGet } from "../types";
import { apply, statusLine, unsupportedBanner, errMessage, Disposers } from "./_util";
import { searchList } from "./_controls";

registerPanel({
  id: "network",
  title: "Network",
  icon: "network",
  order: 5,
  mount(root: HTMLElement) {
    const disposers = new Disposers();
    clear(root);
    const status = statusLine();
    const container = h("div", { class: "vcp-stack" });
    mount(root, container, status.el);

    (async () => {
      await caps.ready;
      const c = caps.get();
      clear(container);
      if (!c) {
        mount(container, unsupportedBanner("Device capabilities"));
        return;
      }
      if (!c.net.supported) {
        mount(container, unsupportedBanner("Network control"));
        return;
      }

      let g: NetGet | null = null;
      try {
        g = await vcGet("net");
      } catch (e) {
        mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
      }

      /* ---------- Doze ---------- */
      if (caps.isSupported("net.doze") && c.net.doze && g?.doze && g.doze !== "unknown") {
        const toggle = Toggle({
          checked: g.doze === "on",
          label: "Force Doze",
          onChange: (v) => void apply(status, () => vcDoze(v ? "on" : "off"), `Doze ${v ? "forced on" : "off"}`),
        });
        mount(
          container,
          Card({
            title: "Doze",
            children: [
              Field({
                label: "Force idle (Doze)",
                hint: "Aggressively suspends background app activity to save power when idle.",
                control: toggle.el,
              }),
            ],
          }),
        );
      } else {
        mount(container, Card({ title: "Doze", children: [unsupportedBanner("Doze control")] }));
      }

      /* ---------- Per-app network restrict ---------- */
      if (!caps.isSupported("net.restrict")) {
        mount(container, Card({ title: "App network access", children: [unsupportedBanner("Per-app network restriction")] }));
        return;
      }

      const restricted = new Set(g?.restricted ?? []);
      const listHost = h("div", { class: "vcp-stack" });

      const typeSelect = Select({
        options: [
          { value: "user", label: "User apps" },
          { value: "all", label: "All apps" },
          { value: "system", label: "System apps" },
        ],
        value: "user",
        onChange: (v) => void loadPackages(v as "user" | "system" | "all"),
      });

      const rowFor = (pkg: string): HTMLElement => {
        const toggle = Toggle({
          checked: restricted.has(pkg),
          onChange: (v) => {
            void (async () => {
              const ok = await apply(
                status,
                () => vcNet(v ? "restrict" : "allow", pkg),
                `${pkg} network ${v ? "restricted" : "allowed"}`,
              );
              if (ok) {
                if (v) restricted.add(pkg);
                else restricted.delete(pkg);
              } else {
                toggle.set(!v);
              }
            })();
          },
        });
        return h("div", { class: "vcp-item", attrs: { role: "listitem" } }, [
          h("div", { class: "vcp-item-main" }, [
            h("span", { class: "vcp-item-name", text: pkg }),
            restricted.has(pkg)
              ? h("span", { class: "vcp-item-sub", text: "no background data" })
              : null,
          ]),
          h("div", { class: "vcp-item-actions" }, [toggle.el]),
        ]);
      };

      async function loadPackages(type: "user" | "system" | "all") {
        clear(listHost);
        mount(listHost, h("div", { class: "vcp-drain-loading vc-mono", text: "Loading packages…" }));
        try {
          const pkgs = (await listPackages(type)).slice().sort();
          clear(listHost);
          const list = searchList<string>({
            placeholder: "Search apps…",
            items: pkgs,
            searchText: (p) => p,
            row: rowFor,
            emptyText: "No packages found.",
          });
          mount(listHost, list.el);
        } catch (e) {
          clear(listHost);
          mount(listHost, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
        }
      }

      mount(
        container,
        Card({
          title: "App network access",
          children: [
            Field({ label: "Show", control: typeSelect.el }),
            h("p", {
              class: "vcp-hint",
              text: "Restrict an app to block its background (and metered) network access.",
            }),
            listHost,
          ],
        }),
      );
      await loadPackages("user");
    })().catch((e) => {
      clear(container);
      mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
    });

    return () => disposers.dispose();
  },
});
