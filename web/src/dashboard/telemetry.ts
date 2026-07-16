/* ============================================================================
 * VoltClamp — LIVE TELEMETRY DASHBOARD (FE_2)
 * ~1 Hz stream via subscribeTelemetry(): big mono readouts + uPlot sparklines
 * (mA / °C / mV / MHz), gauge-toned by threshold, plus per-app battery drain.
 * All numerics monospace; no innerHTML/eval (M11).
 * ==========================================================================*/
import "uplot/dist/uPlot.min.css";
import "./dashboard.css";

import { registerPanel, type PanelContext } from "../registry";
import { h, clear, mount, Stat, Section, Card, Button } from "../ui";
import { caps } from "../caps";
import { subscribeTelemetry, getDrain } from "../vc";
import type { TelemetrySample, DrainEntry } from "../types";
import {
  cssVar,
  fmtInt,
  fmtFixed,
  batteryTempTone,
  socTempTone,
  toneColor,
  errMessage,
  Disposers,
  type Tone,
} from "../panels/_util";
import { createSparkline, type Sparkline } from "./sparkline";

interface Metric {
  el: HTMLElement;
  stat: ReturnType<typeof Stat>;
  spark: Sparkline;
}

function metricCard(o: {
  label: string;
  unit: string;
  color: string;
  fill: string;
}): Metric {
  const stat = Stat({ label: o.label, value: "—", unit: o.unit, tone: "ok" });
  const spark = createSparkline({ color: o.color, fill: o.fill, height: 56 });
  const el = h("div", { class: "vcp-metric" }, [stat.el, spark.el]);
  return { el, stat, spark };
}

/** Battery capacity → tone. */
function levelTone(pct: number): Tone {
  if (pct <= 15) return "hot";
  if (pct <= 30) return "warm";
  return "ok";
}

registerPanel({
  id: "dashboard",
  title: "Live",
  icon: "activity",
  kind: "dashboard",
  order: 0,
  mount(root: HTMLElement, _ctx: PanelContext) {
    const disposers = new Disposers();
    clear(root);

    // ---- Header: title + live indicator + timestamp ----------------------
    const dot = h("span", { class: "vcp-live-dot", attrs: { "aria-hidden": "true" } });
    const liveLabel = h("span", { class: "vcp-live-label", text: "connecting…" });
    const updated = h("span", { class: "vcp-updated vc-mono", text: "" });
    const header = h("div", { class: "vcp-dash-head" }, [
      h("div", { class: "vcp-live" }, [dot, liveLabel]),
      updated,
    ]);

    // ---- Battery summary --------------------------------------------------
    const batStat = Stat({ label: "Battery", value: "—", unit: "%", tone: "ok" });
    const batStatus = h("div", { class: "vcp-bat-status vc-mono", text: "—" });
    const batHealth = h("span", { class: "vcp-badge", text: "" });
    const powerStat = Stat({ label: "Power", value: "—", unit: "W", tone: "ok" });
    const summary = h("div", { class: "vcp-summary" }, [
      h("div", { class: "vcp-summary-main" }, [batStat.el, batStatus, batHealth]),
      powerStat.el,
    ]);

    // ---- Metric sparkline cards ------------------------------------------
    const mCurrent = metricCard({
      label: "Current",
      unit: "mA",
      color: cssVar("--vc-info", "#37D0FF"),
      fill: cssVar("--vc-info-soft", "rgba(55,208,255,0.14)"),
    });
    const mTemp = metricCard({
      label: "Battery temp",
      unit: "°C",
      color: cssVar("--vc-amber", "#FFB020"),
      fill: cssVar("--vc-amber-soft", "rgba(255,176,32,0.14)"),
    });
    const mVolt = metricCard({
      label: "Voltage",
      unit: "mV",
      color: cssVar("--vc-primary", "#B6FF2E"),
      fill: cssVar("--vc-primary-soft", "rgba(182,255,46,0.12)"),
    });
    const mFreq = metricCard({
      label: "CPU freq (max)",
      unit: "MHz",
      color: cssVar("--vc-gauge-cold", "#37D0FF"),
      fill: "rgba(55,208,255,0.12)",
    });
    const metricGrid = h("div", { class: "vcp-metric-grid" }, [
      mCurrent.el,
      mTemp.el,
      mVolt.el,
      mFreq.el,
    ]);

    // ---- Cluster / GPU / thermal chips -----------------------------------
    const clusterRow = h("div", { class: "vcp-chips" });
    const gpuRow = h("div", { class: "vcp-chips" });
    const zoneRow = h("div", { class: "vcp-chips" });
    const detailSection = Section({
      label: "Cores · GPU · Thermal",
      children: [clusterRow, gpuRow, zoneRow],
    });

    // ---- Per-app drain ----------------------------------------------------
    const drainList = h("div", { class: "vcp-drain" });
    const drainSupported = caps.isSupported("drain");
    const refreshBtn = Button({
      label: "Refresh",
      variant: "subtle",
      icon: "refresh",
      onClick: () => void loadDrain(),
    });
    const drainSection = Section({
      label: "Battery drain by app",
      children: [
        h("div", { class: "vcp-drain-head" }, [refreshBtn]),
        drainList,
      ],
    });

    mount(
      root,
      header,
      Card({ children: [summary] }),
      metricGrid,
      detailSection,
      drainSupported ? drainSection : drainDisabled(),
    );

    // ---- Live stream ------------------------------------------------------
    let lastSampleMs = 0;
    let firstSample = true;

    const setLive = (state: "connecting" | "live" | "stale") => {
      dot.dataset.state = state;
      liveLabel.textContent =
        state === "live" ? "live · 1 Hz" : state === "stale" ? "stalled" : "connecting…";
    };
    setLive("connecting");

    const render = (s: TelemetrySample) => {
      lastSampleMs = Date.now();
      if (firstSample) {
        firstSample = false;
        setLive("live");
      }
      const t = typeof s.t === "number" ? s.t : Date.now() / 1000;

      // Battery summary
      const cap = s.battery.capacity;
      batStat.set(fmtInt(cap), levelTone(cap));
      batStatus.textContent = s.battery.status ?? "—";
      if (s.battery.health) {
        batHealth.textContent = s.battery.health;
        batHealth.style.display = "";
      } else {
        batHealth.style.display = "none";
      }
      if (typeof s.battery.powerW === "number") {
        powerStat.set(fmtFixed(s.battery.powerW, 2), s.battery.powerW < 0 ? "cold" : "ok");
      } else {
        powerStat.set("—");
      }

      // Current
      const ma = s.battery.currentMa;
      const charging = /charg/i.test(s.battery.status ?? "") || ma > 0;
      mCurrent.stat.set(fmtInt(ma, true), charging ? "ok" : "cold");
      mCurrent.spark.push(t, ma);

      // Temp
      const tc = s.battery.tempC;
      mTemp.stat.set(fmtFixed(tc, 1), batteryTempTone(tc));
      mTemp.spark.push(t, tc);

      // Voltage
      const mv = s.battery.voltageMv;
      mVolt.stat.set(fmtInt(mv), "ok");
      mVolt.spark.push(t, mv);

      // Frequency (max across policies)
      const freqs = (s.cpu?.policies ?? []).map((p) => p.curFreqMhz).filter((n) => Number.isFinite(n));
      const maxFreq = freqs.length ? Math.max(...freqs) : NaN;
      mFreq.stat.set(fmtInt(maxFreq), "ok");
      if (Number.isFinite(maxFreq)) mFreq.spark.push(t, maxFreq);

      // Cluster chips
      renderClusters(s);
      renderGpu(s);
      renderZones(s);
    };

    const renderClusters = (s: TelemetrySample) => {
      clear(clusterRow);
      const online = new Set(s.cpu?.online ?? []);
      const chips: Node[] = (s.cpu?.policies ?? []).map((p) =>
        chip(`P${p.id}`, `${fmtInt(p.curFreqMhz)} MHz`, "ok", p.governor),
      );
      // online-core summary chip
      if (s.cpu?.online) {
        chips.unshift(chip("Cores online", `${online.size}`, "ok"));
      }
      if (!chips.length) chips.push(mutedChip("No CPU telemetry"));
      mount(clusterRow, ...chips);
    };

    const renderGpu = (s: TelemetrySample) => {
      clear(gpuRow);
      if (s.gpu && typeof s.gpu.curFreqMhz === "number") {
        mount(gpuRow, chip("GPU", `${fmtInt(s.gpu.curFreqMhz)} MHz`, "ok", s.gpu.governor));
      }
    };

    const renderZones = (s: TelemetrySample) => {
      clear(zoneRow);
      const zones = s.thermal?.zones ?? [];
      if (!zones.length) return;
      mount(
        zoneRow,
        ...zones.slice(0, 8).map((z) => chip(z.name, `${fmtFixed(z.tempC, 1)}°`, socTempTone(z.tempC))),
      );
    };

    let unsub: () => void = () => {};
    try {
      unsub = subscribeTelemetry(render);
    } catch (e) {
      mount(root, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
    }
    disposers.add(() => unsub());

    // Stale watchdog
    const staleTimer = window.setInterval(() => {
      if (lastSampleMs && Date.now() - lastSampleMs > 3000) setLive("stale");
      updated.textContent = lastSampleMs
        ? `updated ${Math.max(0, Math.round((Date.now() - lastSampleMs) / 1000))}s ago`
        : "";
    }, 1000);
    disposers.add(() => window.clearInterval(staleTimer));

    // ---- Drain loader -----------------------------------------------------
    async function loadDrain() {
      if (!drainSupported) return;
      refreshBtn.disabled = true;
      clear(drainList);
      mount(drainList, h("div", { class: "vcp-drain-loading vc-mono", text: "Reading usage…" }));
      try {
        const rows = await getDrain();
        renderDrain(rows);
      } catch (e) {
        clear(drainList);
        mount(drainList, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
      } finally {
        refreshBtn.disabled = false;
      }
    }

    function renderDrain(rows: DrainEntry[]) {
      clear(drainList);
      if (!rows.length) {
        mount(
          drainList,
          h("div", { class: "vcp-empty" }, [
            h("p", { class: "vcp-empty-title", text: "No drain data yet" }),
            h("p", {
              class: "vcp-empty-sub",
              text: "Battery attribution appears after the device has been unplugged for a while.",
            }),
          ]),
        );
        return;
      }
      const sorted = [...rows].sort((a, b) => b.drainPct - a.drainPct).slice(0, 15);
      const max = Math.max(...sorted.map((r) => r.drainPct), 1);
      mount(
        drainList,
        ...sorted.map((r) => {
          const bar = h("span", { class: "vcp-drain-fill" });
          bar.style.width = `${Math.max(2, (r.drainPct / max) * 100)}%`;
          const name = h("span", { class: "vcp-drain-name", text: r.pkg });
          const meta: Node[] = [
            h("span", { class: "vcp-drain-pct vc-mono", text: `${fmtFixed(r.drainPct, 1)}%` }),
          ];
          if (typeof r.mahEstimate === "number") {
            meta.push(h("span", { class: "vcp-drain-mah vc-mono", text: `${fmtInt(r.mahEstimate)} mAh` }));
          }
          const head = h("div", { class: "vcp-drain-row-head" }, [
            name,
            h("span", { class: "vcp-spacer" }),
            ...meta,
          ]);
          return h("div", { class: "vcp-drain-row" }, [
            head,
            h("div", { class: "vcp-drain-track" }, [bar]),
          ]);
        }),
      );
    }

    if (drainSupported) void loadDrain();

    // ---- Cleanup ----------------------------------------------------------
    disposers.add(() => {
      mCurrent.spark.destroy();
      mTemp.spark.destroy();
      mVolt.spark.destroy();
      mFreq.spark.destroy();
    });
    return () => disposers.dispose();
  },
});

/* ---- small helpers -------------------------------------------------------- */
function chip(label: string, value: string, tone: Tone, sub?: string): HTMLElement {
  const dot = h("span", { class: "vcp-chip-dot" });
  dot.style.background = toneColor(tone);
  const parts: Node[] = [
    dot,
    h("span", { class: "vcp-chip-label", text: label }),
    h("span", { class: "vcp-chip-value vc-mono", text: value }),
  ];
  if (sub) parts.push(h("span", { class: "vcp-chip-sub", text: sub }));
  return h("div", { class: "vcp-chip" }, parts);
}
function mutedChip(text: string): HTMLElement {
  return h("div", { class: "vcp-chip vcp-chip-muted" }, [
    h("span", { class: "vcp-chip-label", text }),
  ]);
}
function drainDisabled(): HTMLElement {
  return Section({
    label: "Battery drain by app",
    children: [
      h("div", { class: "vcp-empty" }, [
        h("p", { class: "vcp-empty-title", text: "Per-app drain unavailable" }),
        h("p", {
          class: "vcp-empty-sub",
          text: "This device does not expose battery-usage stats to the module.",
        }),
      ]),
    ],
  });
}
