// SPDX-License-Identifier: AGPL-3.0-only
// Gift codes in the background: availability (Liso Cloud only, cached, false on errors), the
// preview and redeem calls, error mapping, and the Premium cache refresh after a redeem.
import type { ItemRecord } from "@liso/contracts";
import {
  type AccountState,
  buildItemFromTemplate,
  LisoApiError,
  MemoryStorage,
} from "@liso/sync-ts";
import { beforeEach, describe, expect, it } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";
import {
  BackgroundEngine,
  type CloudRequest,
  type CloudRequestOpts,
} from "../src/background/engine.ts";
import { route } from "../src/background/router.ts";
import { LISO_CLOUD_URL } from "../src/lib/settings.ts";
import { offlineAccount, offlineVaultFactory, PASSWORD, packs } from "./helpers.ts";

const P = packs();
const CODE = "LISO-7K3QX-M9TZ4";

interface Seen {
  method: string;
  path: string;
  opts: CloudRequestOpts;
}

let storage: MemoryStorage;
let vaultId: string;
let accountId: string;
let seen: Seen[];
let now: number;

async function onServer(url: string): Promise<void> {
  const st = (await storage.getMeta<AccountState>("account")) as AccountState;
  await storage.setMeta("account", { ...st, server_url: url });
}

function engine(
  handler: (s: Seen) => unknown | Promise<unknown>,
  plan: () => Promise<{ premium?: unknown }> = async () => ({ premium: false }),
): BackgroundEngine {
  const cloudRequest: CloudRequest = async (_v, method, path, opts) => {
    const s = { method, path, opts };
    seen.push(s);
    return handler(s);
  };
  return new BackgroundEngine({
    clipboard: { write: async () => undefined },
    openVault: offlineVaultFactory(storage),
    packs: P,
    now: () => now,
    cloudPlan: plan,
    cloudRequest,
  });
}

const reasonError = (status: number, code: string, reason?: string) =>
  new LisoApiError(code as never, status, code, reason ? { reason } : undefined);

beforeEach(async () => {
  fakeBrowser.reset();
  storage = new MemoryStorage();
  ({ vaultId, accountId } = await offlineAccount(storage));
  await onServer(LISO_CLOUD_URL);
  seen = [];
  now = 1_764_800_000_000;
});

describe("gift availability", () => {
  it("asks the server for the extension surface and caches the answer for 6 hours", async () => {
    const e = engine(() => ({ enabled: true }));
    await e.init();
    expect(await e.giftAvailability()).toBe(true);
    expect(seen).toEqual([
      {
        method: "GET",
        path: "/cloud/v1/gifts/availability",
        opts: { auth: false, query: { surface: "extension" } },
      },
    ]);
    now += 5 * 60 * 60_000;
    expect(await e.giftAvailability()).toBe(true);
    expect(seen).toHaveLength(1);
    now += 2 * 60 * 60_000;
    expect(await e.giftAvailability()).toBe(true);
    expect(seen).toHaveLength(2);
  });

  it("is false when the server says no, on errors, and off Liso Cloud", async () => {
    expect(await (await ready(engine(() => ({ enabled: false })))).giftAvailability()).toBe(false);

    fakeBrowser.reset();
    const failing = await ready(
      engine(() => {
        throw reasonError(500, "internal");
      }),
    );
    expect(await failing.giftAvailability()).toBe(false);

    fakeBrowser.reset();
    await onServer("https://sync.example.com");
    seen = [];
    const self = await ready(engine(() => ({ enabled: true })));
    expect(await self.giftAvailability()).toBe(false);
    expect(seen).toHaveLength(0);
  });
});

async function ready(e: BackgroundEngine): Promise<BackgroundEngine> {
  await e.init();
  return e;
}

describe("gift preview", () => {
  it("sends the normalized code and maps the answer; junk never reaches the server", async () => {
    const e = await ready(engine(() => ({ valid: true, plan: "families", months: 12 })));
    expect(await e.giftPreview("https://lisovault.com/g/liso-7k3qx-m9tz4")).toEqual({
      valid: true,
      plan: "families",
      months: 12,
    });
    expect(seen[0]).toEqual({
      method: "GET",
      path: "/cloud/v1/gifts/preview",
      opts: { auth: false, query: { code: CODE } },
    });
    expect(await e.giftPreview("nope")).toEqual({ valid: false });
    expect(seen).toHaveLength(1);
  });

  it("lifetime has no months; an unknown answer is not valid", async () => {
    let answer: unknown = { valid: true, plan: "lifetime", months: null };
    const e = await ready(engine(() => answer));
    expect(await e.giftPreview(CODE)).toEqual({ valid: true, plan: "lifetime", months: null });
    answer = { valid: false };
    expect(await e.giftPreview(CODE)).toEqual({ valid: false });
    answer = { valid: true, plan: "enterprise", months: 1 };
    expect(await e.giftPreview(CODE)).toEqual({ valid: false });
  });
});

describe("gift redeem", () => {
  async function unlocked(handler: (s: Seen) => unknown) {
    const e = engine(handler);
    await e.init();
    await e.unlock(PASSWORD);
    await e.refreshPlan();
    return e;
  }

  it("needs an unlocked vault", async () => {
    const e = await ready(engine(() => ({})));
    await expect(e.giftRedeem(CODE)).rejects.toThrow("locked");
    expect(seen).toHaveLength(0);
  });

  it("posts the code with auth, returns plan and end date, and unlocks 2FA codes at once", async () => {
    const e = await unlocked(() => ({
      plan: "pro",
      months: 3,
      starts_at: now,
      ends_at: now + 92 * 86_400_000,
      also_subscribed: null,
      entitlements: { plan: "pro", premium: true, gift: true, expires_at: now + 92 * 86_400_000 },
    }));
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
    expect(e.codesAllowed()).toBe(false);
    expect(() => e.totpCode(vaultId, recordId)).toThrow("premium_required");

    const r = await e.giftRedeem("liso 7k3qx m9tz4");
    expect(seen.at(-1)).toEqual({
      method: "POST",
      path: "/cloud/v1/gifts/redeem",
      opts: { auth: true, body: { code: CODE } },
    });
    expect(r).toEqual({
      plan: "pro",
      months: 3,
      endsAt: now + 92 * 86_400_000,
      alsoSubscribed: null,
    });
    expect(e.codesAllowed()).toBe(true);
    expect((await e.status()).totpCodes).toBe(true);
    expect(e.totpCode(vaultId, recordId).code).toMatch(/^\d{6}$/);
    const cached = await fakeBrowser.storage.local.get("liso.cloudPlan");
    expect(cached["liso.cloudPlan"]).toEqual({ accountId, premium: true });
    await e.lock();
  });

  it("lifetime has no end date; also_subscribed is passed on", async () => {
    const e = await unlocked(() => ({
      plan: "lifetime",
      months: null,
      starts_at: now,
      ends_at: null,
      also_subscribed: "revenuecat",
      entitlements: { premium: true },
    }));
    expect(await e.giftRedeem(CODE)).toEqual({
      plan: "lifetime",
      months: null,
      endsAt: null,
      alsoSubscribed: "revenuecat",
    });
    await e.lock();
  });

  it("re-reads the plan when the answer has no entitlements", async () => {
    let premium = false;
    const e = engine(
      () => ({ plan: "families", months: 1, ends_at: now + 1, entitlements: null }),
      async () => ({ premium }),
    );
    await e.init();
    await e.unlock(PASSWORD);
    await e.refreshPlan();
    expect(e.codesAllowed()).toBe(false);
    premium = true;
    await e.giftRedeem(CODE);
    expect(e.codesAllowed()).toBe(true);
    await e.lock();
  });

  it.each([
    [reasonError(404, "not_found", "gift_invalid"), "gift_invalid"],
    [reasonError(404, "not_found", "gift_unavailable"), "gift_unavailable"],
    [reasonError(409, "conflict", "gift_already_redeemed"), "gift_already_redeemed"],
    [reasonError(409, "conflict", "gift_not_needed"), "gift_not_needed"],
    [reasonError(429, "rate_limited"), "rate_limited"],
    [reasonError(403, "device_revoked"), "device_revoked"],
  ])("maps %s through the router to %s", async (err, code) => {
    const e = await unlocked(() => {
      throw err;
    });
    const res = await route(
      e,
      { type: "gift.redeem", code: CODE },
      { id: "ext", url: "chrome-extension://ext/options.html" },
      { runtimeId: "ext", extensionOrigin: "chrome-extension://ext/" },
    );
    expect(res).toEqual({ ok: false, error: code });
    expect(e.codesAllowed()).toBe(false);
    await e.lock();
  });

  it("refuses off Liso Cloud without calling the server", async () => {
    await onServer("https://sync.example.com");
    const e = await unlocked(() => ({}));
    seen = [];
    await expect(e.giftRedeem(CODE)).rejects.toThrow("gift_unavailable");
    expect(seen).toHaveLength(0);
    await e.lock();
  });
});
