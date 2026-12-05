// SPDX-License-Identifier: Apache-2.0
import { type AccountMovedNotice, signingBytes } from "@liso/contracts";
import { generateAccountKeyset, mldsa65Sign, ready, signDetached } from "@liso/crypto-ts";
import { beforeAll, describe, expect, it } from "vitest";
import {
  ApiClient,
  b64,
  generateDeviceKeyPair,
  LisoApiError,
  MOVED_PREF_KEY,
  parseMovedNotice,
  sameServer,
  serverNoticeFromError,
  verifyServerMovedNotice,
} from "../src/index.js";

beforeAll(async () => {
  await ready();
});

const ACC = "0193a5c0-0000-7abc-8def-000000000aaa";
const DEV = "0193a5c0-0000-7abc-8def-000000000ddd";

function signedNotice(
  ks: ReturnType<typeof generateAccountKeyset>,
  over: Partial<AccountMovedNotice> = {},
): AccountMovedNotice {
  const stmt = {
    challenge: b64(new Uint8Array(32).fill(7)),
    account_id: ACC,
    to_server: "https://api.lisovault.com",
    moved_at: 1_765_000_000_000,
  };
  const msg = signingBytes("account_moved", stmt);
  return {
    ...stmt,
    signature: b64(signDetached(msg, ks.identitySecretKey)),
    pq_signature: b64(mldsa65Sign(msg, ks.pqIdentitySecretKey)),
    ...over,
  };
}

describe("moved account", () => {
  it("parses the settings pref and rejects junk", () => {
    expect(MOVED_PREF_KEY).toBe("account.moved");
    expect(
      parseMovedNotice({
        to_server: "https://api.lisovault.com",
        moved_at: 5,
        from_device: "Laptop",
        vault_map: { a: "b", bad: 1 },
        dropped: ["c", 2],
      }),
    ).toEqual({
      to_server: "https://api.lisovault.com",
      moved_at: 5,
      from_device: "Laptop",
      vault_map: { a: "b" },
      dropped: ["c"],
    });
    expect(parseMovedNotice({ to_server: "javascript:alert(1)", moved_at: 1 })).toBeNull();
    expect(parseMovedNotice({ to_server: "https://x.example" })).toBeNull();
    expect(parseMovedNotice("https://x.example")).toBeNull();
    expect(sameServer("https://API.lisovault.com/", "https://api.lisovault.com")).toBe(true);
    expect(sameServer("https://a.example", "https://b.example")).toBe(false);
  });

  it("trusts a server notice only with both identity signatures", () => {
    const ks = generateAccountKeyset();
    const account = {
      account_id: ACC,
      identity_pubkey: b64(ks.identityPublicKey),
      pq_identity_pubkey: b64(ks.pqIdentityPublicKey),
    };
    const good = signedNotice(ks);
    expect(verifyServerMovedNotice(good, account)).toBe(true);
    // a server cannot redirect the account elsewhere
    expect(verifyServerMovedNotice({ ...good, to_server: "https://evil.example" }, account)).toBe(
      false,
    );
    expect(verifyServerMovedNotice({ ...good, account_id: DEV }, account)).toBe(false);
    // one valid signature is not enough
    const other = generateAccountKeyset();
    const forged = signedNotice(other);
    expect(verifyServerMovedNotice({ ...good, pq_signature: forged.pq_signature }, account)).toBe(
      false,
    );
    expect(verifyServerMovedNotice({ ...good, signature: forged.signature }, account)).toBe(false);
    expect(verifyServerMovedNotice({ ...good, signature: "!!" }, account)).toBe(false);
  });

  it("reads the notice from an account_moved error, also on the 409 mutation path", async () => {
    const ks = generateAccountKeyset();
    const notice = signedNotice(ks);
    const body = { error: { code: "account_moved", message: "moved", details: { notice } } };
    const kp = generateDeviceKeyPair();
    const api = new ApiClient({
      serverUrl: "https://old.example",
      fetch: async () =>
        new Response(JSON.stringify(body), {
          status: 409,
          headers: { "Content-Type": "application/json" },
        }),
    });
    api.setCredential({
      accountId: ACC,
      deviceId: DEV,
      deviceSecretKey: kp.secretKey,
      pqDeviceSecretKey: kp.pqSecretKey,
    });
    api.setSession({
      access_token: "t",
      token_type: "Bearer",
      expires_at: Date.now() + 3_600_000,
    } as never);
    const err = await api.mutate(ACC, { mutations: [] }).catch((e: unknown) => e);
    expect(err).toBeInstanceOf(LisoApiError);
    expect((err as LisoApiError).code).toBe("account_moved");
    expect(serverNoticeFromError(err)).toEqual(notice);
    expect(serverNoticeFromError(new LisoApiError("conflict", 409, "x"))).toBeNull();
  });
});
