// SPDX-License-Identifier: Apache-2.0
// Starts the real sync server (server/sync) with `wrangler dev` on a random port, against a
// throwaway local D1/DO state directory. Set LISO_SYNC_URL to use an already running server.
// (Same harness as packages/liso-sync-ts/test/integration/server.ts.)
import { type ChildProcess, spawn, spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), "../../../../");

export interface RunningServer {
  url: string;
  stop(): Promise<void>;
}

function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const s = createServer();
    s.once("error", reject);
    s.listen(0, "127.0.0.1", () => {
      const addr = s.address();
      const port = typeof addr === "object" && addr ? addr.port : 0;
      s.close(() => resolve(port));
    });
  });
}

async function waitForMeta(url: string, ms: number, proc: ChildProcess): Promise<boolean> {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (proc.exitCode !== null) return false;
    try {
      const r = await fetch(`${url}/v1/meta`);
      if (r.ok) return true;
    } catch {}
    await new Promise((r) => setTimeout(r, 300));
  }
  return false;
}

/** Returns the running server, or a reason string when it cannot start. */
export async function startServer(): Promise<RunningServer | string> {
  if (process.env.LISO_SYNC_URL) {
    return { url: process.env.LISO_SYNC_URL.replace(/\/$/, ""), stop: async () => {} };
  }
  const dir = join(repoRoot, "server/sync");
  const bin = join(dir, "node_modules/.bin/wrangler");
  if (!existsSync(bin)) return `wrangler not installed at ${bin} (run pnpm install)`;
  const state = mkdtempSync(join(tmpdir(), "liso-sync-it-"));
  const env = { ...process.env, CI: "1", WRANGLER_SEND_METRICS: "false", NO_COLOR: "1" };
  const mig = spawnSync(
    bin,
    ["d1", "migrations", "apply", "DB", "--local", "--persist-to", state],
    {
      cwd: dir,
      env,
      encoding: "utf8",
      timeout: 60_000,
    },
  );
  if (mig.status !== 0) {
    rmSync(state, { recursive: true, force: true });
    return `D1 migrations failed: ${(mig.stderr || mig.stdout || "").slice(-400)}`;
  }
  const port = await freePort();
  const secret = Array.from(crypto.getRandomValues(new Uint8Array(32)), (b) =>
    b.toString(16).padStart(2, "0"),
  ).join("");
  const proc = spawn(
    bin,
    [
      "dev",
      "--port",
      String(port),
      "--ip",
      "127.0.0.1",
      "--persist-to",
      state,
      "--show-interactive-dev-session=false",
      "--var",
      "REGISTRATION_MODE:open",
      "--var",
      "RATE_LIMITS:off",
      "--var",
      `TOKEN_SECRET:${secret}`,
      "--var",
      "SETUP_CODE:IT-SETUP-CODE",
    ],
    { cwd: dir, env, stdio: ["ignore", "pipe", "pipe"] },
  );
  let log = "";
  proc.stdout?.on("data", (d) => {
    log = (log + d).slice(-4000);
  });
  proc.stderr?.on("data", (d) => {
    log = (log + d).slice(-4000);
  });
  const url = `http://127.0.0.1:${port}`;
  const stop = async () => {
    if (proc.exitCode === null) {
      proc.kill("SIGTERM");
      await new Promise((r) => {
        const t = setTimeout(() => {
          proc.kill("SIGKILL");
          r(undefined);
        }, 5000);
        proc.once("exit", () => {
          clearTimeout(t);
          r(undefined);
        });
      });
    }
    rmSync(state, { recursive: true, force: true });
  };
  if (!(await waitForMeta(url, 90_000, proc))) {
    await stop();
    return `wrangler dev did not become ready: ${log.replaceAll(secret, "<secret>").slice(-600)}`;
  }
  return { url, stop };
}
