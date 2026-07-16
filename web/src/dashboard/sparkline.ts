/* ============================================================================
 * VoltClamp — streaming sparkline (uPlot wrapper) — FE_2
 * Tiny real-time line chart for the telemetry dashboard. Static per-metric
 * colour (the big Stat readout carries the threshold tone). Rolling window.
 * uPlot is MIT, bundled locally (CSP script-src 'self' safe).
 * ==========================================================================*/
import uPlot from "uplot";

export interface SparklineOpts {
  /** Resolved stroke colour string (e.g. from cssVar). */
  color: string;
  /** Resolved soft fill (rgba) under the line. */
  fill?: string;
  height: number;
  /** Rolling window size (samples). Default 60 (~60 s at 1 Hz). */
  maxPoints?: number;
}

export interface Sparkline {
  el: HTMLElement;
  push(t: number, y: number): void;
  clearData(): void;
  destroy(): void;
}

export function createSparkline(o: SparklineOpts): Sparkline {
  const maxPoints = o.maxPoints ?? 60;
  const xs: number[] = [];
  const ys: number[] = [];

  const el = document.createElement("div");
  el.className = "vcp-spark";
  el.style.height = `${o.height}px`;
  el.style.width = "100%";

  let plot: uPlot | null = null;
  let width = 0;

  const opts = (w: number): uPlot.Options => ({
    width: w,
    height: o.height,
    pxAlign: 0,
    cursor: { show: false },
    legend: { show: false },
    scales: { x: { time: false }, y: { auto: true } },
    axes: [{ show: false }, { show: false }],
    padding: [6, 1, 2, 1],
    series: [
      {},
      {
        stroke: o.color,
        width: 2,
        fill: o.fill,
        points: { show: false },
        spanGaps: true,
      },
    ],
  });

  const build = () => {
    const w = el.clientWidth || 280;
    width = w;
    if (plot) plot.destroy();
    plot = new uPlot(opts(w), [xs.slice(), ys.slice()], el);
  };

  const ro = new ResizeObserver(() => {
    const w = el.clientWidth;
    if (w && Math.abs(w - width) > 1 && plot) {
      width = w;
      plot.setSize({ width: w, height: o.height });
    }
  });

  requestAnimationFrame(() => {
    if (!plot) build();
    ro.observe(el);
  });

  return {
    el,
    push(t, y) {
      xs.push(t);
      ys.push(Number.isFinite(y) ? y : NaN);
      if (xs.length > maxPoints) {
        xs.shift();
        ys.shift();
      }
      if (!plot) {
        if (el.clientWidth) build();
        else return;
      }
      plot!.setData([xs.slice(), ys.slice()]);
    },
    clearData() {
      xs.length = 0;
      ys.length = 0;
      if (plot) plot.setData([[], []]);
    },
    destroy() {
      ro.disconnect();
      if (plot) {
        plot.destroy();
        plot = null;
      }
    },
  };
}
