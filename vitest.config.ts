import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

export default defineConfig({
  resolve: {
    alias: {
      "@holodisc/optical": fileURLToPath(new URL("./core/optical", import.meta.url)),
    },
  },
});
