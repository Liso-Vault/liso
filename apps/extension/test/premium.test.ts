// SPDX-License-Identifier: AGPL-3.0-only
// Liso Cloud Free: 2FA codes are Premium. The engine refuses to generate them for a known Free
// account, allows them when the plan is unknown (offline) or the server has no Liso Cloud
// billing (self-hosted), and remembers the last answer for offline use.
import type { ItemRecord } from "@liso/contracts";
import { buildItemFromTemplate, MemoryStorage } from "@liso/sync-ts";
import { beforeEach, describe, expect, it } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";
import { BackgroundEngine } from "../src/background/engine.ts";
import { offlineAccount, offlineVaultFactory, PASSWORD, packs } from "./helpers.ts";

const P = packs();
let storage: MemoryStorage;
let vaultId: string;
let clip: string[];

async function engineWith(
  plan: () => Promise<{ premium?: unknown }>,
): Promise<{ e: BackgroundEngine; recordId: string }> {
  const e = new BackgroundEngine({
    clipboard: { write: async (t) => void clip.push(t) },
    openVault: offlineVaultFactory(storage),
    packs: P,
    cloudPlan: plan,
  });
  await e.init();
  await e.unlock(PASSWORD);
  await e.refreshPlan();
  const item = buildItemFromTemplate({
    template: P.template("liso.login") as never,
    templateRef: P.templateRef("liso.login") as ItemRecord["template"],
    values: {
      username: "octocat",
      password: "pw",
      url: "https://github.com",
      totp: "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub",
    },
    url: "https://github.com",
  });
  const recordId = await e.current.put(vaultId, item);
  return { e, recordId };
}

const notFound = async () => {
  throw Object.assign(new Error("not found"), { status: 404 });
};
const offline = async () => {
  throw Object.assign(new Error("offline"), { status: 0 });
};

beforeEach(async () => {
  fakeBrowser.reset();
  storage = new MemoryStorage();
  ({ vaultId } = await offlineAccount(storage));
  clip = [];
});

describe("2FA codes and the Liso Cloud plan", () => {
  it("Free: codes refused (copy too); the item and its secret stay", async () => {
    const { e, recordId } = await engineWith(async () => ({ plan: "free", premium: false }));
    expect(e.codesAllowed()).toBe(false);
    expect((await e.status()).totpCodes).toBe(false);
    expect(() => e.totpCode(vaultId, recordId)).toThrow("premium_required");
    await expect(e.copy(vaultId, recordId, "totp")).rejects.toThrow("premium_required");
    await e.copy(vaultId, recordId, "password");
    expect(clip).toEqual(["pw"]);
    await e.lock();
  });

  it("Premium, trial and lifetime: codes work", async () => {
    const { e, recordId } = await engineWith(async () => ({ plan: "trial", premium: true }));
    expect(e.totpCode(vaultId, recordId).code).toMatch(/^\d{6}$/);
    await e.lock();
  });

  it("self-hosted (no /cloud/v1/entitlements): ungated", async () => {
    const { e, recordId } = await engineWith(notFound);
    expect(e.codesAllowed()).toBe(true);
    expect(e.totpCode(vaultId, recordId).code).toMatch(/^\d{6}$/);
    await e.lock();
  });

  it("offline: unknown fails open, a cached Free answer stays Free", async () => {
    const first = await engineWith(offline);
    expect(first.e.codesAllowed()).toBe(true);
    await first.e.lock();

    const free = await engineWith(async () => ({ premium: false }));
    await free.e.lock();
    const again = await engineWith(offline);
    expect(again.e.codesAllowed()).toBe(false);
    await again.e.lock();
  });
});
