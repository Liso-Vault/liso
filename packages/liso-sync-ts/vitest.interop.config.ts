import { defineConfig } from "vitest/config";

// Cross-SDK interop (Dart liso_sdk <-> this package) against `wrangler dev`.
export default defineConfig({
  test: {
    include: ["test/interop/**/*.test.ts"],
    testTimeout: 180_000,
    hookTimeout: 180_000,
  },
});
