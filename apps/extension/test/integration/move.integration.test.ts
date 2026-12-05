// SPDX-License-Identifier: AGPL-3.0-only
// "Move to Liso Cloud" seen from the extension: the Dart CLI (`liso account move`) moves an
// account between two real sync servers; the extension background engine finds the move in
// the synced settings record and switches with the same device id. A second, locked
// extension learns about the move from the old server's signed `account_moved` refusal after
// the old copy is deleted, and is never wiped. Skips without wrangler or the Dart SDK.
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { ItemRecord } from "@liso/contracts";
import { buildItemFromTemplate, IndexedDbStorage, LisoVault, MemoryStorage } from "@liso/sync-ts";
import { afterAll, describe, expect, it } from "vitest";
import { BackgroundEngine } from "../../src/background/engine.ts";
import { KDF, packs } from "../helpers.ts";
import { type RunningServer, startServer } from "./server.ts";

const repoRoot = join(import.meta.dirname, "../../../..");
const cliDir = join(repoRoot, "dart/cli");
const hasDart = spawnSync("dart", ["--version"], { encoding: "utf8" }).status === 0;

const servers: RunningServer[] = [];
let skip: string | null = hasDart ? null : "dart not on PATH";
if (!skip) {
  for (let i = 0; i < 2 && !skip; i++) {
    const s = await startServer();
    if (typeof s === "string") skip = s;
    else servers.push(s);
  }
}
if (skip) console.warn(`\n[extension] SKIPPING move integration test: ${skip}\n`);

afterAll(async () => {
  for (const s of servers) await s.stop();
});

const P = packs();
const PASSWORD = "move integration master password";

function liso(configDir: string, args: string[], input?: string, session?: string) {
  const r = spawnSync("dart", ["run", "bin/liso.dart", ...args], {
    cwd: cliDir,
    input: input ?? "",
    encoding: "utf8",
    timeout: 240_000,
    env: {
      ...process.env,
      LISO_CONFIG_DIR: configDir,
      LISO_APPROVAL_NATIVE: "0",
      ...(session ? { LISO_SESSION: session } : {}),
    },
  });
  if (r.status !== 0) throw new Error(`liso ${args.join(" ")} failed (${r.status}): ${r.stderr}`);
  return r.stdout;
}

function engineFor(name: string) {
  return new BackgroundEngine({
    clipboard: { write: async () => undefined },
    openVault: (serverUrl) =>
      LisoVault.open({
        storage: new IndexedDbStorage({ name: `liso-move-${name}-${Date.now()}` }),
        ...(serverUrl ? { serverUrl } : {}),
        kdf: KDF,
        platform: "extension",
        deviceName: `Extension ${name}`,
      }),
    packs: P,
  });
}

describe.skipIf(skip !== null)("integration: following a move to another server", () => {
  it("switches this browser with the same device id and never wipes on the old server", async () => {
    const [source, target] = servers.map((s) => s.url) as [string, string];
    const a = await LisoVault.open({
      storage: new MemoryStorage(),
      serverUrl: source,
      kdf: KDF,
      flushDebounceMs: -1,
      platform: "web",
      deviceName: "App",
    });
    const { recoveryPhrase, personalVaultId } = await a.createAccount({ password: PASSWORD });
    const item: ItemRecord = buildItemFromTemplate({
      template: P.template("liso.login") as never,
      templateRef: P.templateRef("liso.login") as ItemRecord["template"],
      values: { username: "octocat", password: "pw-1", url: "https://github.com" },
      url: "https://github.com",
    });
    await a.put(personalVaultId, item);
    await a.flush();

    // Two browsers on the old server: B stays unlocked, C is locked.
    const b = engineFor("b");
    await b.init();
    await b.recover(source, recoveryPhrase, PASSWORD);
    const bDevice = b.current.deviceId;
    const c = engineFor("c");
    await c.init();
    await c.recover(source, recoveryPhrase);
    await c.lock();

    // The CLI moves the account.
    const home = mkdtempSync(join(tmpdir(), "liso-move-cli-"));
    try {
      const session = liso(
        home,
        ["--raw", "login", "--server", source, "--phrase-stdin"],
        recoveryPhrase,
      ).trim();
      liso(
        home,
        ["--json", "account", "move", "--to", target, "--phrase-stdin", "--yes"],
        recoveryPhrase,
        session,
      );

      // (a) B finds the encrypted settings pref on its next sync and offers to switch.
      await b.catchUp("manual");
      const st = await b.status();
      expect(st.moved?.toServer).toBe(target);
      expect(st.moved?.cloud).toBe(false);
      await expect(b.catchUp("manual")).resolves.toBeDefined();

      const after = await b.followMove();
      expect(after.serverUrl).toBe(target);
      expect(after.moved).toBeNull();
      expect(b.current.deviceId).toBe(bDevice);
      expect(b.search("octocat")).toHaveLength(1);
      await b.catchUp("manual");
      expect((await b.status()).pending).toBe(0);

      // The old copy is deleted; C (locked, never saw the pref) must not be wiped.
      liso(
        home,
        ["--json", "account", "remove-old-copy", "--yes", "--delete-shared-vaults"],
        undefined,
        session,
      );
      await c.catchUp("manual");
      const cs = await c.status();
      expect(cs.enrolled).toBe(true);
      expect(cs.moved?.toServer).toBe(target);
      await c.unlock(PASSWORD);
      const cAfter = await c.followMove();
      expect(cAfter.serverUrl).toBe(target);
      expect(c.search("octocat")).toHaveLength(1);
    } finally {
      rmSync(home, { recursive: true, force: true });
      await b.lock();
      await c.lock();
      a.lock();
    }
  }, 600_000);
});
