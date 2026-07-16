/* ============================================================================
 * VoltClamp — capability service (THREAT-MODEL §3.4 / M6, client side).
 *
 * Fetches `vc caps` once at boot and drives feature visibility across the UI.
 * Panels call isSupported(feature) to grey out controls the device can't do.
 * All ranges/options come from the device's own caps — the UI hardcodes none.
 * ==========================================================================*/

import { getCaps, apiVersion, EXPECTED_CONTRACT, VcError } from "./vc";
import type { Caps, Feature } from "./types";

export interface CapsService {
  /** Resolves once caps + api probe complete (success or safe-degrade). */
  readonly ready: Promise<void>;
  /** True once a caps map is available. */
  isReady(): boolean;
  /** Whether the device supports a given feature. */
  isSupported(feature: Feature): boolean;
  /** The full caps map, or null until loaded. */
  get(): Caps | null;
  /** The contract version reported by `vc --api`, or null until probed. */
  contract(): number | null;
  /** True if the shell contract matches what this UI expects (S4). */
  contractOk(): boolean;
  /** Any fatal load error (bridge unavailable / contract mismatch). */
  error(): VcError | null;
  /** Force a re-probe (used after panic-reset). */
  reload(): Promise<void>;
}

class CapsServiceImpl implements CapsService {
  private caps: Caps | null = null;
  private contractVersion: number | null = null;
  private err: VcError | null = null;
  private loaded = false;
  ready: Promise<void>;

  constructor() {
    this.ready = this.reload();
  }

  async reload(): Promise<void> {
    this.err = null;
    // Probe the contract first; a mismatch means we degrade safely (S4).
    try {
      this.contractVersion = await apiVersion();
      if (this.contractVersion !== EXPECTED_CONTRACT) {
        this.err = new VcError(
          1,
          "contract_mismatch",
          `vc contract v${this.contractVersion} != UI expected v${EXPECTED_CONTRACT}`,
        );
      }
    } catch (e) {
      this.contractVersion = null;
      this.err = e instanceof VcError ? e : new VcError(1, "internal", String(e));
    }

    try {
      this.caps = await getCaps();
      this.loaded = true;
    } catch (e) {
      this.caps = null;
      // Keep the earlier (contract) error if present; otherwise record this one.
      if (!this.err) {
        this.err = e instanceof VcError ? e : new VcError(1, "internal", String(e));
      }
    }
  }

  isReady(): boolean {
    return this.loaded && this.caps !== null;
  }

  get(): Caps | null {
    return this.caps;
  }

  contract(): number | null {
    return this.contractVersion;
  }

  contractOk(): boolean {
    return this.contractVersion === EXPECTED_CONTRACT;
  }

  error(): VcError | null {
    return this.err;
  }

  isSupported(feature: Feature): boolean {
    const c = this.caps;
    if (!c) return false;
    // If the contract doesn't match, don't advertise any writable feature (S4).
    if (!this.contractOk()) return false;
    switch (feature) {
      case "cpu.freq":
        return c.cpu.supported && c.cpu.policies.some((p) => p.frequencies.length > 0);
      case "cpu.governor":
        return c.cpu.supported && c.cpu.policies.some((p) => p.governors.length > 0);
      case "cpu.online":
        return c.cpu.supported && c.cpu.onlineControl;
      case "gpu.freq":
        return c.gpu.supported && c.gpu.frequencies.length > 0;
      case "gpu.governor":
        return c.gpu.supported && c.gpu.governors.length > 0;
      case "charge.limit":
        return c.charge.supported && c.charge.limit;
      case "charge.bypass":
        return c.charge.supported && c.charge.bypass;
      case "thermal.profile":
        return c.thermal.supported && c.thermal.profiles.length > 0;
      case "screen.refresh":
        return c.screen.supported && c.screen.refresh.supported;
      case "screen.resolution":
        return c.screen.supported && c.screen.resolution.supported;
      case "screen.brightness":
        return c.screen.supported && c.screen.brightness.supported;
      case "net.restrict":
        return c.net.supported && c.net.mechanism !== "none";
      case "net.doze":
        return c.net.supported && c.net.doze;
      case "battery":
        return c.battery.supported;
      case "drain":
        return true; // read-only best-effort; panel handles empty gracefully
      case "profiles":
        return c.profiles.supported;
      case "miui.thermalProfile":
        return Boolean(c.miui?.supported && c.miui.keys.includes("thermal_profile"));
      case "wakelock":
        return Boolean(c.wakelock?.supported);
      default:
        return false;
    }
  }
}

/** Shared singleton consumed across the UI (shell + panels). */
export const caps: CapsService = new CapsServiceImpl();
