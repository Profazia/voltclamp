/* ============================================================================
 * VoltClamp — Apps (freeze / hibernate) + Wakelocks panel (FE_2)
 * Installed-app list via listPackages(); freeze/unfreeze/hibernate via vcApp.
 * Wakelock block/unblock from the detected list (getWakelocks + vcWakelock).
 * ==========================================================================*/
import "./panels.css";
import { registerPanel } from "../registry";
import { h, clear, mount, Card, Select, Button, Toggle } from "../ui";
import { caps } from "../caps";
import { listPackages, vcApp, getWakelocks, vcWakelock } from "../vc";
import type { WakelockEntry } from "../types";
import { apply, statusLine, unsupportedBanner, errMessage, Disposers } from "./_util";
import { searchList } from "./_controls";

const APP_ACTIONS: { value: "freeze" | "unfreeze" | "hibernate"; label: string }[] = [
  { value: "freeze", label: "Freeze" },
  { value: "unfreeze", label: "Unfreeze" },
  { value: "hibernate", label: "Hibernate" },
];

registerPanel({
  id: "apps",
  title: "Apps",
  icon: "apps",
  order: 3,
  mount(root: HTMLElement) {
    const disposers = new Disposers();
    clear(root);
    const status = statusLine();
    const container = h("div", { class: "vcp-stack" });
    mount(root, container, status.el);

    const appsCard = h("div");
    const wakeCard = h("div");

    (async () => {
      await caps.ready;
      clear(container);
      mount(container, appsCard, wakeCard);
      await buildApps();
      await buildWakelocks();
    })().catch((e) => {
      clear(container);
      mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
    });

    /* -------------------- Apps -------------------- */
    async function buildApps() {
      const listHost = h("div", { class: "vcp-stack" });
      const typeSelect = Select({
        options: [
          { value: "user", label: "User apps" },
          { value: "all", label: "All apps" },
          { value: "system", label: "System apps" },
        ],
        value: "user",
        onChange: (v) => void loadApps(v as "user" | "system" | "all"),
      });

      const rowFor = (pkg: string): HTMLElement => {
        const action = Select({
          options: APP_ACTIONS.map((a) => ({ value: a.value, label: a.label })),
          value: "freeze",
          onChange: () => {},
        });
        const go = Button({
          label: "Apply",
          variant: "subtle",
          onClick: () => {
            const act = action.value() as "freeze" | "unfreeze" | "hibernate";
            void apply(status, () => vcApp(act, pkg), `${pkg}: ${act}`);
          },
        });
        return h("div", { class: "vcp-item", attrs: { role: "listitem" } }, [
          h("div", { class: "vcp-item-main" }, [h("span", { class: "vcp-item-name", text: pkg })]),
          h("div", { class: "vcp-item-actions" }, [action.el, go]),
        ]);
      };

      async function loadApps(type: "user" | "system" | "all") {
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
        appsCard,
        Card({
          title: "App freeze & hibernate",
          children: [
            h("p", {
              class: "vcp-hint",
              text: "Freeze suspends an app so it can't run or wake the device; hibernate also force-stops and trims its state.",
            }),
            h("div", { class: "vcp-row" }, [typeSelect.el]),
            listHost,
          ],
        }),
      );
      await loadApps("user");
    }

    /* -------------------- Wakelocks -------------------- */
    async function buildWakelocks() {
      if (!caps.isSupported("wakelock")) {
        mount(wakeCard, Card({ title: "Wakelocks", children: [unsupportedBanner("Wakelock control")] }));
        return;
      }
      const listHost = h("div", { class: "vcp-stack" });
      mount(
        wakeCard,
        Card({
          title: "Wakelocks",
          actions: [Button({ label: "Refresh", variant: "subtle", icon: "refresh", onClick: () => void load() })],
          children: [
            h("p", {
              class: "vcp-hint",
              text: "Block a kernel wakelock to stop it from keeping the device awake. Active locks are shown in real time.",
            }),
            listHost,
          ],
        }),
      );

      const rowFor = (w: WakelockEntry): HTMLElement => {
        const toggle = Toggle({
          checked: w.blocked,
          onChange: (v) => {
            void (async () => {
              const ok = await apply(
                status,
                () => vcWakelock(v ? "block" : "unblock", w.name),
                `${w.name} ${v ? "blocked" : "unblocked"}`,
              );
              if (ok) w.blocked = v;
              else toggle.set(!v);
            })();
          },
        });
        const badges: Node[] = [];
        if (w.active) badges.push(h("span", { class: "vcp-tag vcp-tag-info", text: "active" }));
        if (w.blocked) badges.push(h("span", { class: "vcp-tag vcp-tag-danger", text: "blocked" }));
        return h("div", { class: "vcp-item", attrs: { role: "listitem" } }, [
          h("div", { class: "vcp-item-main" }, [
            h("span", { class: "vcp-item-name vc-mono", text: w.name }),
            badges.length ? h("div", { class: "vcp-row" }, badges) : null,
          ]),
          h("div", { class: "vcp-item-actions" }, [toggle.el]),
        ]);
      };

      async function load() {
        clear(listHost);
        mount(listHost, h("div", { class: "vcp-drain-loading vc-mono", text: "Detecting wakelocks…" }));
        try {
          const entries = await getWakelocks();
          clear(listHost);
          if (!entries.length) {
            mount(
              listHost,
              h("div", { class: "vcp-empty" }, [
                h("p", { class: "vcp-empty-title", text: "No wakelocks detected" }),
                h("p", { class: "vcp-empty-sub", text: "Nothing is currently holding a kernel wakelock." }),
              ]),
            );
            return;
          }
          const list = searchList<WakelockEntry>({
            placeholder: "Search wakelocks…",
            items: entries.slice().sort((a, b) => a.name.localeCompare(b.name)),
            searchText: (w) => w.name,
            row: rowFor,
            emptyText: "No wakelocks found.",
          });
          mount(listHost, list.el);
        } catch (e) {
          clear(listHost);
          mount(listHost, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
        }
      }
      await load();
    }

    return () => disposers.dispose();
  },
});
