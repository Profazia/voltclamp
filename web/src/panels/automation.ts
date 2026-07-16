/* ============================================================================
 * VoltClamp — Automation panel (FE_2)
 * Profiles (create/save/apply/delete) + schedules + screen/charge triggers
 * editing BE_3's automation.json (via vcAutomationGet/Set). One-tap apply.
 * ==========================================================================*/
import "./panels.css";
import { registerPanel } from "../registry";
import {
  h,
  clear,
  mount,
  Card,
  Button,
  Select,
  Toggle,
  Field,
  Slider,
  Banner,
  confirmDialog,
  openModal,
} from "../ui";
import type { SelectHandle } from "../ui";
import { caps } from "../caps";
import {
  vcListProfiles,
  vcApplyProfile,
  vcDeleteProfile,
  vcSaveProfile,
  vcAutomationGet,
  vcAutomationSet,
} from "../vc";
import type {
  AutomationConfig,
  AutomationSchedule,
  AutomationTrigger,
  ProfileBody,
  Weekday,
} from "../types";
import { apply, statusLine, khzToMhz, errMessage, Disposers } from "./_util";

const DAYS: { key: Weekday; label: string }[] = [
  { key: "mon", label: "Mon" },
  { key: "tue", label: "Tue" },
  { key: "wed", label: "Wed" },
  { key: "thu", label: "Thu" },
  { key: "fri", label: "Fri" },
  { key: "sat", label: "Sat" },
  { key: "sun", label: "Sun" },
];
const EVENTS: { value: string; label: string }[] = [
  { value: "screen-off", label: "When screen turns off" },
  { value: "screen-on", label: "When screen turns on" },
  { value: "charge-plugged", label: "When charger is plugged in" },
  { value: "charge-unplugged", label: "When charger is unplugged" },
];
const SAFE_NAME = /^[A-Za-z0-9_-]{1,32}$/;

function uid(prefix: string): string {
  return `${prefix}${Date.now().toString(36)}${Math.floor(Math.random() * 1e4).toString(36)}`;
}

registerPanel({
  id: "automation",
  title: "Automation",
  icon: "clock",
  order: 7,
  mount(root: HTMLElement) {
    const disposers = new Disposers();
    clear(root);
    const status = statusLine();
    const container = h("div", { class: "vcp-stack" });
    mount(root, container, status.el);

    let profiles: string[] = [];
    let cfg: AutomationConfig = { version: 1, enabled: false, schedules: [], triggers: [] };

    const profilesCard = h("div");
    const automationCard = h("div");

    (async () => {
      await caps.ready;
      clear(container);
      mount(container, profilesCard, automationCard);
      await refreshProfiles();
      await refreshAutomation();
    })().catch((e) => {
      clear(container);
      mount(container, h("div", { class: "vcp-error vc-mono", text: errMessage(e) }));
    });

    /* -------------------- Profiles -------------------- */
    async function refreshProfiles() {
      try {
        profiles = (await vcListProfiles()).slice().sort();
      } catch (e) {
        profiles = [];
        status.fail(errMessage(e));
      }
      renderProfiles();
    }

    function renderProfiles() {
      clear(profilesCard);
      const rows: Node[] = [];
      if (!profiles.length) {
        rows.push(
          h("div", { class: "vcp-empty" }, [
            h("p", { class: "vcp-empty-title", text: "No profiles yet" }),
            h("p", {
              class: "vcp-empty-sub",
              text: "Create a profile to snapshot tuning values and apply them in one tap.",
            }),
          ]),
        );
      } else {
        for (const name of profiles) {
          rows.push(
            h("div", { class: "vcp-profile-row" }, [
              h("span", { class: "vcp-item-name", text: name }),
              h("span", { class: "vcp-spacer" }),
              Button({
                label: "Apply",
                variant: "primary",
                onClick: () => void apply(status, () => vcApplyProfile(name), `Applied “${name}”`),
              }),
              Button({ label: "Delete", variant: "ghost", onClick: () => void onDeleteProfile(name) }),
            ]),
          );
        }
      }
      mount(
        profilesCard,
        Card({
          title: "Profiles",
          actions: [Button({ label: "New profile", variant: "amber", icon: "plus", onClick: () => openProfileEditor() })],
          children: rows,
        }),
      );
    }

    async function onDeleteProfile(name: string) {
      const ok = await confirmDialog({
        title: `Delete “${name}”?`,
        body: "This permanently removes the saved profile. Any schedules or triggers using it will stop working.",
        confirmLabel: "Delete",
        danger: true,
      });
      if (!ok) return;
      const done = await apply(status, () => vcDeleteProfile(name), `Deleted “${name}”`);
      if (done) {
        cfg.schedules = cfg.schedules.filter((s) => s.profile !== name);
        cfg.triggers = cfg.triggers.filter((t) => t.profile !== name);
        await persist();
        await refreshProfiles();
        renderAutomation();
      }
    }

    function openProfileEditor() {
      const c = caps.get();
      if (!c) return;
      const nameInput = h("input", {
        class: "vcp-search",
        attrs: { type: "text", placeholder: "Profile name", "aria-label": "Profile name", maxlength: "32", autocomplete: "off" },
      });
      const nameErr = h("p", { class: "vcp-note", text: "Letters, numbers, _ and - only (max 32)." });

      const settings: Record<string, string> = {};
      const fieldNodes: Node[] = [];

      if (c.cpu.supported && caps.isSupported("cpu.freq")) {
        const freqs = [...new Set(c.cpu.policies.flatMap((p) => p.frequencies))].sort((a, b) => a - b);
        if (freqs.length) {
          fieldNodes.push(includeField("CPU max frequency", "cpu.maxfreq", freqs.map((f) => ({ value: String(f), label: `${khzToMhz(f)} MHz` })), settings));
        }
      }
      if (c.cpu.supported && caps.isSupported("cpu.governor") && c.cpu.policies[0]?.governors.length) {
        fieldNodes.push(includeField("CPU governor", "cpu.governor", c.cpu.policies[0].governors.map((gv) => ({ value: gv, label: gv })), settings));
      }
      if (c.charge.supported && caps.isSupported("charge.limit")) {
        const [mn, mx] = c.charge.limitRange ?? [40, 100];
        const opts: { value: string; label: string }[] = [];
        for (let p = Math.max(40, mn); p <= Math.min(100, mx); p += 5) opts.push({ value: String(p), label: `${p}%` });
        fieldNodes.push(includeField("Charge limit", "charge.limit", opts, settings));
      }
      if (c.gpu.supported && caps.isSupported("gpu.freq") && c.gpu.frequencies.length) {
        const gf = [...c.gpu.frequencies].sort((a, b) => a - b);
        fieldNodes.push(includeField("GPU max frequency", "gpu.maxfreq", gf.map((f) => ({ value: String(f), label: `${khzToMhz(f)} MHz` })), settings));
      }
      if (c.screen.supported && caps.isSupported("screen.refresh") && c.screen.refresh.modes.length) {
        fieldNodes.push(includeField("Refresh rate", "screen.refresh", [...c.screen.refresh.modes].sort((a, b) => a - b).map((hz) => ({ value: String(hz), label: `${hz} Hz` })), settings));
      }
      if (c.thermal.supported && caps.isSupported("thermal.profile") && c.thermal.profiles.length) {
        fieldNodes.push(includeField("Thermal profile", "thermal.profile", c.thermal.profiles.map((p) => ({ value: p, label: p })), settings));
      }

      const saveBtn = Button({ label: "Save profile", variant: "primary", onClick: () => void doSave() });
      saveBtn.disabled = true;
      const cancelBtn = Button({ label: "Cancel", variant: "ghost", onClick: () => modal.close() });

      const validate = () => {
        const v = nameInput.value.trim();
        const nameOk = SAFE_NAME.test(v);
        const hasKeys = Object.keys(settings).length > 0;
        nameErr.textContent = !v
          ? "Letters, numbers, _ and - only (max 32)."
          : !nameOk
            ? "Invalid name — use letters, numbers, _ or - (max 32)."
            : !hasKeys
              ? "Include at least one setting below."
              : "Ready to save.";
        saveBtn.disabled = !(nameOk && hasKeys);
      };
      nameInput.addEventListener("input", validate);

      const body = h("div", { class: "vcp-stack" }, [
        Field({ label: "Name", control: nameInput }),
        nameErr,
        h("p", { class: "vcp-hint", text: "Toggle a setting to include it in the profile, then choose its value." }),
        ...fieldNodes,
      ]);
      body.addEventListener("change", validate);

      const modal = openModal({ title: "New profile", body, footer: [cancelBtn, saveBtn] });

      async function doSave() {
        const name = nameInput.value.trim();
        if (!SAFE_NAME.test(name) || !Object.keys(settings).length) return;
        const profileBody: ProfileBody = { version: 1, name, settings: { ...settings } };
        const done = await apply(status, () => vcSaveProfile(name, profileBody), `Saved “${name}”`);
        if (done) {
          modal.close();
          await refreshProfiles();
        }
      }
    }

    /* -------------------- Automation (schedules + triggers) -------------------- */
    async function refreshAutomation() {
      try {
        const raw = await vcAutomationGet();
        cfg = {
          version: raw.version ?? 1,
          enabled: Boolean(raw.enabled),
          schedules: Array.isArray(raw.schedules) ? raw.schedules : [],
          triggers: Array.isArray(raw.triggers) ? raw.triggers : [],
        };
      } catch (e) {
        status.fail(errMessage(e));
        cfg = { version: 1, enabled: false, schedules: [], triggers: [] };
      }
      renderAutomation();
    }

    function persist() {
      return apply(status, () => vcAutomationSet(cfg), "Automation saved");
    }

    function renderAutomation() {
      clear(automationCard);
      const hasProfiles = profiles.length > 0;

      const masterToggle = Toggle({
        checked: cfg.enabled,
        label: "Automation enabled",
        onChange: (v) => {
          cfg.enabled = v;
          void persist();
        },
      });

      const children: Node[] = [
        Field({ label: "Automation", hint: "Master switch for all schedules and triggers.", control: masterToggle.el }),
      ];

      if (!hasProfiles) {
        children.push(
          Banner({
            tone: "info",
            text: "Create at least one profile above before adding schedules or triggers — automation applies a saved profile.",
          }),
        );
      }

      children.push(sectionHeader("Schedules", "Add schedule", () => hasProfiles && openScheduleEditor()));
      if (!cfg.schedules.length) children.push(emptyLine("No schedules. Add one to apply a profile at a set time."));
      else for (const s of cfg.schedules) children.push(scheduleRow(s));

      children.push(sectionHeader("Triggers", "Add trigger", () => hasProfiles && openTriggerEditor()));
      if (!cfg.triggers.length) children.push(emptyLine("No triggers. Add one to react to screen or charger events."));
      else for (const t of cfg.triggers) children.push(triggerRow(t));

      mount(automationCard, Card({ title: "Schedules & triggers", children }));
    }

    function sectionHeader(title: string, addLabel: string, onAdd: () => void): HTMLElement {
      const btn = Button({ label: addLabel, variant: "subtle", icon: "plus", disabled: !profiles.length, onClick: onAdd });
      return h("div", { class: "vcp-row", style: { marginTop: "var(--vc-space-2)" } }, [
        h("span", { class: "vcp-tag vcp-tag-ok", text: title }),
        h("span", { class: "vcp-spacer" }),
        btn,
      ]);
    }
    function emptyLine(text: string): HTMLElement {
      return h("p", { class: "vcp-note", text });
    }

    function scheduleRow(s: AutomationSchedule): HTMLElement {
      const daysText = s.days && s.days.length ? s.days.map((d) => d.toUpperCase()).join(" ") : "Every day";
      const enabledToggle = Toggle({
        checked: s.enabled !== false,
        onChange: (v) => {
          s.enabled = v;
          void persist();
        },
      });
      return h("div", { class: "vcp-rule-row" }, [
        h("div", { class: "vcp-item-main" }, [
          h("span", { class: "vcp-item-name vc-mono", text: `${s.time}  →  ${s.profile}` }),
          h("span", { class: "vcp-item-sub", text: daysText }),
        ]),
        enabledToggle.el,
        Button({ label: "Edit", variant: "ghost", onClick: () => openScheduleEditor(s) }),
        Button({ label: "Delete", variant: "ghost", onClick: () => void deleteSchedule(s.id) }),
      ]);
    }

    function triggerRow(t: AutomationTrigger): HTMLElement {
      const label = EVENTS.find((e) => e.value === t.event)?.label ?? t.event;
      const enabledToggle = Toggle({
        checked: t.enabled !== false,
        onChange: (v) => {
          t.enabled = v;
          void persist();
        },
      });
      return h("div", { class: "vcp-rule-row" }, [
        h("div", { class: "vcp-item-main" }, [
          h("span", { class: "vcp-item-name", text: `${label} → ${t.profile}` }),
          h("span", { class: "vcp-item-sub vc-mono", text: t.delaySec ? `after ${t.delaySec}s` : "immediately" }),
        ]),
        enabledToggle.el,
        Button({ label: "Edit", variant: "ghost", onClick: () => openTriggerEditor(t) }),
        Button({ label: "Delete", variant: "ghost", onClick: () => void deleteTrigger(t.id) }),
      ]);
    }

    async function deleteSchedule(id: string) {
      cfg.schedules = cfg.schedules.filter((s) => s.id !== id);
      await persist();
      renderAutomation();
    }
    async function deleteTrigger(id: string) {
      cfg.triggers = cfg.triggers.filter((t) => t.id !== id);
      await persist();
      renderAutomation();
    }

    function profileSelect(current?: string): SelectHandle {
      return Select({
        options: profiles.map((p) => ({ value: p, label: p })),
        value: current && profiles.includes(current) ? current : profiles[0],
        ariaLabel: "Profile",
        onChange: () => {},
        placeholder: "Choose profile",
      });
    }

    function dayPicker(selected: Weekday[]): { el: HTMLElement; get(): Weekday[] } {
      const state = new Set<Weekday>(selected);
      const el = h("div", { class: "vcp-days" });
      for (const d of DAYS) {
        const btn = h("button", {
          class: "vcp-day",
          attrs: { type: "button", "aria-pressed": state.has(d.key) ? "true" : "false" },
          text: d.label,
          on: {
            click: () => {
              if (state.has(d.key)) state.delete(d.key);
              else state.add(d.key);
              btn.setAttribute("aria-pressed", state.has(d.key) ? "true" : "false");
            },
          },
        });
        mount(el, btn);
      }
      return { el, get: () => DAYS.filter((d) => state.has(d.key)).map((d) => d.key) };
    }

    function openScheduleEditor(existing?: AutomationSchedule) {
      const sel = profileSelect(existing?.profile);
      const time = h("input", {
        class: "vcp-time-input",
        attrs: { type: "time", value: existing?.time ?? "22:00", "aria-label": "Time" },
      });
      const days = dayPicker(existing?.days ?? []);
      const body = h("div", { class: "vcp-stack" }, [
        Field({ label: "Profile", control: sel.el }),
        Field({ label: "Time (24h)", control: time }),
        Field({ label: "Days (none = every day)", control: days.el }),
      ]);
      const saveBtn = Button({ label: "Save schedule", variant: "primary", onClick: () => void save() });
      const cancelBtn = Button({ label: "Cancel", variant: "ghost", onClick: () => modal.close() });
      const modal = openModal({ title: existing ? "Edit schedule" : "Add schedule", body, footer: [cancelBtn, saveBtn] });

      async function save() {
        const time24 = time.value;
        if (!/^\d{2}:\d{2}$/.test(time24)) {
          status.fail("Enter a valid time");
          return;
        }
        const rec: AutomationSchedule = {
          id: existing?.id ?? uid("s"),
          profile: sel.value() || profiles[0],
          time: time24,
          days: days.get(),
          enabled: existing?.enabled ?? true,
        };
        if (existing) {
          const i = cfg.schedules.findIndex((s) => s.id === existing.id);
          if (i >= 0) cfg.schedules[i] = rec;
        } else {
          cfg.schedules.push(rec);
        }
        if (await persist()) {
          modal.close();
          renderAutomation();
        }
      }
    }

    function openTriggerEditor(existing?: AutomationTrigger) {
      const sel = profileSelect(existing?.profile);
      const eventSel = Select({
        options: EVENTS,
        value: existing?.event ?? EVENTS[0].value,
        ariaLabel: "Event",
        onChange: () => {},
      });
      const delay = Slider({
        min: 0,
        max: 600,
        step: 5,
        value: existing?.delaySec ?? 0,
        ariaLabel: "Delay before applying",
        format: (v) => `${Math.round(v)}s`,
      });
      const body = h("div", { class: "vcp-stack" }, [
        Field({ label: "Event", control: eventSel.el }),
        Field({ label: "Apply profile", control: sel.el }),
        Field({ label: "Delay before applying", control: delay.el }),
      ]);
      const saveBtn = Button({ label: "Save trigger", variant: "primary", onClick: () => void save() });
      const cancelBtn = Button({ label: "Cancel", variant: "ghost", onClick: () => modal.close() });
      const modal = openModal({ title: existing ? "Edit trigger" : "Add trigger", body, footer: [cancelBtn, saveBtn] });

      async function save() {
        const rec: AutomationTrigger = {
          id: existing?.id ?? uid("t"),
          event: eventSel.value() || EVENTS[0].value,
          delaySec: Math.round(delay.value()),
          profile: sel.value() || profiles[0],
          enabled: existing?.enabled ?? true,
        };
        if (existing) {
          const i = cfg.triggers.findIndex((t) => t.id === existing.id);
          if (i >= 0) cfg.triggers[i] = rec;
        } else {
          cfg.triggers.push(rec);
        }
        if (await persist()) {
          modal.close();
          renderAutomation();
        }
      }
    }

    return () => disposers.dispose();
  },
});

/* ---- profile editor include-field: a toggle + value select ---------------- */
function includeField(
  label: string,
  key: string,
  options: { value: string; label: string }[],
  settings: Record<string, string>,
): HTMLElement {
  const sel = Select({
    options,
    value: options[0]?.value,
    disabled: true,
    ariaLabel: label,
    onChange: (v) => {
      if (key in settings) settings[key] = v;
    },
  });
  const toggle = Toggle({
    checked: false,
    onChange: (on) => {
      if (on) {
        settings[key] = sel.value() || options[0]?.value || "";
        sel.setDisabled(false);
      } else {
        delete settings[key];
        sel.setDisabled(true);
      }
    },
  });
  return h("div", { class: "vcp-rule-row" }, [
    toggle.el,
    h("div", { class: "vcp-item-main" }, [h("span", { class: "vcp-item-name", text: label })]),
    sel.el,
  ]);
}
