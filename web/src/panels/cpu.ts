/* ============================================================================
 * VoltClamp — CPU / GPU panel (FE_2)
 * Global max/min freq (snapped to available bins), governor, per-core online.
 * Every control is caps-gated; overclock/aggressive states use --vc-amber.
 * cpu0 is locked (never offline — §3.1). No hardcoded freqs — all from caps.
 * ==========================================================================*/
import "./panels.css";
import { registerPanel } from "../registry";
import { h, clear, mount, Card, Select, Toggle, Field } from "../ui";
import { caps } from "../caps";
import { vcGet, vcSet } from "../vc";
import type { CpuGet } from "../types";
import {
  apply,
  statusLine,
  unsupportedBanner,
  khzToMhz,
  errMessage,
  Disposers,
} from "./_util";
import { binControl } from "./_controls";

function onlineArray(count: number, online: Record<string, 0 | 1>): boolean[] {
  const out = new Array(count).fill(true);
  for (let i = 0; i < count; i++) {
    const v = online[String(i)];
    if (v != null) out[i] = v === 1;
  }
  out[0] = true; // cpu0 is never offline (§3.1)
  return out;
}

registerPanel({
  id: "cpu",
  title: "CPU / GPU",
  icon: "cpu",
  order: 1,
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

      const sections: Node[] = [];

      /* ---------------- CPU ---------------- */
      if (!c.cpu.supported) {
        sections.push(Card({ title: "CPU", children: [unsupportedBanner("CPU frequency control")] }));
      } else {
        const cpuChildren: Node[] = [];

        // Live current values (governor / min-max / online) come from `vc get cpu`.
        let g: CpuGet | null = null;
        try {
          g = await vcGet("cpu");
        } catch (e) {
          cpuChildren.push(h("p", { class: "vcp-note", text: `Live CPU state unavailable: ${errMessage(e)}` }));
        }

        // Available frequency union across all policies (kHz, ascending).
        const freqSet = new Set<number>();
        for (const p of c.cpu.policies) for (const f of p.frequencies) freqSet.add(f);
        const freqs = [...freqSet].sort((a, b) => a - b);
        const curMax = g?.policies.length
          ? Math.max(...g.policies.map((p) => p.maxFreq))
          : Math.max(...c.cpu.policies.map((p) => p.maxFreq ?? freqs[freqs.length - 1] ?? 0));
        const curMin = g?.policies.length
          ? Math.min(...g.policies.map((p) => p.minFreq))
          : Math.min(...c.cpu.policies.map((p) => p.minFreq ?? freqs[0] ?? 0));
        const aggFrom = Math.floor(freqs.length * 0.75);

        if (caps.isSupported("cpu.freq") && freqs.length >= 2) {
          const maxCtl = binControl({
            label: "Max frequency",
            hint: "Applies to all CPU clusters; snapped to each cluster's supported steps.",
            bins: freqs,
            value: curMax,
            aggressiveFromIndex: aggFrom,
            format: (khz) => `${khzToMhz(khz)} MHz`,
            onCommit: (khz) => void apply(status, () => vcSet("cpu.maxfreq", String(khz)), "Max frequency applied"),
          });
          const minCtl = binControl({
            label: "Min frequency",
            hint: "Higher minimums keep clocks up (more power). Applies to all clusters.",
            bins: freqs,
            value: curMin,
            format: (khz) => `${khzToMhz(khz)} MHz`,
            onCommit: (khz) => void apply(status, () => vcSet("cpu.minfreq", String(khz)), "Min frequency applied"),
          });
          cpuChildren.push(maxCtl.field, minCtl.field);
        } else if (caps.isSupported("cpu.freq") && freqs.length === 1) {
          // Single fixed operating point (kernel exposes one OPP / min==max):
          // nothing to scale, but the domain is supported — show it, don't hide.
          cpuChildren.push(
            Field({
              label: "Frequency",
              hint: "This device exposes a single fixed CPU operating point; there is no range to scale.",
              control: h("span", { class: "vcp-tag", text: `${khzToMhz(freqs[0])} MHz` }),
            }),
          );
        } else {
          cpuChildren.push(unsupportedBanner("Frequency scaling"));
        }

        // Governor (single global). Options from caps; current from get.
        const govs = c.cpu.policies[0]?.governors ?? [];
        if (caps.isSupported("cpu.governor") && govs.length) {
          const cur = g?.policies[0]?.governor ?? govs[0];
          const aggTag = h("span", { class: "vcp-tag vcp-tag-amber", text: "aggressive" });
          const isAgg = (v: string) => /^(performance|userspace)$/.test(v);
          aggTag.style.display = isAgg(cur) ? "" : "none";
          const govSelect = Select({
            options: govs.map((gv) => ({ value: gv, label: gv })),
            value: cur,
            ariaLabel: "CPU governor",
            onChange: (v) => {
              aggTag.style.display = isAgg(v) ? "" : "none";
              void apply(status, () => vcSet("cpu.governor", v), `Governor → ${v}`);
            },
          });
          const govWrap = h("div", { class: "vcp-stack" }, [aggTag, govSelect.el]);
          cpuChildren.push(Field({ label: "Governor", control: govWrap }));
        }

        // Per-core online toggles.
        if (caps.isSupported("cpu.online") && g && g.onlineControl) {
          const count = Math.max(g.policies.reduce((m, p) => Math.max(m, ...p.cpus), 0) + 1, Object.keys(g.online).length);
          const online = onlineArray(count, g.online);
          const grid = h("div", { class: "vcp-cores" });
          for (let i = 0; i < count; i++) {
            const locked = i === 0;
            const toggle = Toggle({
              checked: online[i],
              disabled: locked,
              id: `cpu-online-${i}`,
              onChange: (v) =>
                void apply(status, () => vcSet(`cpu.online.${i}`, v ? "1" : "0"), `cpu${i} ${v ? "online" : "offline"}`),
            });
            toggle.el.querySelector("input")?.setAttribute("aria-label", `cpu${i} online`);
            const cell = h("div", { class: "vcp-core", dataset: { locked: locked ? "1" : "0" } }, [
              h("span", { class: "vcp-core-label", text: `cpu${i}` }),
              locked ? h("span", { class: "vcp-tag", text: "boot" }) : toggle.el,
            ]);
            mount(grid, cell);
          }
          cpuChildren.push(
            Field({
              label: "Cores online",
              hint: "cpu0 is the boot core and stays online. At least one core is always kept online.",
              control: grid,
            }),
          );
        }

        sections.push(Card({ title: "CPU", children: cpuChildren }));
      }

      /* ---------------- GPU ---------------- */
      if (!c.gpu.supported) {
        sections.push(Card({ title: "GPU", children: [unsupportedBanner("GPU frequency control")] }));
      } else {
        const gpuChildren: Node[] = [];
        const gfreqs = [...c.gpu.frequencies].sort((a, b) => a - b);
        if (caps.isSupported("gpu.freq") && gfreqs.length >= 2) {
          const gMax = binControl({
            label: "GPU max frequency",
            hint: "Higher GPU clocks improve graphics performance at the cost of heat and battery.",
            bins: gfreqs,
            value: gfreqs[gfreqs.length - 1],
            aggressiveFromIndex: Math.floor(gfreqs.length * 0.75),
            format: (khz) => `${khzToMhz(khz)} MHz`,
            onCommit: (khz) => void apply(status, () => vcSet("gpu.maxfreq", String(khz)), "GPU max frequency applied"),
          });
          gpuChildren.push(gMax.field);
        }
        if (caps.isSupported("gpu.governor") && c.gpu.governors.length) {
          const gSel = Select({
            options: c.gpu.governors.map((gv) => ({ value: gv, label: gv })),
            value: c.gpu.governors[0],
            ariaLabel: "GPU governor",
            onChange: (v) => void apply(status, () => vcSet("gpu.governor", v), `GPU governor → ${v}`),
          });
          gpuChildren.push(Field({ label: "GPU governor", control: gSel.el }));
        }
        if (!gpuChildren.length) gpuChildren.push(unsupportedBanner("GPU tuning"));
        sections.push(Card({ title: "GPU", children: gpuChildren }));
      }

      mount(container, ...sections);
    })().catch((e) => {
      clear(container);
      mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
    });

    return () => disposers.dispose();
  },
});
