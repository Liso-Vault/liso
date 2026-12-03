import type { D1Migration } from "cloudflare:test";
import type { Env as SyncEnv } from "../src/env.ts";

declare global {
  namespace Cloudflare {
    interface Env extends SyncEnv {
      TEST_MIGRATIONS: D1Migration[];
    }
    interface GlobalProps {
      mainModule: typeof import("../src/index.ts");
    }
  }
}
