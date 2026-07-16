import { defineConfig } from "vite";

// VoltClamp WebUI build config.
// - base './'  → all asset URLs are relative so the bundle works from any
//   webroot mount path inside the KernelSU/MMRL manager WebView.
// - outDir ../module/webroot → emit straight into the module's webroot.
// - No runtime network: everything (JS/CSS/fonts/icons) is bundled or copied
//   locally; the JetBrains Mono woff2 files live in src/fonts and are hashed
//   into assets/ by the bundler (THREAT-MODEL §4 / M10 — zero external fetch).
export default defineConfig({
  base: "./",
  // Allow importing the shared design-token stylesheet that lives one level
  // above the web/ root (single source of truth — no copy that can drift).
  server: {
    fs: { allow: [".."] },
  },
  build: {
    outDir: "../module/webroot",
    emptyOutDir: true,
    target: "es2022",
    assetsInlineLimit: 0, // keep fonts as real files (predictable, cacheable)
    rollupOptions: {
      output: {
        // Stable, path-agnostic asset layout under webroot/assets.
        entryFileNames: "assets/[name]-[hash].js",
        chunkFileNames: "assets/[name]-[hash].js",
        assetFileNames: "assets/[name]-[hash][extname]",
      },
    },
  },
});
