/* ============================================================================
 * VoltClamp — typed `vc` façade (CONTRACTS §5).
 *
 * Parses the §3 envelope, throws a typed VcError on ok:false (carrying errno +
 * machine code), and exposes the exact surface FE_2 consumes. All dynamic
 * tokens are allowlist-encoded in bridge.run (M1); this layer never builds
 * command strings.
 * ==========================================================================*/

import { bridge, BridgeError } from "./bridge";
import type {
  AutomationConfig,
  Caps,
  Domain,
  DomainPayloadMap,
  DrainEntry,
  ProfileBody,
  ProfileInfo,
  TelemetrySample,
  VcEnvelope,
  VcErrorCode,
  WakelockEntry,
} from "./types";

/** The contract version this UI is built against (THREAT-MODEL S4). */
export const EXPECTED_CONTRACT = 1;

/** Typed error thrown when `vc` returns ok:false or the transport fails. */
export class VcError extends Error {
  constructor(
    public readonly errno: number,
    public readonly code: VcErrorCode | string,
    message: string,
  ) {
    super(message);
    this.name = "VcError";
  }
}

/** Parse a single §3 envelope from raw stdout; throw VcError on failure. */
function parseEnvelope<T>(res: { stdout: string; stderr: string; code: number }): T {
  let env: VcEnvelope<T>;
  try {
    env = JSON.parse(res.stdout.trim()) as VcEnvelope<T>;
  } catch {
    throw new VcError(
      res.code || 1,
      "parse_error",
      `vc emitted non-JSON output${res.stderr ? `: ${truncate(res.stderr)}` : ""}`,
    );
  }
  if (env && env.ok === true) return env.data;
  if (env && env.ok === false) {
    throw new VcError(env.errno ?? res.code ?? 1, env.error ?? "internal", env.message ?? "vc error");
  }
  throw new VcError(res.code || 1, "parse_error", "vc envelope missing 'ok'");
}

function truncate(s: string, n = 160): string {
  return s.length > n ? `${s.slice(0, n)}…` : s;
}

/** Run a subcommand and parse its envelope; normalizes bridge errors. */
async function call<T>(
  argv: string[],
  opts?: { body?: unknown; timeoutMs?: number },
): Promise<T> {
  let res;
  try {
    res = await bridge.run(argv, opts);
  } catch (err) {
    if (err instanceof BridgeError) {
      throw new VcError(1, err.code, err.message);
    }
    throw new VcError(1, "internal", String(err));
  }
  return parseEnvelope<T>(res);
}

/* --------------------------------------------------------------------------
 * The typed surface (CONTRACTS §5).
 * ------------------------------------------------------------------------*/

/** `vc get <domain>` — typed by domain via DomainPayloadMap. */
export function vcGet<D extends Domain>(domain: D): Promise<DomainPayloadMap[D]> {
  return call<DomainPayloadMap[D]>(["get", domain]);
}

/** `vc set <key> <value>`. Value must already be a string (never a raw path). */
export function vcSet(key: string, value: string): Promise<void> {
  return call<void>(["set", key, value]);
}

export function vcApplyProfile(name: string): Promise<void> {
  return call<void>(["apply-profile", name]);
}

/** Body delivered via VC_BODY_JSON env var (bridge transport). */
export function vcSaveProfile(name: string, body: ProfileBody): Promise<void> {
  return call<void>(["save-profile", name], { body });
}

export function vcListProfiles(): Promise<string[]> {
  return call<string[]>(["list-profiles"]);
}

export function vcDeleteProfile(name: string): Promise<void> {
  return call<void>(["delete-profile", name]);
}

/** `vc get profile` — active boot pointer + available names. */
export function vcGetProfileInfo(): Promise<ProfileInfo> {
  return call<ProfileInfo>(["get", "profile"]);
}

export function vcApp(
  action: "freeze" | "unfreeze" | "hibernate",
  pkg: string,
): Promise<void> {
  return call<void>(["app", action, pkg]);
}

export function vcWakelock(action: "block" | "unblock", name: string): Promise<void> {
  return call<void>(["wakelock", action, name]);
}

export function vcNet(action: "restrict" | "allow", pkg: string): Promise<void> {
  return call<void>(["net", action, pkg]);
}

export function vcDoze(state: "on" | "off"): Promise<void> {
  return call<void>(["doze", state]);
}

export function vcPanicReset(): Promise<void> {
  return call<void>(["panic-reset"], { timeoutMs: 30_000 });
}

export function getCaps(): Promise<Caps> {
  return call<Caps>(["caps"]);
}

export function getDrain(): Promise<DrainEntry[]> {
  return call<DrainEntry[]>(["drain"], { timeoutMs: 30_000 });
}

/** One-shot telemetry frame. */
export function vcTelemetry(): Promise<TelemetrySample> {
  return call<TelemetrySample>(["telemetry"]);
}

/** Detected kernel wakelocks for the block/unblock UI (`vc get wakelock`, BE_3).
 *  Returns [] when unsupported/unparseable — panel handles empty gracefully. */
export function getWakelocks(): Promise<WakelockEntry[]> {
  return call<WakelockEntry[]>(["get", "wakelock"]);
}

export function vcAutomationGet(): Promise<AutomationConfig> {
  return call<AutomationConfig>(["automation-get"]);
}

export function vcAutomationSet(cfg: AutomationConfig): Promise<void> {
  return call<void>(["automation-set"], { body: cfg });
}

/** KernelSU host installed-package listing. */
export function listPackages(type: "user" | "system" | "all"): Promise<string[]> {
  return bridge.listPackages(type);
}

/** `vc --api` → contract version. Must match EXPECTED_CONTRACT (S4). */
export async function apiVersion(): Promise<number> {
  const data = await call<{ contract: number }>(["--api"]);
  return data.contract;
}

/**
 * Subscribe to 1 Hz telemetry. Implemented as a cancelable poll of the
 * side-effect-free `vc telemetry` read (THREAT-MODEL S3): the WebUI spawn
 * bridge exposes no process-kill primitive, so streaming `telemetry-stream`
 * would leak a privileged child on unsubscribe — polling is the safe, exact
 * "poll fallback" the contract sanctions. Fires immediately, then every
 * `intervalMs`. Returns an unsubscribe function.
 */
export function subscribeTelemetry(
  cb: (s: TelemetrySample) => void,
  onError?: (e: VcError) => void,
  intervalMs = 1000,
): () => void {
  let stopped = false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let inFlight = false;

  const poll = async () => {
    if (stopped || inFlight) return;
    inFlight = true;
    try {
      const s = await vcTelemetry();
      if (!stopped) cb(s);
    } catch (err) {
      if (!stopped && onError) {
        onError(err instanceof VcError ? err : new VcError(1, "internal", String(err)));
      }
    } finally {
      inFlight = false;
      if (!stopped) timer = setTimeout(poll, intervalMs);
    }
  };

  void poll();

  return () => {
    stopped = true;
    if (timer) clearTimeout(timer);
  };
}
