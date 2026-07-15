/* ============================================================================
   VOLTCLAMP — Control Panel core (WS4)
   ----------------------------------------------------------------------------
   Talks to the engine ONLY through WS1's platform.js `exec(actionId, args)`.
   In a plain browser with no root bridge, platform.js swaps in mock-ksu.js and
   returns fixtures, so this whole UI renders + round-trips with zero device.

   This file is the FRAMEWORK: exec adapter, toast/feedback, the Extreme gate
   modal, the profile switcher + schedule toggle, and a declarative panel
   renderer. The per-domain panel definitions live in app-panels.js and are read
   from window.VC_PANELS.
   ============================================================================ */
(function () {
  "use strict";

  /* ------------------------------------------------------------------ *
   * 0. exec adapter — normalize however WS1's platform.js exposes exec  *
   * ------------------------------------------------------------------ */
  function resolveExec() {
    if (typeof window.exec === "function") return window.exec.bind(window);
    if (window.platform && typeof window.platform.exec === "function") {
      return window.platform.exec.bind(window.platform);
    }
    if (window.VOLTCLAMP && typeof window.VOLTCLAMP.exec === "function") {
      return window.VOLTCLAMP.exec.bind(window.VOLTCLAMP);
    }
    return null;
  }

  const NO_BRIDGE = {
    ok: false,
    code: 50,
    data: null,
    error: "No root bridge available. Open inside the KernelSU / MMRL manager.",
  };

  /**
   * Single choke point for every engine call. Always resolves to a normalized
   * envelope {ok,code,data,error} — never throws — so the UI never sees a raw
   * rejection or a stack trace.
   */
  async function exec(actionId, args) {
    const fn = resolveExec();
    if (!fn) return { ...NO_BRIDGE };
    try {
      const res = await fn(actionId, args || {});
      if (res && typeof res === "object" && "ok" in res && "code" in res) {
        return {
          ok: !!res.ok,
          code: typeof res.code === "number" ? res.code : res.ok ? 0 : 45,
          data: res.data ?? null,
          error: res.error ?? null,
        };
      }
      // A bridge that returned something un-enveloped — treat as opaque success/failure.
      return { ok: !!res, code: res ? 0 : 45, data: res ?? null, error: null };
    } catch (err) {
      return {
        ok: false,
        code: 50,
        data: null,
        error: "Bridge call failed. The engine could not be reached.",
      };
    }
  }

  /* ------------------------------------------------------------------ *
   * 1. tiny DOM + format helpers                                        *
   * ------------------------------------------------------------------ */
  const $ = (sel, root) => (root || document).querySelector(sel);
  const $$ = (sel, root) => Array.from((root || document).querySelectorAll(sel));

  function el(tag, attrs, children) {
    const node = document.createElement(tag);
    if (attrs) {
      for (const [k, v] of Object.entries(attrs)) {
        if (v == null || v === false) continue;
        if (k === "class") node.className = v;
        else if (k === "html") node.innerHTML = v;
        else if (k === "text") node.textContent = v;
        else if (k === "dataset") Object.assign(node.dataset, v);
        else if (k.startsWith("on") && typeof v === "function") {
          node.addEventListener(k.slice(2).toLowerCase(), v);
        } else if (v === true) node.setAttribute(k, "");
        else node.setAttribute(k, v);
      }
    }
    if (children != null) {
      (Array.isArray(children) ? children : [children]).forEach((c) => {
        if (c == null) return;
        node.appendChild(typeof c === "string" ? document.createTextNode(c) : c);
      });
    }
    return node;
  }

  const esc = (s) =>
    String(s)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");

  // Read a value from a data object trying several candidate keys.
  function pick(obj, keys, fallback) {
    if (!obj || typeof obj !== "object") return fallback;
    for (const k of keys) {
      if (obj[k] != null) return obj[k];
    }
    return fallback;
  }

  function fmt(value, unit) {
    if (value == null || value === "") return "—";
    return unit ? `${value} ${unit}` : String(value);
  }

  /* ------------------------------------------------------------------ *
   * 2. Toast + inline feedback                                          *
   * ------------------------------------------------------------------ */
  const toastHost = $("#toasts");
  function toast(msg, kind) {
    kind = kind || "info";
    const node = el("div", { class: `toast toast--${kind}`, role: "status" }, [
      el("span", { class: `dot dot--${kind}` }),
      el("span", { class: "toast__msg", text: msg }),
    ]);
    toastHost.appendChild(node);
    const life = kind === "danger" ? 6000 : 4000;
    setTimeout(() => {
      node.classList.add("is-leaving");
      setTimeout(() => node.remove(), 240);
    }, life);
  }

  // Map an engine envelope to a {kind, msg} for user-facing feedback.
  function envelopeFeedback(env, okMsg) {
    if (env.ok && env.code === 0) return { kind: "success", msg: okMsg || "Applied." };
    if (env.code === 44)
      return { kind: "warning", msg: env.error || "Not supported on this device." };
    if (env.code === 60)
      return { kind: "danger", msg: "Extreme action needs confirmation first." };
    if (env.code === 50)
      return { kind: "warning", msg: env.error || "No root bridge — running in preview." };
    return { kind: "danger", msg: env.error || `Action failed (code ${env.code}).` };
  }

  /* ------------------------------------------------------------------ *
   * 3. Extreme gate modal                                               *
   * ------------------------------------------------------------------ */
  const Extreme = (function () {
    const scrim = $("#extreme-modal");
    const actionCode = $("#extreme-action");
    const confirmToggle = $("#extreme-confirm");
    const applyBtn = $("#extreme-apply");
    const cancelBtn = $("#extreme-cancel");
    let resolver = null;
    let lastFocus = null;

    function close(result) {
      scrim.hidden = true;
      document.removeEventListener("keydown", onKey);
      confirmToggle.checked = false;
      applyBtn.disabled = true;
      if (lastFocus && lastFocus.focus) lastFocus.focus();
      const r = resolver;
      resolver = null;
      if (r) r(result);
    }

    function onKey(e) {
      if (e.key === "Escape") close({ confirmed: false });
      if (e.key === "Tab") trapFocus(e);
    }

    function trapFocus(e) {
      const focusables = $$(
        'button:not([disabled]), input:not([disabled]), [tabindex]:not([tabindex="-1"])',
        scrim
      ).filter((n) => n.offsetParent !== null);
      if (!focusables.length) return;
      const first = focusables[0];
      const last = focusables[focusables.length - 1];
      if (e.shiftKey && document.activeElement === first) {
        e.preventDefault();
        last.focus();
      } else if (!e.shiftKey && document.activeElement === last) {
        e.preventDefault();
        first.focus();
      }
    }

    confirmToggle.addEventListener("change", () => {
      applyBtn.disabled = !confirmToggle.checked;
    });
    cancelBtn.addEventListener("click", () => close({ confirmed: false }));
    applyBtn.addEventListener("click", () => {
      if (!confirmToggle.checked) return;
      close({ confirmed: true });
    });
    scrim.addEventListener("mousedown", (e) => {
      if (e.target === scrim) close({ confirmed: false });
    });

    /**
     * Present the gate for an extreme action label. Resolves {confirmed:bool}.
     */
    function request(actionLabel) {
      return new Promise((resolve) => {
        resolver = resolve;
        lastFocus = document.activeElement;
        actionCode.textContent = actionLabel;
        confirmToggle.checked = false;
        applyBtn.disabled = true;
        scrim.hidden = false;
        document.addEventListener("keydown", onKey);
        setTimeout(() => confirmToggle.focus(), 40);
      });
    }

    return { request };
  })();

  /* ------------------------------------------------------------------ *
   * 3b. Neutral confirm dialog (non-extreme, still consequential)       *
   * ------------------------------------------------------------------ */
  function confirmDialog(opts) {
    if (typeof opts === "string") opts = { message: opts };
    opts = opts || {};
    return new Promise((resolve) => {
      const prevFocus = document.activeElement;
      let done = false;
      const finish = (val) => {
        if (done) return;
        done = true;
        document.removeEventListener("keydown", onKey);
        scrim.classList.add("is-closing");
        scrim.remove();
        if (prevFocus && prevFocus.focus) prevFocus.focus();
        resolve(val);
      };
      const onKey = (e) => {
        if (e.key === "Escape") finish(false);
      };
      const okBtn = el(
        "button",
        { type: "button", class: "btn btn--primary" },
        opts.okText || "Confirm"
      );
      const cancelBtn = el(
        "button",
        { type: "button", class: "btn btn--ghost" },
        opts.cancelText || "Cancel"
      );
      okBtn.addEventListener("click", () => finish(true));
      cancelBtn.addEventListener("click", () => finish(false));
      const modal = el("div", { class: "modal", role: "alertdialog", "aria-modal": "true" }, [
        el("div", { class: "modal__body" }, [
          el("h2", { class: "modal__title", style: "margin-bottom:8px" }, opts.title || "Confirm"),
          el("p", { class: "modal__action-line", style: "margin-bottom:0" }, opts.message || "Are you sure?"),
        ]),
        el("div", { class: "modal__foot" }, [cancelBtn, okBtn]),
      ]);
      modal.style.borderColor = "var(--border-strong)";
      modal.style.boxShadow = "var(--shadow-3)";
      const scrim = el("div", { class: "modal-scrim", role: "presentation" }, modal);
      scrim.addEventListener("mousedown", (e) => {
        if (e.target === scrim) finish(false);
      });
      document.body.appendChild(scrim);
      document.addEventListener("keydown", onKey);
      setTimeout(() => okBtn.focus(), 40);
    });
  }

  /* ------------------------------------------------------------------ *
   * 4. Global runtime state                                             *
   * ------------------------------------------------------------------ */
  const state = {
    activeProfile: null,
    profiles: [],
    scheduleEnabled: false,
    extremeConfirmed: false,
    bridge: "unknown", // "native" | "mock" | "none"
  };

  /* ------------------------------------------------------------------ *
   * 5. Extreme-confirm persistence helper                               *
   * ------------------------------------------------------------------ */
  // Ensure settings.extremeConfirmed is true before an extreme call is sent.
  // Shows the gate; on accept, persists via system.settings_set (WS1) so the
  // engine will honor confirm:1. Returns true when the caller may proceed.
  async function ensureExtremeConfirmed(actionLabel) {
    const { confirmed } = await Extreme.request(actionLabel);
    if (!confirmed) return false;
    if (!state.extremeConfirmed) {
      const env = await exec("system.settings_set", { extremeConfirmed: true });
      if (env.ok) {
        state.extremeConfirmed = true;
      } else {
        // Non-fatal for the mock, but surface it honestly.
        toast(
          env.error || "Could not persist confirmation; sending confirm inline.",
          "warning"
        );
      }
    }
    return true;
  }

  /* ------------------------------------------------------------------ *
   * 6. Profile switcher + schedule toggle                               *
   * ------------------------------------------------------------------ */
  const switcherHost = $("#profile-switcher");
  const scheduleToggle = $("#schedule-toggle");

  function renderSwitcher() {
    switcherHost.innerHTML = "";
    if (!state.profiles.length) {
      switcherHost.appendChild(
        el("span", { class: "status-text", text: "no profiles" })
      );
      return;
    }
    state.profiles.forEach((p) => {
      const active = p.id === state.activeProfile;
      const btn = el(
        "button",
        {
          type: "button",
          class: "segmented__btn",
          "aria-pressed": active ? "true" : "false",
          "data-id": p.id,
          "data-extreme": p.extreme ? "true" : "false",
        },
        [el("span", { class: "seg-dot", "aria-hidden": "true" }), p.label || p.id]
      );
      btn.addEventListener("click", () => applyProfile(p, btn));
      switcherHost.appendChild(btn);
    });
  }

  async function applyProfile(p, btn) {
    if (p.id === state.activeProfile) return;

    let args = { id: p.id };
    if (p.extreme) {
      const ok = await ensureExtremeConfirmed(`profile.apply · ${p.label || p.id}`);
      if (!ok) return;
      args.confirm = 1;
    }

    // optimistic busy state
    $$(".segmented__btn", switcherHost).forEach((b) => (b.disabled = true));
    const prevLabel = btn.innerHTML;
    btn.innerHTML = "";
    btn.appendChild(el("span", { class: "spinner" }));

    const env = await exec("profile.apply", args);
    $$(".segmented__btn", switcherHost).forEach((b) => (b.disabled = false));

    if (env.ok) {
      state.activeProfile = p.id;
      renderSwitcher();
      toast(`Profile applied: ${p.label || p.id}`, p.extreme ? "danger" : "success");
      // Re-sync every panel — a profile changes many domains at once.
      Panels.refreshAll();
    } else {
      btn.innerHTML = prevLabel;
      const fb = envelopeFeedback(env, "");
      toast(fb.msg, fb.kind);
    }
  }

  async function loadProfiles() {
    const [listEnv, activeEnv] = await Promise.all([
      exec("profile.list", {}),
      exec("profile.get_active", {}),
    ]);

    if (listEnv.ok && listEnv.data) {
      const arr = pick(listEnv.data, ["profiles"], []);
      state.profiles = (Array.isArray(arr) ? arr : []).map((p) => ({
        id: p.id,
        label: p.label || p.id,
        extreme: !!p.extreme,
      }));
    }
    if (activeEnv.ok && activeEnv.data) {
      state.activeProfile = pick(activeEnv.data, ["activeProfile", "id"], null);
    }
    if (!state.profiles.length) {
      // graceful fallback so the switcher is never empty/broken
      state.profiles = [
        { id: "balanced", label: "Balanced", extreme: false },
        { id: "battery", label: "Battery", extreme: false },
        { id: "extreme", label: "Extreme", extreme: true },
      ];
    }
    if (!state.activeProfile) state.activeProfile = state.profiles[0].id;
    renderSwitcher();
  }

  async function loadSchedule() {
    const env = await exec("profile.schedule_get", {});
    if (env.ok && env.data) {
      state.scheduleEnabled = !!pick(env.data, ["enabled"], false);
    }
    scheduleToggle.checked = state.scheduleEnabled;
    scheduleToggle.disabled = false;
  }

  scheduleToggle.addEventListener("change", async () => {
    const desired = scheduleToggle.checked;
    scheduleToggle.disabled = true;
    const env = await exec("profile.schedule_set", { enabled: desired });
    scheduleToggle.disabled = false;
    if (env.ok) {
      state.scheduleEnabled = desired;
      toast(desired ? "Scheduling enabled." : "Scheduling disabled.", "success");
    } else {
      scheduleToggle.checked = state.scheduleEnabled; // revert
      const fb = envelopeFeedback(env, "");
      toast(fb.msg, fb.kind);
    }
  });

  /* ------------------------------------------------------------------ *
   * 7. Panel renderer                                                   *
   * ------------------------------------------------------------------ */
  const Panels = (function () {
    const host = $("#panels");
    const instances = [];

    // ---- control builders ------------------------------------------------
    // Each returns { node, setBusy(bool) } and calls opts.onCommit(value) when
    // the user commits a change.
    function buildSelect(opts) {
      const sel = el("select", { class: "select", "aria-label": opts.label });
      (opts.options || []).forEach((o) => {
        const val = typeof o === "object" ? o.value : o;
        const lab = typeof o === "object" ? o.label : o;
        const opt = el("option", { value: val }, String(lab));
        if (String(val) === String(opts.value)) opt.selected = true;
        sel.appendChild(opt);
      });
      sel.disabled = !!opts.disabled;
      sel.addEventListener("change", () => opts.onCommit(sel.value, sel));
      return { node: sel, control: sel };
    }

    function buildSlider(opts) {
      const min = opts.min != null ? opts.min : 0;
      const max = opts.max != null ? opts.max : 100;
      const step = opts.step != null ? opts.step : 1;
      const val = opts.value != null ? opts.value : min;
      const input = el("input", {
        type: "range",
        class: "range" + (opts.danger ? " range--danger" : ""),
        min,
        max,
        step,
        value: val,
        "aria-label": opts.label,
      });
      const out = el("span", { class: "range__out" });
      const paint = (v) => {
        const pct = max === min ? 0 : ((v - min) / (max - min)) * 100;
        input.style.setProperty("--_pct", pct + "%");
        out.textContent = opts.format ? opts.format(v) : `${v}${opts.unit ? " " + opts.unit : ""}`;
      };
      paint(Number(val));
      input.disabled = !!opts.disabled;
      input.addEventListener("input", () => paint(Number(input.value)));
      input.addEventListener("change", () => opts.onCommit(Number(input.value), input));
      const wrap = el("div", { class: "range-wrap" }, [input, out]);
      return { node: wrap, control: input };
    }

    function buildToggle(opts) {
      const input = el("input", {
        type: "checkbox",
        role: "switch",
        "aria-label": opts.label,
      });
      input.checked = !!opts.value;
      input.disabled = !!opts.disabled;
      const wrap = el(
        "span",
        { class: "switch" + (opts.danger ? " switch--danger" : "") },
        [
          input,
          el("span", { class: "switch__track" }, el("span", { class: "switch__thumb" })),
        ]
      );
      input.addEventListener("change", () => opts.onCommit(input.checked ? 1 : 0, input));
      return { node: wrap, control: input };
    }

    function buildButton(opts) {
      const btn = el(
        "button",
        {
          type: "button",
          class:
            "btn btn--sm " +
            (opts.danger ? "btn-extreme" : opts.primary ? "btn--primary" : ""),
        },
        opts.text || "Apply"
      );
      btn.disabled = !!opts.disabled;
      btn.addEventListener("click", () => opts.onCommit(true, btn));
      return { node: btn, control: btn };
    }

    const builders = {
      select: buildSelect,
      slider: buildSlider,
      toggle: buildToggle,
      button: buildButton,
    };

    // ---- render a single value row ---------------------------------------
    function renderRow(panelInst, spec, ctx) {
      const available = spec.available ? spec.available(ctx) : true;
      const valueStr = spec.value ? spec.value(ctx) : null;

      const labelNode = el("span", { class: "row__label" }, [
        document.createTextNode(spec.label),
        spec.hint ? el("span", { class: "row__hint", text: spec.hint }) : null,
      ]);

      const ctype = spec.control && spec.control.type;
      const wide = ctype === "select" || ctype === "slider"; // full-width, 2nd line
      // readonly + toggle + button share one line; an unavailable row drops the
      // "not supported" note to its own full-width line for legibility.
      const inline = available && !wide;

      const valueNode = el("span", { class: "row__value mono" });
      if (valueStr != null && valueStr !== "") valueNode.innerHTML = valueStr;
      else if (!spec.control) valueNode.textContent = "—";

      const row = el("div", {
        class: "row" + (inline ? " row--inline" : ""),
        dataset: { available: String(available) },
      });
      row.appendChild(labelNode);
      row.appendChild(valueNode);

      if (!available) {
        row.appendChild(
          el("span", { class: "unavailable" }, [
            el("svg", {
              viewBox: "0 0 24 24",
              fill: "none",
              stroke: "currentColor",
              "stroke-width": "2",
              "aria-hidden": "true",
              html: '<path d="M4.9 4.9 19 19" stroke-linecap="round"/><circle cx="12" cy="12" r="9"/>',
            }),
            "not supported on this device",
          ])
        );
        return row;
      }

      if (spec.control) {
        const type = spec.control.type;
        const builder = builders[type];
        if (builder) {
          // `extreme` may be `true` (always) OR a function of the committed
          // value (e.g. fastcharge only when enabling, thermal only when
          // "aggressive"). Persistent red styling is used only for
          // always-extreme controls so we don't over-warn on a safe value.
          const alwaysExtreme = spec.control.extreme === true;
          const onCommit = async (value, controlEl) => {
            await commitAction(panelInst, spec, value, controlEl);
          };
          const built = builder(
            Object.assign({}, spec.control, {
              label: spec.label,
              value:
                spec.control.value != null
                  ? typeof spec.control.value === "function"
                    ? spec.control.value(ctx)
                    : spec.control.value
                  : undefined,
              options:
                typeof spec.control.options === "function"
                  ? spec.control.options(ctx)
                  : spec.control.options,
              onCommit,
              danger: alwaysExtreme || spec.control.danger,
            })
          );
          const controlWrap = el("div", { class: "row__control" }, built.node);
          row.appendChild(controlWrap);
          panelInst._controls.push(built.control);
        }
      }
      return row;
    }

    // Resolve whether a committed value triggers the extreme gate.
    function isExtremeFor(spec, value) {
      const e = spec.control.extreme;
      return typeof e === "function" ? !!e(value) : !!e;
    }

    // ---- commit an action through the engine -----------------------------
    async function commitAction(panelInst, spec, value, controlEl) {
      const args = spec.control.args ? spec.control.args(value) : {};
      const actionId =
        typeof spec.control.action === "function"
          ? spec.control.action(value)
          : spec.control.action;

      const isExtreme = isExtremeFor(spec, value);

      if (isExtreme) {
        const ok = await ensureExtremeConfirmed(actionId);
        if (!ok) {
          panelInst.refresh(); // restore control to server truth
          return;
        }
        args.confirm = 1;
      } else if (spec.control.confirm) {
        // Non-extreme but consequential (e.g. bloat.disable) — neutral confirm.
        const label =
          typeof spec.control.confirm === "function"
            ? spec.control.confirm(value)
            : spec.control.confirm;
        if (label) {
          const ok = await confirmDialog(label);
          if (!ok) {
            panelInst.refresh();
            return;
          }
        }
      }

      // busy
      if (controlEl) controlEl.disabled = true;
      panelInst.setResult(null);

      const env = await exec(actionId, args);
      if (controlEl) controlEl.disabled = false;

      const okMsg = spec.control.okMsg ? spec.control.okMsg(value) : "Applied.";
      const fb = envelopeFeedback(env, okMsg);
      panelInst.setResult({ kind: fb.kind, msg: fb.msg, env });

      if (env.ok) {
        toast(`${panelInst.spec.title}: ${okMsg}`, isExtreme ? "danger" : "success");
      } else {
        toast(fb.msg, fb.kind);
      }
      // Always re-read the panel so the mono values reflect the real state
      // (dry-run writes may not change hardware; code 44 must show unavailable).
      panelInst.refresh();
    }

    // ---- panel status dot -------------------------------------------------
    function statusDotFor(env) {
      if (!env) return { cls: "muted", text: "…" };
      if (env.code === 44) return { cls: "warning", text: "partial support" };
      if (env.code === 50) return { cls: "muted", text: "no bridge" };
      if (!env.ok) return { cls: "danger", text: "error" };
      return { cls: "success", text: "online" };
    }

    // ---- panel instance ---------------------------------------------------
    function makePanel(spec) {
      const iconWrap = el("span", {
        class: "panel__icon",
        "aria-hidden": "true",
        html: spec.icon || "",
      });
      const statusDot = el("span", { class: "dot dot--muted" });
      const statusText = el("span", { class: "status-text", text: "loading" });
      const head = el("div", { class: "panel__head" }, [
        iconWrap,
        el("h2", { class: "panel__title" }, spec.title),
        spec.extreme ? el("span", { class: "panel__badge" }, "extreme") : null,
        el("div", { class: "panel__status" }, [statusDot, statusText]),
      ]);
      const body = el("div", { class: "panel__body" });
      const resultLine = el("div", { class: "result", role: "status", hidden: true });
      const card = el(
        "article",
        {
          class: "panel" + (spec.cardClass ? " " + spec.cardClass : ""),
          dataset: { extreme: spec.extreme ? "true" : "false" },
        },
        [head, body]
      );

      const inst = {
        spec,
        card,
        body,
        _controls: [],
        setStatus(env) {
          const s = statusDotFor(env);
          statusDot.className = `dot dot--${s.cls}`;
          statusText.textContent = s.text;
        },
        setResult(r) {
          if (!r) {
            resultLine.hidden = true;
            return;
          }
          resultLine.className = `result result--${r.kind}`;
          resultLine.hidden = false;
          resultLine.innerHTML = "";
          resultLine.appendChild(el("span", { class: `dot dot--${r.kind}` }));
          resultLine.appendChild(document.createTextNode(r.msg));
        },
        showSkeleton() {
          body.innerHTML = "";
          for (let i = 0; i < 3; i++) {
            body.appendChild(el("div", { class: "skeleton" }));
            body.appendChild(el("div", { class: "skeleton skeleton--sm" }));
          }
        },
        async refresh() {
          this._controls = [];
          // gather status + any auxiliary actions the panel needs
          const actions = [spec.statusAction, ...(spec.aux || [])].filter(Boolean);
          const results = await Promise.all(actions.map((a) => exec(a, {})));
          const statusEnv = results[0] || { ok: false, code: 45, data: null };
          const ctx = { status: statusEnv.data || {}, env: statusEnv, aux: {} };
          (spec.aux || []).forEach((a, i) => {
            const e = results[i + 1];
            ctx.aux[a] = e && e.ok ? e.data : null;
          });
          this.setStatus(statusEnv);

          body.innerHTML = "";
          let rowSpecs = [];
          try {
            rowSpecs = spec.rows ? spec.rows(ctx, inst) : [];
          } catch (err) {
            rowSpecs = [];
          }

          if (!rowSpecs.length) {
            const msg =
              statusEnv.code === 50
                ? "No root bridge — preview only."
                : statusEnv.code === 44
                ? "Not supported on this device."
                : "No controls available.";
            body.appendChild(el("div", { class: "empty" }, msg));
          } else {
            const rows = el("div", { class: "rows" });
            rowSpecs.forEach((rs) => {
              if (!rs) return;
              // A row spec can itself be a raw DOM node (custom renderer).
              if (rs instanceof Node) rows.appendChild(rs);
              else rows.appendChild(renderRow(inst, rs, ctx));
            });
            body.appendChild(rows);
          }
          body.appendChild(resultLine);
        },
      };
      return inst;
    }

    function mount(specs) {
      host.innerHTML = "";
      instances.length = 0;
      specs.forEach((spec) => {
        const inst = makePanel(spec);
        instances.push(inst);
        host.appendChild(inst.card);
        inst.showSkeleton();
      });
      // stagger the initial loads a touch so it reads as "instruments booting"
      instances.forEach((inst, i) => {
        setTimeout(() => inst.refresh(), i * 45);
      });
    }

    function refreshAll() {
      instances.forEach((inst) => inst.refresh());
    }

    return { mount, refreshAll };
  })();

  /* ------------------------------------------------------------------ *
   * 8. Bridge / connection detection banner                             *
   * ------------------------------------------------------------------ */
  async function detectBridge() {
    const banner = $("#bridge-banner");
    const text = $("#bridge-banner-text");
    const foot = $("#foot-status");

    const hasReal = !!(
      (window.ksu && typeof window.ksu.exec === "function") ||
      window.__VOLTCLAMP_NATIVE_BRIDGE__
    );
    const isMock = !!(window.__MOCK_KSU__ || window.MOCK_KSU || window.__VC_MOCK__);

    const probe = await exec("system.probe", {});
    if (probe.code === 50) {
      state.bridge = "none";
      banner.className = "banner banner--warning";
      banner.hidden = false;
      text.innerHTML =
        "<strong>No root bridge detected.</strong> Open VOLTCLAMP inside the KernelSU / MMRL manager to control your device. Controls are shown for preview only.";
      foot.textContent = "bridge: none · preview";
      return;
    }

    // Bridge present. Decide native vs mock/preview from the strongest signal
    // available, in priority order, so a real device with a non-ksu bridge is
    // never mislabeled "preview":
    //   1. explicit dryrun flag in the probe payload (WS1's mock sets this)
    //   2. a known mock global installed by mock-ksu.js
    //   3. otherwise: a successful probe means a real engine answered → native
    const dryrunFlag =
      probe.data &&
      (probe.data.dryrun === true ||
        probe.data.DRYRUN === 1 ||
        probe.data.DRYRUN === "1" ||
        probe.data.mock === true);
    const dryrunExplicitlyOff =
      probe.data && (probe.data.dryrun === false || probe.data.DRYRUN === 0);

    const isPreview = dryrunFlag || (isMock && !dryrunExplicitlyOff);

    if (isPreview) {
      state.bridge = "mock";
      banner.className = "banner banner--info";
      banner.hidden = false;
      text.innerHTML =
        "<strong>Preview mode.</strong> Running against sample data (<code>DRYRUN=1</code>) — no writes reach hardware. Install the module and open it in your root manager to go live.";
      foot.textContent = "bridge: mock · DRYRUN=1";
    } else {
      state.bridge = "native";
      banner.hidden = true;
      foot.textContent = hasReal ? "bridge: native · live" : "bridge: engine · live";
    }
  }

  /* ------------------------------------------------------------------ *
   * 9. Boot                                                             *
   * ------------------------------------------------------------------ */
  async function boot() {
    // seed extremeConfirmed from settings so we don't re-prompt needlessly
    const settings = await exec("system.settings_get", {});
    if (settings.ok && settings.data) {
      state.extremeConfirmed = !!pick(settings.data, ["extremeConfirmed"], false);
      const sp = settings.data.schedule;
      if (sp && typeof sp.enabled === "boolean") state.scheduleEnabled = sp.enabled;
    }

    await detectBridge();
    await Promise.all([loadProfiles(), loadSchedule()]);

    const specs = window.VC_PANELS || [];
    if (!specs.length) {
      $("#panels").appendChild(
        el("div", { class: "empty" }, "No panels registered.")
      );
      return;
    }
    Panels.mount(specs);
  }

  // Expose a tiny shared API for the panels module (icons/helpers reuse).
  window.VC = { exec, el, esc, pick, fmt, toast };

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot);
  } else {
    boot();
  }
})();
