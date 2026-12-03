// SPDX-License-Identifier: AGPL-3.0-only
import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";
import { WxtVitest } from "wxt/testing/vitest-plugin";

const pkg = (rel: string) => fileURLToPath(new URL(rel, import.meta.url));

export default defineConfig({
  plugins: [WxtVitest()],
  resolve: {
    alias: {
      "@liso/sync-ts": pkg("../../packages/liso-sync-ts/src/index.ts"),
      "@liso/crypto-ts": pkg("../../packages/liso-crypto-ts/src/index.ts"),
    },
  },
  test: {
    include: ["test/**/*.test.ts"],
    environment: "node",
    setupFiles: ["test/setup.ts"],
    testTimeout: 30_000,
    hookTimeout: 150_000,
  },
});
