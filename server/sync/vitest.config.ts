import { cloudflareTest, readD1Migrations } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

export default defineConfig(async () => {
  const migrations = await readD1Migrations("./migrations");
  return {
    plugins: [
      cloudflareTest({
        wrangler: { configPath: "./wrangler.jsonc" },
        miniflare: {
          bindings: {
            TOKEN_SECRET: "test-secret-0123456789-abcdefghijklmnopqrstuvwxyz",
            SETUP_CODE: "TEST-SETUP-CODE",
            RATE_LIMITS: "off",
            // Pin what the tests expect, whatever a local .dev.vars says.
            REGISTRATION_MODE: "owner",
            STALE_UPLOAD_SECONDS: "60",
            TEST_MIGRATIONS: migrations,
          },
        },
      }),
    ],
    test: {
      include: ["test/**/*.test.ts"],
      setupFiles: ["./test/apply-migrations.ts"],
    },
  };
});
