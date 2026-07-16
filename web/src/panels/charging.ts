/* ============================================================================
 * VoltClamp — Charging panel (FE_2)
 * Charge-limit slider clamped [40,100]; live charge state; GUARDED charge
 * bypass (off by default, explicit LOUD --vc-danger confirm, watchdog
 * auto-revert countdown surfaced, never persisted silently). §3.2 / M8.
 * ==========================================================================*/
import "./panels.css";
import { registerPanel } from "../registry";
import {
  h,
  clear,
  mount,
  Card,
  Slider,
  Toggle,
  Field,
  Stat,
  Banner,
  confirmDialog,
} from "../ui";
import { caps } from "../caps";
import { vcGet, vcSet, subscribeTelemetry } from "../vc";
import type { ChargeGet, TelemetrySample } from "../types";
import {
  apply,
  statusLine,
  unsupportedBanner,
  fmtInt,
  fmtFixed,
  batteryTempTone,
  errMessage,
  Disposers,
} from "./_util";

registerPanel({
  id: "charge",
  title: "Charging",
  icon: "battery",
  order: 2,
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

      if (!c.charge.supported) {
        mount(
          container,
          unsupportedBanner("Charging control"),
          h("p", {
            class: "vcp-note",
            text: "No supported charge-control kernel node was detected on this device, so charge limiting and bypass are unavailable.",
          }),
        );
        return;
      }

      let g: ChargeGet | null = null;
      try {
        g = await vcGet("charge");
      } catch (e) {
        mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
      }

      /* ---------- Live charge state (telemetry) ---------- */
      const levelStat = Stat({ label: "Battery", value: "—", unit: "%", tone: "ok" });
      const tempStat = Stat({ label: "Temp", value: "—", unit: "°C", tone: "ok" });
      const statusText = h("div", { class: "vcp-bat-status vc-mono", text: g?.battery.status ?? "—" });
      const stateCard = Card({
        title: "Live charge state",
        children: [h("div", { class: "vcp-row" }, [levelStat.el, tempStat.el]), statusText],
      });

      if (g) {
        levelStat.set(fmtInt(g.battery.capacity));
        const t0 = g.battery.tempDeciC / 10;
        tempStat.set(fmtFixed(t0, 1), batteryTempTone(t0));
      }
      try {
        const unsub = subscribeTelemetry((s: TelemetrySample) => {
          levelStat.set(fmtInt(s.battery.capacity));
          tempStat.set(fmtFixed(s.battery.tempC, 1), batteryTempTone(s.battery.tempC));
          statusText.textContent = s.battery.status ?? "—";
        });
        disposers.add(() => unsub());
      } catch {
        /* telemetry optional here */
      }

      /* ---------- Charge limit ---------- */
      const limitChildren: Node[] = [];
      if (caps.isSupported("charge.limit") && g?.limit.supported) {
        const range = c.charge.limitRange ?? [40, 100];
        const min = Math.max(40, g.limit.min ?? range[0]);
        const max = Math.min(100, g.limit.max ?? range[1]);
        const slider = Slider({
          min,
          max,
          step: 1,
          value: Math.min(max, Math.max(min, g.limit.percent)),
          ariaLabel: "Charge limit percent",
          format: (v) => `${Math.round(v)}%`,
          onChange: (v) =>
            void apply(status, () => vcSet("charge.limit", String(Math.round(v))), `Charge limit → ${Math.round(v)}%`),
        });
        limitChildren.push(
          Field({
            label: "Charge limit",
            hint: `Stops charging at the set level to preserve battery health. Allowed range ${min}–${max}%.`,
            control: slider.el,
          }),
        );
      } else {
        limitChildren.push(unsupportedBanner("Charge limit"));
      }
      const limitCard = Card({ title: "Charge limit", children: limitChildren });

      /* ---------- Charge bypass (guarded) ---------- */
      const bypassChildren: Node[] = [];
      if (caps.isSupported("charge.bypass") && g?.bypass.supported) {
        const initActive = g.bypass.active;
        const warnBox = h("div", { class: "vcp-warn-box" });
        warnBox.style.display = "none";
        const countdownEl = h("span", { class: "vcp-countdown", text: "" });

        const toggle = Toggle({
          checked: initActive,
          label: "Bypass charging (input suspend)",
          onChange: (v) => void onBypassToggle(v),
        });

        bypassChildren.push(
          Banner({
            tone: "warn",
            text: "Advanced. Bypass routes power around the battery so it neither charges nor discharges while plugged in. Off by default and auto-reverts on a safety timer.",
          }),
          Field({
            label: "Charge bypass",
            hint: "Requires explicit confirmation each time it is enabled.",
            control: toggle.el,
          }),
          warnBox,
        );

        let remaining = initActive ? g.bypass.watchdogSec ?? 0 : 0;

        const renderWarn = (active: boolean, secs: number, reason: string) => {
          if (!active) {
            warnBox.style.display = "none";
            return;
          }
          warnBox.style.display = "";
          clear(warnBox);
          mount(
            warnBox,
            h("p", { class: "vcp-warn-title", text: "⚠ Charge bypass is ACTIVE" }),
            h("p", {
              class: "vcp-warn-body",
              text:
                "USB power input is suspended. While plugged in the phone runs off — and may slowly drain — the battery is not charging. " +
                (reason || "This state auto-reverts on the safety watchdog."),
            }),
            secs > 0
              ? h("p", { class: "vcp-warn-body" }, [h("span", { text: "Auto-revert in " }), countdownEl])
              : h("p", { class: "vcp-warn-body", text: "Watchdog will restore normal charging automatically." }),
          );
          countdownEl.textContent = fmtCountdown(secs);
        };
        renderWarn(initActive, remaining, g.bypass.reason ?? "");

        const tick = window.setInterval(() => {
          if (remaining > 0) {
            remaining -= 1;
            countdownEl.textContent = fmtCountdown(remaining);
            if (remaining === 0) void refreshBypass();
          }
        }, 1000);
        disposers.add(() => window.clearInterval(tick));

        const refreshBypass = async () => {
          try {
            const ng = await vcGet("charge");
            const active = ng.bypass.active;
            toggle.set(active);
            remaining = active ? ng.bypass.watchdogSec ?? 0 : 0;
            renderWarn(active, remaining, ng.bypass.reason ?? "");
          } catch {
            /* ignore */
          }
        };

        const onBypassToggle = async (v: boolean) => {
          if (v) {
            const ok = await confirmDialog({
              title: "Enable charge bypass?",
              body: bypassWarningNode(),
              confirmLabel: "I understand — enable",
              cancelLabel: "Cancel",
              danger: true,
            });
            if (!ok) {
              toggle.set(false);
              return;
            }
            const applied = await apply(status, () => vcSet("charge.bypass", "1"), "Charge bypass enabled");
            if (!applied) toggle.set(false);
            else await refreshBypass();
          } else {
            const applied = await apply(status, () => vcSet("charge.bypass", "0"), "Charge bypass disabled");
            if (!applied) toggle.set(true);
            else {
              remaining = 0;
              renderWarn(false, 0, "");
            }
          }
        };
      } else {
        bypassChildren.push(unsupportedBanner("Charge bypass"));
      }
      const bypassCard = Card({
        title: "Charge bypass",
        danger: caps.isSupported("charge.bypass") && Boolean(g?.bypass.supported),
        children: bypassChildren,
      });

      mount(container, stateCard, limitCard, bypassCard);
    })().catch((e) => {
      clear(container);
      mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
    });

    return () => disposers.dispose();
  },
});

function fmtCountdown(secs: number): string {
  const s = Math.max(0, Math.floor(secs));
  const m = Math.floor(s / 60);
  const r = s % 60;
  return `${m}:${String(r).padStart(2, "0")}`;
}

function bypassWarningNode(): HTMLElement {
  return h("div", { class: "vcp-warn-box" }, [
    h("p", { class: "vcp-warn-title", text: "⚠ Read before enabling" }),
    h("p", { class: "vcp-warn-body" }, [
      h("span", { text: "Charge bypass sets the charger to " }),
      h("strong", { text: "input-suspend" }),
      h("span", {
        text: ". This halts ALL power input — including USB. Your phone will run entirely off the battery even while plugged in and may ",
      }),
      h("strong", { text: "slowly drain to empty" }),
      h("span", {
        text: " if left in this state. VoltClamp arms a watchdog that automatically reverts to normal charging, and this setting is never saved into the boot profile. Only enable it deliberately, for a short period, while you are watching the device.",
      }),
    ]),
  ]);
}
