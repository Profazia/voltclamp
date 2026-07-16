/* ============================================================================
 * VoltClamp WebUI — entry point.
 *  - Loads the shared design tokens + global styles (bundled, no CDN).
 *  - Side-effect-imports every FE_2 panel + dashboard module so each self-
 *    registers with the shell via registry.registerPanel(). Using
 *    import.meta.glob keeps the shell decoupled: modules are discovered
 *    automatically, and the build succeeds even before any panel exists.
 *  - Boots the app shell.
 * ==========================================================================*/

import "../../design/voltclamp/tokens.css";
import "./styles.css";

// Auto-register FE_2's feature panels and telemetry dashboard (side effects).
import.meta.glob("./dashboard/**/*.ts", { eager: true });
import.meta.glob("./panels/**/*.ts", { eager: true });

import { App } from "./app";

const root = document.getElementById("vc-root");
if (!root) {
  throw new Error("VoltClamp: #vc-root mount point missing from index.html");
}

const app = new App(root);
void app.boot();
