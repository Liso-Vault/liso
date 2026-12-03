import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    include: ["test/**/*.test.ts"],
    // The Dart <-> TS interop suite needs the Dart SDK; run it with `pnpm test:interop`.
    exclude: ["test/interop/**", "**/node_modules/**"],
    testTimeout: 60_000,
    hookTimeout: 120_000,
  },
});
