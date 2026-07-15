/* ============================================================================
   VOLTCLAMP — Panel definitions (WS4)
   ----------------------------------------------------------------------------
   Declarative spec for every domain panel, bound to the EXACT `data` shapes
   confirmed by WS2 (cpu/gpu/charging/thermal) and WS3 (doze/wakelock/network/
   screen/bloat). Read by app.js via window.VC_PANELS.

   Row spec:
     { label, hint, value(ctx)->htmlString, available(ctx)->bool,
       control: { type:'select'|'slider'|'toggle'|'button',
                  action:string | (value)->actionId,
                  args:(value)->object,
                  value:(ctx)->initial | initial,
                  options:(ctx)->[{value,label}] | [{value,label}],
                  extreme: true | (value)->bool,       // red liability gate
                  confirm: {title,message,okText} | (value)->that | null,
                  disabled: bool, min,max,step,unit, format, okMsg:(v)->str } }
   ============================================================================ */
(function () {
  "use strict";

  var pick = (window.VC && window.VC.pick) || function (o, ks, f) {
    if (!o) return f;
    for (var i = 0; i < ks.length; i++) if (o[ks[i]] != null) return o[ks[i]];
    return f;
  };
  var esc = (window.VC && window.VC.esc) || function (s) { return String(s); };

  /* ---- formatting helpers ------------------------------------------------ */
  function n(v) { var x = Number(v); return isFinite(x) ? x : null; }

  function fFreqK(khz) {
    var v = n(khz);
    if (v == null) return "—";
    if (v >= 1000000) return (v / 1e6).toFixed(2) + " GHz";
    if (v >= 1000) return Math.round(v / 1000) + " MHz";
    return v + " kHz";
  }
  // GPU frequencies are integer MHz (WS1 frozen shape).
  function fFreqMHz(mhz) {
    var v = n(mhz);
    if (v == null) return "—";
    if (v >= 1000) return (v / 1000).toFixed(2) + " GHz";
    return Math.round(v) + " MHz";
  }
  function fTempMc(mc) {
    var v = n(mc);
    if (v == null) return "—";
    return (v / 1000).toFixed(1) + " °C";
  }
  function fCurrentUa(ua) {
    var v = n(ua);
    if (v == null) return "—";
    return Math.round(v / 1000) + " mA";
  }
  function fTimeMs(ms) {
    var v = n(ms);
    if (v == null) return "";
    var s = Math.round(v / 1000);
    if (s < 60) return s + "s held";
    var m = Math.round(s / 60);
    if (m < 60) return m + "m held";
    return (m / 60).toFixed(1) + "h held";
  }
  function cur(str) { return "<strong>" + esc(str) + "</strong>"; }

  // A row that reports itself unavailable (whole-domain not supported).
  function naRow(label) {
    return { label: label, available: function () { return false; } };
  }

  /* ---- inline icon set (Lucide-style, single stroke) --------------------- */
  function svg(paths) {
    return (
      '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" ' +
      'stroke-linecap="round" stroke-linejoin="round">' + paths + "</svg>"
    );
  }
  var ICON = {
    cpu: svg('<rect x="7" y="7" width="10" height="10" rx="1"/><path d="M9 2v3M15 2v3M9 19v3M15 19v3M2 9h3M2 15h3M19 9h3M19 15h3"/>'),
    gpu: svg('<rect x="3" y="6" width="18" height="12" rx="2"/><circle cx="9" cy="12" r="2.5"/><path d="M15 10h3M15 14h3"/>'),
    charging: svg('<rect x="2" y="7" width="16" height="10" rx="2"/><path d="M22 10v4"/><path d="M10 9l-2 3h3l-2 3"/>'),
    thermal: svg('<path d="M14 14.76V4a2 2 0 1 0-4 0v10.76a4 4 0 1 0 4 0z"/>'),
    doze: svg('<path d="M21 12.8A8.5 8.5 0 1 1 11.2 3a6.5 6.5 0 0 0 9.8 9.8z"/>'),
    wakelock: svg('<rect x="4" y="10" width="16" height="10" rx="2"/><path d="M8 10V7a4 4 0 0 1 8 0v3"/>'),
    network: svg('<path d="M2 9a15 15 0 0 1 20 0M5 12.5a10 10 0 0 1 14 0M8.5 16a5 5 0 0 1 7 0"/><circle cx="12" cy="19.5" r=".6" fill="currentColor"/>'),
    screen: svg('<rect x="5" y="2" width="14" height="20" rx="2.5"/><path d="M11 18h2"/>'),
    bloat: svg('<path d="M3 6h18M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2M6 6l1 14a2 2 0 0 0 2 2h6a2 2 0 0 0 2-2l1-14"/>'),
  };

  /* ======================================================================
     CPU
     ====================================================================== */
  var CPU = {
    id: "cpu", title: "CPU", icon: ICON.cpu,
    statusAction: "cpu.status",
    aux: ["cpu.get_governors", "cpu.get_freqs", "cpu.get_cores"],
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("CPU scaling")];

      var govs = pick(ctx.aux["cpu.get_governors"], ["governors"], []) || [];
      var freqData = ctx.aux["cpu.get_freqs"] || {};
      var freqs = pick(freqData, ["available"], []) || [];
      var freqOpts = freqs.map(function (f) { return { value: String(f), label: fFreqK(f) }; });
      var coreData = ctx.aux["cpu.get_cores"] || {};
      var cores = pick(coreData, ["cores"], []) || [];
      var online = pick(coreData, ["onlineCores"], s.onlineCores);
      var total = pick(coreData, ["totalCores"], s.totalCores);

      var rows = [
        {
          label: "Governor",
          value: function () { return cur(s.governor || "—"); },
          available: function () { return govs.length > 0; },
          control: {
            type: "select", action: "cpu.set_governor",
            value: s.governor, options: govs,
            args: function (v) { return { governor: v }; },
            okMsg: function (v) { return "governor → " + v; },
          },
        },
        {
          label: "Max frequency",
          value: function () { return cur(fFreqK(s.maxFreq)); },
          available: function () { return freqOpts.length > 0; },
          control: {
            type: "select", action: "cpu.set_max_freq",
            value: String(s.maxFreq), options: freqOpts,
            args: function (v) { return { freq: Number(v) }; },
            okMsg: function (v) { return "max → " + fFreqK(v); },
          },
        },
        {
          label: "Min frequency",
          value: function () { return cur(fFreqK(s.minFreq)); },
          available: function () { return freqOpts.length > 0; },
          control: {
            type: "select", action: "cpu.set_min_freq",
            value: String(s.minFreq), options: freqOpts,
            args: function (v) { return { freq: Number(v) }; },
            okMsg: function (v) { return "min → " + fFreqK(v); },
          },
        },
        {
          label: "Online cores",
          value: function () { return cur(online) + " / " + (total != null ? total : "—"); },
        },
      ];

      cores.forEach(function (c) {
        rows.push({
          label: "Core " + c.id,
          hint: c.canOffline ? "" : "always on",
          value: function () { return c.online ? "online" : "offline"; },
          control: c.canOffline
            ? {
                type: "toggle", action: "cpu.set_core", value: !!c.online,
                args: function (v) { return { core: c.id, online: v ? 1 : 0 }; },
                okMsg: function (v) { return "core " + c.id + " " + (v ? "online" : "offline"); },
              }
            : undefined,
        });
      });
      return rows;
    },
  };

  /* ======================================================================
     GPU
     ====================================================================== */
  var GPU = {
    id: "gpu", title: "GPU", icon: ICON.gpu,
    statusAction: "gpu.status",
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("GPU scaling")];
      var govs = pick(s, ["governors"], []) || [];
      var avail = pick(s, ["availableFreqs", "available"], []) || [];
      var freqOpts = avail.map(function (f) { return { value: String(f), label: fFreqMHz(f) }; });

      var rows = [
        {
          label: "Governor",
          value: function () { return cur(s.governor || "—"); },
          available: function () { return govs.length > 0; },
          control: {
            type: "select", action: "gpu.set_governor",
            value: s.governor, options: govs,
            args: function (v) { return { governor: v }; },
            okMsg: function (v) { return "governor → " + v; },
          },
        },
        {
          label: "Max frequency",
          value: function () { return cur(fFreqMHz(s.maxFreq)); },
          available: function () { return freqOpts.length > 0; },
          control: {
            type: "select", action: "gpu.set_max_freq",
            value: String(s.maxFreq), options: freqOpts,
            args: function (v) { return { freq: Number(v) }; },
            okMsg: function (v) { return "max → " + fFreqMHz(v); },
          },
        },
        {
          label: "Min frequency",
          value: function () { return cur(fFreqMHz(s.minFreq)); },
          available: function () { return freqOpts.length > 0; },
          control: {
            type: "select", action: "gpu.set_min_freq",
            value: String(s.minFreq), options: freqOpts,
            args: function (v) { return { freq: Number(v) }; },
            okMsg: function (v) { return "min → " + fFreqMHz(v); },
          },
        },
        {
          label: "Current frequency",
          value: function () { return cur(fFreqMHz(s.curFreq)); },
        },
      ];
      if (s.load != null) {
        rows.push({ label: "GPU load", value: function () { return cur(s.load + " %"); } });
      }
      return rows;
    },
  };

  /* ======================================================================
     CHARGING
     ====================================================================== */
  var CHARGING = {
    id: "charging", title: "Charging", icon: ICON.charging,
    statusAction: "charging.status",
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("Charging control")];
      return [
        { label: "Battery level", value: function () { return cur((s.level != null ? s.level : "—") + " %"); } },
        {
          label: "Charge limit", hint: "cap state of charge",
          value: function () { return cur(s.limit != null ? s.limit + " %" : "off"); },
          available: function () { return !!s.limitSupported; },
          control: {
            type: "slider", min: 40, max: 100, step: 5,
            value: s.limit != null ? s.limit : 100, unit: "%",
            action: "charging.set_limit",
            args: function (v) { return { limit: Number(v) }; },
            okMsg: function (v) { return "limit → " + v + "%"; },
          },
        },
        {
          label: "Fast charge", hint: "higher current, more heat",
          value: function () { return s.fastcharge == null ? "—" : s.fastcharge ? "on" : "off"; },
          available: function () { return !!s.fastchargeSupported; },
          control: {
            type: "toggle", value: !!s.fastcharge,
            action: "charging.set_fastcharge",
            args: function (v) { return { enable: v ? true : false }; },
            extreme: function (v) { return v === 1 || v === true; },
            okMsg: function (v) { return "fast charge " + (v ? "on" : "off"); },
          },
        },
        {
          label: "Current ceiling",
          value: function () { return cur(fCurrentUa(s.currentMax)); },
          available: function () { return s.currentMax != null; },
        },
        {
          label: "Reset charging", hint: "restore defaults",
          control: {
            type: "button", text: "Reset", action: "charging.reset",
            args: function () { return {}; }, okMsg: function () { return "charging reset"; },
          },
        },
      ];
    },
  };

  /* ======================================================================
     THERMAL
     ====================================================================== */
  var THERMAL = {
    id: "thermal", title: "Thermal", icon: ICON.thermal, extreme: true,
    statusAction: "thermal.status",
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("Thermal control")];
      var profiles = pick(s, ["profiles"], []) || [];
      var zones = pick(s, ["zones"], []) || [];
      var hottest = null;
      zones.forEach(function (z) {
        var t = n(z.temp);
        if (t != null && (hottest == null || t > hottest)) hottest = t;
      });

      var rows = [
        {
          label: "Thermal profile", hint: '"aggressive" relaxes throttling',
          value: function () { return cur(s.profile || "managed by profile"); },
          available: function () { return profiles.length > 0; },
          control: {
            type: "select", action: "thermal.set_profile",
            value: s.profile, options: profiles,
            args: function (v) { return { profile: v }; },
            extreme: function (v) { return v === "aggressive"; },
            okMsg: function (v) { return "profile → " + v; },
          },
        },
      ];
      if (hottest != null) {
        rows.push({ label: "Hottest zone", value: function () { return cur(fTempMc(hottest)); } });
      }
      rows.push({
        label: "Reset thermal", hint: "restore defaults",
        control: {
          type: "button", text: "Reset", action: "thermal.reset",
          args: function () { return {}; }, okMsg: function () { return "thermal reset"; },
        },
      });
      return rows;
    },
  };

  /* ======================================================================
     DOZE
     ====================================================================== */
  var DOZE = {
    id: "doze", title: "Doze", icon: ICON.doze,
    statusAction: "doze.status",
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("Doze control")];
      return [
        {
          label: "Aggressive doze", hint: "enter idle faster",
          value: function () { return s.aggressive ? "on" : "off"; },
          control: {
            type: "toggle", value: !!s.aggressive, action: "doze.set_aggressive",
            args: function (v) { return { enabled: v ? true : false }; },
            okMsg: function (v) { return "aggressive doze " + (v ? "on" : "off"); },
          },
        },
        { label: "Idle state", value: function () { return cur(s.idleState || "unknown"); } },
        {
          label: "Force idle now", hint: "drop to deep idle",
          available: function () { return !!s.forceIdleSupported; },
          control: {
            type: "button", text: "Force idle", action: "doze.force_idle",
            args: function () { return {}; }, okMsg: function () { return "forced idle"; },
          },
        },
        {
          label: "Reset doze",
          control: {
            type: "button", text: "Reset", action: "doze.reset",
            args: function () { return {}; }, okMsg: function () { return "doze reset"; },
          },
        },
      ];
    },
  };

  /* ======================================================================
     WAKELOCK
     ====================================================================== */
  var WAKELOCK = {
    id: "wakelock", title: "Wakelock", icon: ICON.wakelock, cardClass: "panel--list",
    statusAction: "wakelock.status",
    aux: ["wakelock.list"],
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("Wakelock control")];
      var rows = [
        { label: "Blocked wakelocks", value: function () { return cur(s.blockedCount != null ? s.blockedCount : 0); } },
      ];
      if (s.kernelWakelockSupported === false) {
        rows.push({ label: "Kernel wakelocks", available: function () { return false; } });
        return rows;
      }
      var list = pick(ctx.aux["wakelock.list"], ["wakelocks"], []) || [];
      if (!list.length) {
        rows.push({ label: "No active wakelocks", value: function () { return "—"; } });
        return rows;
      }
      list.slice(0, 60).forEach(function (wl) {
        rows.push({
          label: wl.name,
          hint: fTimeMs(wl.timeMs),
          value: function () { return wl.blocked ? "blocked" : wl.active ? "active" : "idle"; },
          control: {
            type: "toggle", value: !!wl.blocked,
            action: function (v) { return v ? "wakelock.block" : "wakelock.unblock"; },
            args: function () { return { name: wl.name }; },
            okMsg: function (v) { return (v ? "blocked " : "unblocked ") + wl.name; },
          },
        });
      });
      return rows;
    },
  };

  /* ======================================================================
     NETWORK
     ====================================================================== */
  var NETWORK = {
    id: "network", title: "Network", icon: ICON.network,
    statusAction: "network.status",
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("Network control")];
      var rows = [
        {
          label: "Screen-off data", hint: "cut mobile data when idle",
          value: function () { return s.screenoffData ? "on" : "off"; },
          control: {
            type: "toggle", value: !!s.screenoffData, action: "network.set_screenoff_data",
            args: function (v) { return { enabled: v ? true : false }; },
            okMsg: function (v) { return "screen-off data " + (v ? "on" : "off"); },
          },
        },
        {
          label: "Screen-off radios", hint: "wifi + data off when idle",
          value: function () { return s.screenoffRadios ? "on" : "off"; },
          control: {
            type: "toggle", value: !!s.screenoffRadios, action: "network.set_screenoff_radios",
            args: function (v) { return { wifi: v ? true : false, data: v ? true : false }; },
            okMsg: function (v) { return "screen-off radios " + (v ? "on" : "off"); },
          },
        },
      ];
      (pick(s, ["radios"], []) || []).forEach(function (r) {
        rows.push({ label: r.type + " radio", value: function () { return r.on ? "on" : "off"; } });
      });
      rows.push({
        label: "Reset network",
        control: {
          type: "button", text: "Reset", action: "network.reset",
          args: function () { return {}; }, okMsg: function () { return "network reset"; },
        },
      });
      return rows;
    },
  };

  /* ======================================================================
     SCREEN
     ====================================================================== */
  function resolutionOptions(res) {
    // res.available is a single physical "WxH" string; derive downscale presets.
    var phys = res && res.available;
    if (!phys || typeof phys !== "string" || phys.indexOf("x") < 0) {
      return res && res.value ? [{ value: res.value, label: res.value }] : [];
    }
    var parts = phys.toLowerCase().split("x");
    var w = Number(parts[0]), h = Number(parts[1]);
    if (!isFinite(w) || !isFinite(h)) return [{ value: phys, label: phys }];
    var scales = [
      { s: 1, tag: " (native)" },
      { s: 0.83, tag: "" },
      { s: 0.67, tag: "" },
      { s: 0.5, tag: "" },
    ];
    var seen = {};
    var opts = [];
    scales.forEach(function (sc) {
      var sw = Math.round((w * sc.s) / 2) * 2;
      var sh = Math.round((h * sc.s) / 2) * 2;
      var key = sw + "x" + sh;
      if (seen[key]) return;
      seen[key] = 1;
      opts.push({ value: key, label: sw + "×" + sh + sc.tag });
    });
    return opts;
  }

  var SCREEN = {
    id: "screen", title: "Screen", icon: ICON.screen, extreme: true,
    statusAction: "screen.status",
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("Screen control")];
      var refresh = s.refresh || {};
      var res = s.resolution || {};
      var bri = s.brightness || {};
      var briMax = bri.max || 255;

      return [
        {
          label: "Refresh rate",
          value: function () { return cur(refresh.value != null ? refresh.value + " Hz" : "—"); },
          available: function () { return !!refresh.supported && (refresh.available || []).length > 0; },
          control: {
            type: "select", action: "screen.set_refresh",
            value: String(refresh.value),
            options: (refresh.available || []).map(function (r) { return { value: String(r), label: r + " Hz" }; }),
            args: function (v) { return { rate: Number(v) }; },
            okMsg: function (v) { return "refresh → " + v + "Hz"; },
          },
        },
        {
          label: "Resolution", hint: "downscaling is aggressive",
          value: function () { return cur(res.value || "—"); },
          available: function () { return !!res.supported && resolutionOptions(res).length > 0; },
          control: {
            type: "select", action: "screen.set_resolution",
            value: res.value, options: resolutionOptions(res),
            args: function (v) {
              var p = String(v).toLowerCase().split("x");
              return { width: Number(p[0]), height: Number(p[1]) };
            },
            extreme: true,
            okMsg: function (v) { return "resolution → " + v; },
          },
        },
        {
          label: "Brightness",
          value: function () {
            if (bri.value == null) return "—";
            return cur(Math.round((bri.value / briMax) * 100) + " %") + " (" + bri.value + "/" + briMax + ")";
          },
          available: function () { return !!bri.supported; },
          control: {
            type: "slider", min: 0, max: briMax, step: Math.max(1, Math.round(briMax / 51)),
            value: bri.value != null ? bri.value : 0,
            format: function (v) { return Math.round((v / briMax) * 100) + " %"; },
            action: "screen.set_brightness",
            args: function (v) { return { value: Number(v) }; },
            okMsg: function (v) { return "brightness → " + Math.round((v / briMax) * 100) + "%"; },
          },
        },
        {
          label: "Reset screen", hint: "restore refresh / resolution",
          control: {
            type: "button", text: "Reset", action: "screen.reset",
            args: function () { return {}; }, okMsg: function () { return "screen reset"; },
          },
        },
      ];
    },
  };

  /* ======================================================================
     BLOAT
     ====================================================================== */
  var BLOAT = {
    id: "bloat", title: "Bloat", icon: ICON.bloat, cardClass: "panel--list",
    statusAction: "bloat.status",
    aux: ["bloat.list"],
    rows: function (ctx) {
      var s = ctx.status || {};
      if (s.supported === false) return [naRow("Package control")];
      var rows = [
        { label: "Disabled packages", value: function () { return cur(s.disabledCount != null ? s.disabledCount : 0); } },
      ];
      var pkgs = pick(ctx.aux["bloat.list"], ["packages"], []) || [];
      if (!pkgs.length) {
        rows.push({ label: "No candidate packages", value: function () { return "—"; } });
        return rows;
      }
      pkgs.slice(0, 80).forEach(function (p) {
        rows.push({
          label: p.label || p.pkg,
          hint: p.safe === false ? "protected" : "",
          value: function () { return p.disabled ? "disabled" : "enabled"; },
          control: {
            type: "toggle",
            value: !p.disabled, // checked = enabled
            disabled: p.safe === false, // C7-protected → cannot disable
            action: function (v) { return v ? "bloat.enable" : "bloat.disable"; },
            args: function () { return { package: p.pkg }; },
            confirm: function (v) {
              return v
                ? null
                : {
                    title: "Disable package",
                    message: "Disable " + (p.pkg) + "? It will be force-stopped and hidden until you re-enable it here.",
                    okText: "Disable",
                  };
            },
            okMsg: function (v) { return (v ? "enabled " : "disabled ") + p.pkg; },
          },
        });
      });
      return rows;
    },
  };

  window.VC_PANELS = [CPU, GPU, CHARGING, THERMAL, DOZE, WAKELOCK, NETWORK, SCREEN, BLOAT];
})();
