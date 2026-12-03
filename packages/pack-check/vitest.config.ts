import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

export default defineConfig({
  resolve: {
    alias: {
      "@liso/pack-formats": fileURLToPath(new URL("../pack-formats/src/index.ts", import.meta.url)),
    },
  },
  test: { testTimeout: 60_000 },
});
