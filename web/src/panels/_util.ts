/* ============================================================================
 * VoltClamp — shared panel utilities (FE_2)
 * Small, dependency-free helpers reused by every feature panel and the
 * telemetry dashboard. No innerHTML, no eval — DOM/CSSOM only (M11).
 * ==========================================================================*/
import { h, Banner } from "../ui";

/* ---- CSS token access (resolve --vc-* at runtime for canvas/uPlot) -------- */
const _rootStyle = () => getComputedStyle(document.documentElement);
export function cssVar(name: string, fallback = ""): string {
  const v = _rootStyle().getPropertyValue(name).trim();
  return v || fallback;
}

/* ---- Numeric formatting (tabular / mono friendly) ------------------------- */
export function fmtInt(n: number | undefined | null, signed = false): string {
  if (n == null || Number.isNaN(n)) return "—";
  const r = Math.round(n);
  return signed && r > 0 ? `+${r}` : String(r);
}
export function fmtFixed(n: number | undefined | null, digits = 1): string {
  if (n == null || Number.isNaN(n)) return "—";
  return n.toFixed(digits);
}
/** kHz (raw sysfs) -> MHz for display. */
export function khzToMhz(khz: number): number {
  return Math.round(khz / 1000);
}

/* ---- Gauge tone mapping (maps to --vc-gauge-* stops) ---------------------- */
export type Tone = "cold" | "ok" | "warm" | "hot";
export function toneFromThresholds(
  value: number,
  opts: { coldBelow?: number; warmAt: number; hotAt: number },
): Tone {
  if (value >= opts.hotAt) return "hot";
  if (value >= opts.warmAt) return "warm";
  if (opts.coldBelow != null && value < opts.coldBelow) return "cold";
  return "ok";
}
/** Battery-pack temperature tone (°C). */
export function batteryTempTone(c: number): Tone {
  return toneFromThresholds(c, { coldBelow: 8, warmAt: 38, hotAt: 43 });
}
/** SoC / CPU / thermal-zone temperature tone (°C). */
export function socTempTone(c: number): Tone {
  return toneFromThresholds(c, { coldBelow: 30, warmAt: 55, hotAt: 72 });
}
export function toneColor(tone: Tone): string {
  return cssVar(`--vc-gauge-${tone}`, "#B6FF2E");
}

/* ---- Inline status line: async write feedback (aria-live) ----------------- */
export interface StatusLine {
  el: HTMLElement;
  pending(msg?: string): void;
  ok(msg?: string): void;
  fail(msg: string): void;
  clear(): void;
}
export function statusLine(): StatusLine {
  const el = h("div", {
    class: "vcp-status",
    attrs: { "aria-live": "polite", role: "status" },
  });
  let hideTimer: number | undefined;
  const setState = (state: string, msg: string) => {
    if (hideTimer) window.clearTimeout(hideTimer);
    el.dataset.state = state;
    el.textContent = msg;
    el.style.opacity = msg ? "1" : "0";
  };
  return {
    el,
    pending(msg = "Applying…") {
      setState("pending", msg);
    },
    ok(msg = "Applied") {
      setState("ok", msg);
      hideTimer = window.setTimeout(() => setState("", ""), 2400);
    },
    fail(msg: string) {
      setState("fail", msg);
    },
    clear() {
      setState("", "");
    },
  };
}

/** Run an async device write with unified status feedback. */
export async function apply(
  status: StatusLine,
  fn: () => Promise<void>,
  okMsg = "Applied",
): Promise<boolean> {
  status.pending();
  try {
    await fn();
    status.ok(okMsg);
    return true;
  } catch (e) {
    status.fail(errMessage(e));
    return false;
  }
}

export function errMessage(e: unknown): string {
  if (e && typeof e === "object") {
    const anyE = e as { message?: unknown; error?: unknown };
    if (typeof anyE.message === "string" && anyE.message) return anyE.message;
    if (typeof anyE.error === "string" && anyE.error) return anyE.error;
  }
  return "Command failed";
}

/* ---- Unsupported-feature notice ------------------------------------------- */
export function unsupportedBanner(feature: string): HTMLElement {
  return Banner({
    tone: "warn",
    text: `${feature} is not available on this device — the required kernel node was not detected.`,
  });
}

/* ---- Debounce (slider commit) --------------------------------------------- */
export function debounce<A extends unknown[]>(
  fn: (...args: A) => void,
  ms: number,
): (...args: A) => void {
  let t: number | undefined;
  return (...args: A) => {
    if (t) window.clearTimeout(t);
    t = window.setTimeout(() => fn(...args), ms);
  };
}

/* ---- Disposable lifecycle bag (cleanup on panel leave) -------------------- */
export class Disposers {
  private fns: Array<() => void> = [];
  add(fn: () => void): void {
    this.fns.push(fn);
  }
  dispose(): void {
    for (const fn of this.fns.splice(0)) {
      try {
        fn();
      } catch {
        /* ignore cleanup errors */
      }
    }
  }
}
