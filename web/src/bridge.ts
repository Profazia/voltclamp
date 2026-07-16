/* ============================================================================
 * VoltClamp — root bridge (THE only file that imports `kernelsu`).
 *
 * SECURITY (THREAT-MODEL M1 / B1 / S6):
 *  - Uses spawn("vc", argv[]) exclusively — NEVER exec(interpolated string).
 *  - Every dynamic argv token is allowlist-encoded ^[A-Za-z0-9._:/-]{1,64}$
 *    and HARD-REJECTED (throw, no native call) on failure. Central choke point.
 *  - Structured payloads travel via the VC_BODY_JSON env var (options.env),
 *    a structured map passed to the native spawner — never concatenated into a
 *    shell string, never a UI-named file path (M2). `vc` strict-JSON-parses it.
 *
 * A MOCK bridge activates when no host `ksu` global is present (browser dev /
 * Reviewer). It reads web/src/fixtures/*.json and simulates 1 Hz telemetry so
 * the whole UI is exercisable fully offline.
 * ==========================================================================*/

import { spawn, toast as ksuToast, listPackages as ksuListPackages } from "kernelsu";

import capsFixture from "./fixtures/caps.json";
import telemetryFixture from "./fixtures/telemetry.json";
import cpuFixture from "./fixtures/cpu.json";
import gpuFixture from "./fixtures/gpu.json";
import chargeFixture from "./fixtures/charge.json";
import thermalFixture from "./fixtures/thermal.json";
import screenFixture from "./fixtures/screen.json";
import netFixture from "./fixtures/net.json";
import batteryFixture from "./fixtures/battery.json";
import miuiFixture from "./fixtures/miui.json";
import wakelockFixture from "./fixtures/wakelock.json";
import drainFixture from "./fixtures/drain.json";
import profilesFixture from "./fixtures/profiles.json";
import automationFixture from "./fixtures/automation.json";

/** Verbatim M1 token allowlist. */
export const TOKEN_RE = /^[A-Za-z0-9._:/-]{1,64}$/;

/** Env var `vc` reads structured JSON bodies from (BE_1 transport). */
const BODY_ENV = "VC_BODY_JSON";

/** Default per-invocation timeout (ms). Reads are fast; guards a hung host. */
const DEFAULT_TIMEOUT_MS = 15_000;

export type HostKind = "kernelsu" | "mmrl" | "apatch" | "mock";

export interface RunOptions {
  /** Structured JSON body → delivered via VC_BODY_JSON env var. */
  body?: unknown;
  /** Override the invocation timeout (ms). */
  timeoutMs?: number;
}

export interface RunResult {
  stdout: string;
  stderr: string;
  code: number;
}

/** Error thrown at the bridge layer BEFORE any native call (M1 encode reject
 *  and transport failures). vc.ts wraps these into a typed VcError. */
export class BridgeError extends Error {
  constructor(
    public readonly code: string,
    message: string,
  ) {
    super(message);
    this.name = "BridgeError";
  }
}

export interface Bridge {
  readonly kind: HostKind;
  /** Run `vc <argv...>`, returning raw stdout/stderr/exit-code. */
  run(argv: string[], opts?: RunOptions): Promise<RunResult>;
  /** Installed packages of the given type (KernelSU host API). */
  listPackages(type: string): Promise<string[]>;
  /** Native toast (best-effort; no-op if unavailable). */
  toast(message: string): void;
}

/* --------------------------------------------------------------------------
 * M1: validate every argv token before it can reach the native spawner.
 * ------------------------------------------------------------------------*/
function assertArgvSafe(argv: string[]): void {
  if (!Array.isArray(argv) || argv.length === 0) {
    throw new BridgeError("encode_rejected", "empty argv");
  }
  for (const tok of argv) {
    if (typeof tok !== "string" || !TOKEN_RE.test(tok)) {
      throw new BridgeError(
        "encode_rejected",
        `argv token rejected by allowlist encode: ${JSON.stringify(tok)}`,
      );
    }
  }
}

/* --------------------------------------------------------------------------
 * Host detection. The `kernelsu` shim targets a global `ksu` object; MMRL /
 * WebUI-X and APatch expose the same surface (or their own marker). We only
 * fall back to the mock when NO usable host bridge is present.
 * ------------------------------------------------------------------------*/
interface KsuGlobal {
  spawn?: unknown;
  mmrl?: unknown;
}
function detectHost(): HostKind {
  const w = globalThis as unknown as {
    ksu?: KsuGlobal;
    mmrl?: unknown;
    $webuix?: unknown;
    apatch?: unknown;
  };
  const ksu = w.ksu;
  if (ksu && typeof ksu.spawn === "function") {
    if (w.mmrl || w.$webuix || ksu.mmrl) return "mmrl";
    if (w.apatch) return "apatch";
    return "kernelsu";
  }
  return "mock";
}

/* ==========================================================================
 * REAL BRIDGE — spawn("vc", argv), stream stdout to a buffer, resolve on exit.
 * ========================================================================*/
class HostBridge implements Bridge {
  constructor(public readonly kind: HostKind) {}

  run(argv: string[], opts: RunOptions = {}): Promise<RunResult> {
    assertArgvSafe(argv);
    const env: Record<string, string> = {};
    if (opts.body !== undefined) {
      env[BODY_ENV] = JSON.stringify(opts.body);
    }
    const timeoutMs = opts.timeoutMs ?? DEFAULT_TIMEOUT_MS;

    return new Promise<RunResult>((resolve, reject) => {
      let stdout = "";
      let stderr = "";
      let settled = false;
      let timer: ReturnType<typeof setTimeout> | undefined;

      const finish = (fn: () => void) => {
        if (settled) return;
        settled = true;
        if (timer) clearTimeout(timer);
        fn();
      };

      try {
        const child = spawn("vc", argv, { env });
        child.stdout.on("data", (d: string) => {
          stdout += d;
        });
        child.stderr.on("data", (d: string) => {
          stderr += d;
        });
        child.on("exit", (code: number) => {
          finish(() => resolve({ stdout, stderr, code: Number(code) || 0 }));
        });
        child.on("error", (err: unknown) => {
          finish(() =>
            reject(new BridgeError("bridge_unavailable", String(err))),
          );
        });
        timer = setTimeout(() => {
          finish(() =>
            reject(
              new BridgeError(
                "internal",
                `vc ${argv[0]} timed out after ${timeoutMs}ms`,
              ),
            ),
          );
        }, timeoutMs);
      } catch (err) {
        finish(() =>
          reject(new BridgeError("bridge_unavailable", String(err))),
        );
      }
    });
  }

  async listPackages(type: string): Promise<string[]> {
    try {
      const res = ksuListPackages(type);
      return Array.isArray(res) ? res : [];
    } catch {
      return [];
    }
  }

  toast(message: string): void {
    try {
      ksuToast(message);
    } catch {
      /* best-effort; ignore if host lacks toast */
    }
  }
}

/* ==========================================================================
 * MOCK BRIDGE — fixture-backed, fully offline. Keeps a small in-memory state
 * so set/save/delete are reflected on subsequent reads, and synthesizes a live
 * telemetry frame on every `telemetry` call so polling shows motion.
 * ========================================================================*/
type Json = Record<string, unknown>;

function clone<T>(v: T): T {
  return JSON.parse(JSON.stringify(v)) as T;
}

class MockBridge implements Bridge {
  readonly kind: HostKind = "mock";

  private caps = clone(capsFixture) as Json;
  private cpu = clone(cpuFixture) as Json;
  private gpu = clone(gpuFixture) as Json;
  private charge = clone(chargeFixture) as Json;
  private thermal = clone(thermalFixture) as Json;
  private screen = clone(screenFixture) as Json;
  private net = clone(netFixture) as Json;
  private battery = clone(batteryFixture) as Json;
  private miui = clone(miuiFixture) as Json;
  private wakelock = clone(wakelockFixture) as { name: string; active: boolean; blocked: boolean }[];
  private drain = clone(drainFixture) as unknown[];
  private profiles = clone(profilesFixture) as string[];
  private automation = clone(automationFixture) as Json;
  private profileBodies = new Map<string, unknown>();
  private activeProfile: string | null = null;
  private tick = 0;

  private mockPkgs = [
    "com.android.chrome",
    "com.google.android.youtube",
    "com.whatsapp",
    "com.spotify.music",
    "com.instagram.android",
    "org.telegram.messenger",
    "com.reddit.frontpage",
    "com.android.vending",
    "com.google.android.gms",
    "com.netflix.mediaclient",
  ];

  async run(argv: string[], opts: RunOptions = {}): Promise<RunResult> {
    // Enforce the SAME M1 encode gate in the mock so dev catches violations.
    assertArgvSafe(argv);
    // Small latency so loading states are visible in dev.
    await delay(80);
    try {
      const data = this.dispatch(argv, opts);
      return { stdout: JSON.stringify({ ok: true, data }), stderr: "", code: 0 };
    } catch (err) {
      if (err instanceof MockErr) {
        return {
          stdout: JSON.stringify({
            ok: false,
            errno: err.errno,
            error: err.code,
            message: err.message,
          }),
          stderr: "",
          code: err.errno,
        };
      }
      throw err;
    }
  }

  async listPackages(type: string): Promise<string[]> {
    await delay(40);
    if (type === "system") return ["com.android.vending", "com.google.android.gms"];
    if (type === "user") {
      return this.mockPkgs.filter(
        (p) => p !== "com.android.vending" && p !== "com.google.android.gms",
      );
    }
    return [...this.mockPkgs];
  }

  toast(message: string): void {
    console.info("[mock toast]", message);
  }

  private dispatch(argv: string[], opts: RunOptions): unknown {
    const [cmd, a1, a2] = argv;
    switch (cmd) {
      case "--api":
        return { contract: 1 };
      case "caps":
        return this.caps;
      case "get":
        return this.getDomain(a1);
      case "set":
        return this.setKey(a1, a2);
      case "telemetry":
      case "telemetry-stream":
        return this.synthTelemetry();
      case "drain":
        return this.drain;
      case "list-profiles":
        return this.profiles;
      case "apply-profile":
        this.requireProfile(a1);
        this.activeProfile = a1;
        this.applyProfileToState(a1);
        return null;
      case "save-profile": {
        this.requireName(a1);
        this.profileBodies.set(a1, opts.body ?? { version: 1, settings: {} });
        if (!this.profiles.includes(a1)) this.profiles.push(a1);
        return null;
      }
      case "delete-profile":
        this.requireProfile(a1);
        this.profiles = this.profiles.filter((p) => p !== a1);
        this.profileBodies.delete(a1);
        if (this.activeProfile === a1) this.activeProfile = null;
        return null;
      case "app":
        return null; // freeze/unfreeze/hibernate succeed silently in the mock
      case "wakelock": {
        const wl = this.wakelock.find((w) => w.name === a2);
        if (wl) wl.blocked = a1 === "block";
        return null;
      }
      case "net": {
        const set = new Set((this.net.restricted as string[]) ?? []);
        if (a1 === "restrict") set.add(a2);
        else set.delete(a2);
        this.net.restricted = [...set];
        return null;
      }
      case "doze":
        this.net.doze = a1 === "on" ? "on" : "off";
        return null;
      case "automation-get":
        return this.automation;
      case "automation-set":
        this.automation = (opts.body as Json) ?? this.automation;
        return null;
      case "panic-reset":
        this.resetState();
        return null;
      default:
        throw new MockErr(2, "bad_subcommand", `unknown subcommand: ${cmd}`);
    }
  }

  private getDomain(domain: string): unknown {
    switch (domain) {
      case "cpu":
        return this.cpu;
      case "gpu":
        return this.gpu;
      case "charge":
        return this.charge;
      case "thermal":
        return this.thermal;
      case "screen":
        return this.screen;
      case "net":
        return this.net;
      case "battery":
        return this.battery;
      case "miui":
        return this.miui;
      case "wakelock":
        return this.wakelock;
      case "caps":
        return this.caps;
      case "profile":
        return { active: this.activeProfile, available: [...this.profiles] };
      case "all":
        return {
          cpu: this.cpu,
          gpu: this.gpu,
          charge: this.charge,
          thermal: this.thermal,
          screen: this.screen,
          net: this.net,
          battery: this.battery,
        };
      default:
        throw new MockErr(3, "bad_arg", `unknown domain: ${domain}`);
    }
  }

  /** Reflect a subset of `set` writes into mock state so the UI shows change. */
  private setKey(key: string, value: string): null {
    if (!key || value === undefined) {
      throw new MockErr(4, "bad_arity", "set needs <key> <value>");
    }
    const policies = (this.cpu.policies as Json[]) ?? [];
    if (key === "cpu.maxfreq" && policies[0]) policies[0].maxFreq = Number(value);
    else if (key === "cpu.minfreq" && policies[0]) policies[0].minFreq = Number(value);
    else if (key === "cpu.governor") for (const p of policies) p.governor = value;
    else if (key.startsWith("cpu.online.")) {
      const n = key.slice("cpu.online.".length);
      (this.cpu.online as Record<string, number>)[n] = value === "1" ? 1 : 0;
    } else if (key === "gpu.maxfreq") this.gpu.maxFreq = Number(value);
    else if (key === "gpu.governor") this.gpu.governor = value;
    else if (key === "charge.limit") {
      (this.charge.limit as Json).percent = Number(value);
    } else if (key === "charge.bypass") {
      (this.charge.bypass as Json).active = value === "1";
    } else if (key === "thermal.profile") this.thermal.profile = value;
    else if (key === "screen.brightness") {
      (this.screen.brightness as Json).value = Number(value);
    } else if (key === "screen.refresh") {
      (this.screen.refresh as Json).value = Number(value);
    } else if (key === "screen.resolution") {
      (this.screen.resolution as Json).value = value;
    } else if (key === "miui.thermal_profile") {
      (this.miui.thermal_profile as Json).value = Number(value);
    } else if (key === "miui.speed_mode") {
      (this.miui.speed_mode as Json).value = Number(value);
    } else if (key === "miui.power_5g_save") {
      (this.miui.power_5g_save as Json).value = Number(value);
    }
    return null;
  }

  private applyProfileToState(name: string): void {
    const body = this.profileBodies.get(name) as
      | { settings?: Record<string, string> }
      | undefined;
    if (!body?.settings) return;
    for (const [k, v] of Object.entries(body.settings)) {
      try {
        this.setKey(k, v);
      } catch {
        /* ignore unknown keys in mock */
      }
    }
  }

  private resetState(): void {
    this.cpu = clone(cpuFixture) as Json;
    this.gpu = clone(gpuFixture) as Json;
    this.charge = clone(chargeFixture) as Json;
    this.thermal = clone(thermalFixture) as Json;
    this.screen = clone(screenFixture) as Json;
    this.net = clone(netFixture) as Json;
    this.miui = clone(miuiFixture) as Json;
    this.wakelock = clone(wakelockFixture) as { name: string; active: boolean; blocked: boolean }[];
    this.activeProfile = null;
  }

  private requireName(name: string): void {
    if (!name || !/^[A-Za-z0-9_-]{1,32}$/.test(name)) {
      throw new MockErr(3, "bad_arg", `invalid profile name: ${name}`);
    }
  }

  private requireProfile(name: string): void {
    this.requireName(name);
    if (!this.profiles.includes(name)) {
      throw new MockErr(2, "bad_arg", `no such profile: ${name}`);
    }
  }

  /** Synthesize a live telemetry frame from the base fixture with drift. */
  private synthTelemetry(): unknown {
    this.tick += 1;
    const base = clone(telemetryFixture) as Json;
    const t = this.tick;
    const wave = (amp: number, period: number, phase = 0) =>
      amp * Math.sin((t / period) * Math.PI * 2 + phase);

    const battery = base.battery as Json;
    const charging = String(battery.status) === "Charging";
    const baseMa = charging ? 1450 : -520;
    battery.currentMa = Math.round(baseMa + wave(charging ? 180 : 120, 11));
    battery.voltageMv = Math.round(4180 + wave(35, 17));
    battery.tempC = round1(31.5 + wave(1.8, 23) + (charging ? 1.5 : 0));
    battery.powerW = round1(
      (Math.abs(battery.currentMa as number) * (battery.voltageMv as number)) / 1e6,
    ) * (charging ? 1 : -1);

    const cpu = base.cpu as Json;
    for (const p of (cpu.policies as Json[]) ?? []) {
      const lo = 400;
      const hi = p.id === 0 ? 1800 : 2400;
      p.curFreqMhz = Math.round(
        (lo + hi) / 2 + wave((hi - lo) / 2, 7 + (p.id as number), (p.id as number)),
      );
    }
    const gpu = base.gpu as Json | undefined;
    if (gpu) gpu.curFreqMhz = Math.round(500 + wave(280, 9));

    const thermal = base.thermal as Json | undefined;
    if (thermal) {
      for (const z of (thermal.zones as Json[]) ?? []) {
        z.tempC = round1(38 + wave(4, 19, z.id as number) + (charging ? 2 : 0));
      }
    }
    base.t = Math.floor(Date.now() / 1000);
    return base;
  }
}

class MockErr extends Error {
  constructor(
    public readonly errno: number,
    public readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

function delay(ms: number): Promise<void> {
  return new Promise((r) => setTimeout(r, ms));
}
function round1(n: number): number {
  return Math.round(n * 10) / 10;
}

/* ==========================================================================
 * Singleton — chosen once at module load.
 * ========================================================================*/
const hostKind = detectHost();
export const bridge: Bridge =
  hostKind === "mock" ? new MockBridge() : new HostBridge(hostKind);

export function getHostKind(): HostKind {
  return bridge.kind;
}
