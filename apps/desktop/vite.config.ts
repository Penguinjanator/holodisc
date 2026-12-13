import { existsSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

const here = path.dirname(fileURLToPath(import.meta.url));
// Monorepo uses ../src/bd; standalone blosmo/holodisc OSS repo uses ../../core/optical.
const opticalCoreDir = existsSync(path.resolve(here, "../src/bd"))
  ? path.resolve(here, "../src/bd")
  : path.resolve(here, "../../core/optical");

export default defineConfig({
  assetsInclude: ["**/*.hdm1"],
  plugins: [
    react(),
    {
      name: "check-lazy-starter-meshes",
      generateBundle(_, bundle) {
        // Shared chunks can hide an eager import even if the entry itself looks small.
        const queue = Object.values(bundle).filter((asset) => asset.type === "chunk" && asset.isEntry);
        const visited = new Set<string>();
        for (const asset of queue) {
          if (asset.type !== "chunk" || visited.has(asset.fileName)) continue;
          visited.add(asset.fileName);
          if (asset.moduleIds.some((id) => id.endsWith("/starterMeshData.ts") || id.includes(".hdm1?inline")))
            this.error("Starter meshes must stay outside the initial Studio module graph.");
          for (const name of asset.imports) if (bundle[name]) queue.push(bundle[name]);
        }
      },
    },
  ],
  clearScreen: false,
  server: {
    port: 4320,
    strictPort: true,
    fs: {
      allow: [here, opticalCoreDir, path.resolve(here, "../macos/Sources/HoloDiscCore/Resources/StarterMeshes")],
    },
  },
  resolve: {
    alias: {
      "@holodisc/optical": opticalCoreDir,
    },
  },
  build: {
    outDir: "dist",
    target: ["es2022", "chrome105", "safari15"],
    emptyOutDir: true,
  },
});
