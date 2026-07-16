/* ============================================================================
 * VoltClamp — shared TypeScript types (FE_1 owns; FE_2 imports).
 * These mirror the `data` payloads of the §3 JSON envelope emitted by `vc`.
 * Additions are coordinated across the FE seam via ask_peer.
 * ==========================================================================*/

/** Read domains accepted by `vc get <domain>` (THREAT-MODEL §2.4). */
export type Domain =
  | "cpu"
  | "gpu"
  | "charge"
  | "thermal"
  | "battery"
  | "screen"
  | "net"
  | "miui"
  | "wakelock"
  | "caps"
  | "profile"
  | "all";

/** A single cpufreq policy group (GKI `policyN` or legacy `cpuN`), as reported
 *  by `vc caps`. */
export interface CpuPolicy {
  /** Numeric policy id (e.g. 0). */
  id: number;
  /** CPU core indices governed by this policy. */
  cpus: number[];
  /** `scaling_available_governors`. */
  governors: string[];
  /** `scaling_available_frequencies` in kHz, ascending. */
  frequencies: number[];
  /** Current `scaling_min_freq` (kHz). */
  minFreq?: number;
  /** Current `scaling_max_freq` (kHz). */
  maxFreq?: number;
}

/** Authoritative capability map produced by `vc caps` (THREAT-MODEL §3.4).
 *  Field names mirror BE_1's raw `data` payload verbatim (no transform). */
export interface Caps {
  /** Contract version the shell reports (must match the UI's expected value). */
  version: number;
  /** `uname -m` architecture string. */
  arch: string;
  cpu: {
    supported: boolean;
    /** Whether per-core online toggling is available. */
    onlineControl: boolean;
    policies: CpuPolicy[];
  };
  gpu: {
    supported: boolean;
    governors: string[];
    /** Available GPU frequencies (kHz), ascending. */
    frequencies: number[];
  };
  charge: {
    supported: boolean;
    /** Charge-limit node present. */
    limit: boolean;
    /** input_suspend / bypass node present (guarded feature). */
    bypass: boolean;
    /** Charge-current control node present. */
    current: boolean;
    /** Basename of the vendor node backing the feature (informational). */
    node?: string | null;
    /** Hard safety clamp bounds for the limit % — [40, 100] (M8). */
    limitRange?: [number, number];
  };
  thermal: {
    supported: boolean;
    /** Cooling-device control present. */
    cooling: boolean;
    /** Selectable thermal profile names (never a "fully-disabled" option). */
    profiles: string[];
  };
  screen: {
    supported: boolean;
    refresh: { supported: boolean; modes: number[] }; // Hz
    resolution: { supported: boolean; modes: string[] }; // "1080x2400"
    brightness: { supported: boolean; min: number; max: number };
  };
  net: { supported: boolean; mechanism: "netpolicy" | "iptables" | "none"; doze: boolean };
  battery: { supported: boolean };
  profiles: { supported: boolean };
  /** HyperOS/MIUI settings-backed features (BE_3 hook shape: supported + key list). */
  miui: { supported: boolean; keys: string[] };
  /** Kernel wakelock block/unblock support + detected count. */
  wakelock: { supported: boolean; count?: number };
}

/** Feature keys understood by CapsService.isSupported(). */
export type Feature =
  | "cpu.freq"
  | "cpu.governor"
  | "cpu.online"
  | "gpu.freq"
  | "gpu.governor"
  | "charge.limit"
  | "charge.bypass"
  | "thermal.profile"
  | "screen.refresh"
  | "screen.resolution"
  | "screen.brightness"
  | "net.restrict"
  | "net.doze"
  | "battery"
  | "drain"
  | "profiles"
  | "miui.thermalProfile"
  | "wakelock";

/** Current frequency/governor for one cpufreq policy in a telemetry frame. */
export interface TelemetryCpuPolicy {
  /** Numeric policy id (e.g. 0). */
  id: number;
  /** Current frequency in MHz (already converted by `vc`). */
  curFreqMhz: number;
  governor: string;
}

/** One 1 Hz telemetry frame (`vc telemetry` / `vc telemetry-stream`).
 *  Field names mirror BE_1's raw `data` payload verbatim (no transform). */
export interface TelemetrySample {
  /** Device epoch time in SECONDS. */
  t: number;
  battery: {
    /** Charge level %. */
    capacity: number;
    /** Raw power_supply status, e.g. "Charging"|"Discharging"|"Full"|"Not charging"|"Unknown". */
    status: string;
    /** Raw battery health string; omitted if unavailable. */
    health?: string;
    /** Instantaneous current in mA (signed: + charging, − discharging). */
    currentMa: number;
    /** Terminal voltage in mV. */
    voltageMv: number;
    /** Battery temperature in °C (one decimal). */
    tempC: number;
    /** Derived power in W, sign follows currentMa (one decimal). */
    powerW: number;
  };
  cpu: {
    /** Per-policy current frequency + governor. */
    policies: TelemetryCpuPolicy[];
    /** Indices of currently-online CPU cores. */
    online: number[];
  };
  /** Omitted entirely when GPU is unsupported. */
  gpu?: { curFreqMhz: number; governor: string };
  /** Thermal zones; may be an empty array. */
  thermal?: { zones: { name: string; tempC: number }[] };
}

/** Per-app battery attribution entry (`vc drain`, BE_3 — flat array, desc by mahEstimate). */
export interface DrainEntry {
  /** Resolved package name, or a synthetic uid label ("uid:1000"). Never null. */
  pkg: string;
  /** Integer uid. */
  uid: number;
  /** Share of total estimated drain, 0–100, one decimal. */
  drainPct: number;
  /** Estimated mAh consumed since last full charge, one decimal. */
  mahEstimate: number;
}

/** Profile body persisted/applied by `vc save-profile` / `apply-profile`.
 *  Delivered to `vc` via the `VC_BODY_JSON` env var (BE_1 transport). */
export interface ProfileBody {
  version: number;
  /** Optional; the argv <name> is authoritative. */
  name?: string;
  /** Map of `set` key → value STRING, e.g. { "cpu.maxfreq": "1804800" }. */
  settings: Record<string, string>;
}

/** Weekday tokens used by automation schedules. */
export type Weekday = "mon" | "tue" | "wed" | "thu" | "fri" | "sat" | "sun";

/** A time-of-day schedule that applies a profile (BE_3 schema). */
export interface AutomationSchedule {
  id: string;
  /** Profile name to apply. */
  profile: string;
  /** "HH:MM" 24h local time. */
  time: string;
  /** Days the schedule fires; omitted = every day. */
  days?: Weekday[];
  enabled?: boolean;
}

/** Event-driven trigger that applies a profile after a delay (BE_3 schema). */
export interface AutomationTrigger {
  id: string;
  /** Event kind, e.g. "screen-off" | "screen-on" | ... */
  event: string;
  /** Debounce/delay before applying, seconds. */
  delaySec: number;
  /** Profile name to apply. */
  profile: string;
  enabled?: boolean;
}

/** Automation daemon config (`automation.json`, owned by BE_3 — authoritative). */
export interface AutomationConfig {
  version?: number;
  /** Master on/off for the automation daemon. */
  enabled: boolean;
  schedules: AutomationSchedule[];
  triggers: AutomationTrigger[];
}

/** `vc get profile` payload — active boot pointer + available names. */
export interface ProfileInfo {
  active: string | null;
  available: string[];
}

/* --- Per-domain `vc get <domain>` current-state payloads (FROZEN with BE_2) --
 * These carry the LIVE current values the UI uses to initialize controls.
 * Available option lists (availFreqs/availGovernors/profiles) also live here so
 * panels can populate selectors without cross-referencing caps.
 * Unit conventions: all freqs kHz; charge battery temp deci-°C; thermal zone
 * temps milli-°C; charge current µA. `online` is an object map incl. offline. */

export interface CpuGetPolicy {
  id: number;
  cpus: number[];
  /** Current frequency (kHz). */
  curFreq: number;
  /** Current scaling_min_freq (kHz). */
  minFreq: number;
  /** Current scaling_max_freq (kHz). */
  maxFreq: number;
  governor: string;
  /** scaling_available_frequencies (kHz), ascending. */
  availFreqs: number[];
  /** scaling_available_governors. */
  availGovernors: string[];
}
export interface CpuGet {
  supported: boolean;
  layout: "policy" | "percpu";
  policies: CpuGetPolicy[];
  /** Map coreIdx → 0|1 (includes offline cores). */
  online: Record<string, 0 | 1>;
  /** Whether per-core hotplug is supported at all. */
  onlineControl: boolean;
}

export interface GpuGet {
  supported: boolean;
  /** Current frequency (kHz). */
  curFreq?: number;
  minFreq?: number;
  maxFreq?: number;
  governor?: string;
  availFreqs?: number[];
  availGovernors?: string[];
}

export interface ChargeGet {
  supported: boolean;
  limit: { supported: boolean; percent: number; min: number; max: number };
  bypass: {
    supported: boolean;
    active: boolean;
    /** Epoch (seconds) when the watchdog auto-reverts bypass; 0 = inactive. */
    deadlineEpoch?: number;
    watchdogSec?: number;
    reason?: string;
  };
  /** Charge-current control; µA units when supported. */
  current: { supported: boolean; microAmp?: number; maxMicroAmp?: number };
  battery: {
    /** Battery temperature in deci-°C (÷10 for °C). */
    tempDeciC: number;
    capacity: number;
    status: string;
    health?: string;
  };
}

export interface ThermalZone {
  id: number;
  type: string;
  /** Zone temperature in milli-°C (÷1000 for °C). */
  tempMilliC: number;
  mode: string;
}
export interface ThermalGet {
  supported: boolean;
  profile: string;
  profiles: string[];
  floorEnforced: boolean;
  relaxedActive: boolean;
  zones: ThermalZone[];
}

/** `vc get screen` (FROZEN with BE_3). Nested; each sub-feature self-gates. */
export interface ScreenGet {
  brightness: { available: boolean; value: number | null; min: number; max: number }; // raw backlight units
  refresh: { available: boolean; value: number | null; supported: number[] }; // Hz; value 0/null = auto
  resolution: { available: boolean; value: string | null; supported: string[] }; // "WxH"
}

/** `vc get net` (FROZEN with BE_3). */
export interface NetGet {
  mechanism: "netpolicy" | "iptables" | "none";
  available: boolean;
  doze: "on" | "off" | "unknown";
  /** Best-effort list of currently-restricted pkgs; may be empty/non-exhaustive. */
  restricted: string[];
}

/** `vc get battery` — the telemetry battery block (owned by BE_1). */
export type BatteryGet = TelemetrySample["battery"];

/** `vc get miui` (BE_3; HyperOS/MIUI settings-backed keys — bounded enums).
 *  set keys: miui.thermal_profile (0–3), miui.speed_mode (0|1), miui.power_5g_save (0|1). */
export interface MiuiEnumKey {
  available: boolean;
  value: number | null;
  supported: number[];
}
export interface MiuiGet {
  /** 0=Default(stock), 1=Performance, 2=Balanced, 3=Power Save (vendor-approx). */
  thermal_profile: MiuiEnumKey;
  speed_mode: MiuiEnumKey;
  power_5g_save: MiuiEnumKey;
}

/** One detected kernel wakelock (`vc get wakelock`, BE_3). */
export interface WakelockEntry {
  name: string;
  /** Whether the wakelock is currently held/active. */
  active: boolean;
  /** Whether the user has blocked it. */
  blocked: boolean;
}

/** Map of `Domain` → its `vc get` payload type (for typed vcGet). */
export interface DomainPayloadMap {
  cpu: CpuGet;
  gpu: GpuGet;
  charge: ChargeGet;
  thermal: ThermalGet;
  battery: BatteryGet;
  screen: ScreenGet;
  net: NetGet;
  miui: MiuiGet;
  wakelock: WakelockEntry[];
  caps: Caps;
  profile: ProfileInfo;
  all: Record<string, unknown>;
}

/** The §3 success/failure envelope every `vc` invocation prints. */
export type VcEnvelope<T = unknown> =
  | { ok: true; data: T }
  | { ok: false; errno: number; error: string; message: string };

/** Stable machine error codes (THREAT-MODEL §3). */
export type VcErrorCode =
  | "bad_subcommand"
  | "bad_arity"
  | "bad_arg"
  | "out_of_range"
  | "unsupported"
  | "not_allowlisted"
  | "parse_error"
  | "traversal"
  | "battery_fault"
  | "disabled"
  | "internal"
  // client-side codes:
  | "encode_rejected"
  | "bridge_unavailable"
  | "contract_mismatch";
