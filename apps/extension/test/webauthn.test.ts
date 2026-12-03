// SPDX-License-Identifier: AGPL-3.0-only
import { PasskeyValue } from "@liso/contracts";
import { b64, MemoryStorage } from "@liso/sync-ts";
import { describe, expect, it, vi } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";
import { BackgroundEngine } from "../src/background/engine.ts";
import { type RuntimeSender, route } from "../src/background/router.ts";
import {
  checkDesktopBridgeAvailable,
  DESKTOP_BRIDGE_HOST,
  hasNativeMessagingApi,
  type NativeMessagingRuntime,
  requestDesktopUnlock,
} from "../src/lib/desktop-bridge.ts";
import {
  type ItemDetail,
  type PasskeyCreateResponse,
  type PasskeyGetResponse,
  parseRequest,
  type StatusData,
} from "../src/lib/messages.ts";
import { parsePage } from "../src/lib/url.ts";
import {
  COSE_ALG_ES256,
  createPasskeyCredential,
  derToP1363,
  encodeAttestationObject,
  encodeCoseEc2PublicKey,
  fromBase64Url,
  isRpIdValidForPage,
  LISO_AAGUID,
  p1363ToDer,
  rpIdMatches,
  signPasskeyAssertion,
  toBase64Url,
} from "../src/lib/webauthn.ts";
import { offlineAccount, offlineVaultFactory, PASSWORD, packs } from "./helpers.ts";

describe("webauthn CBOR & COSE encoding", () => {
  it("encodes COSE EC2 P-256 public key with deterministic key ordering", () => {
    const x = new Uint8Array(32).fill(0x11);
    const y = new Uint8Array(32).fill(0x22);
    const encoded = encodeCoseEc2PublicKey(x, y);

    expect(encoded[0]).toBe(0xa5);
    expect(Array.from(encoded.slice(1, 7))).toEqual([0x01, 0x02, 0x03, 0x26, 0x20, 0x01]);
    expect(Array.from(encoded.slice(7, 10))).toEqual([0x21, 0x58, 0x20]);
    expect(encoded.slice(10, 42)).toEqual(x);
    expect(Array.from(encoded.slice(42, 45))).toEqual([0x22, 0x58, 0x20]);
    expect(encoded.slice(45, 77)).toEqual(y);
    expect(encoded.length).toBe(77);
  });

  it("encodes WebAuthn none attestationObject with deterministic CBOR keys", () => {
    const authData = new Uint8Array(37).fill(0xab);
    const attObj = encodeAttestationObject(authData);

    expect(attObj[0]).toBe(0xa3);
    const text = new TextDecoder("latin1").decode(attObj);
    const idxFmt = text.indexOf("fmt");
    const idxNone = text.indexOf("none");
    const idxAttStmt = text.indexOf("attStmt");
    const idxAuthData = text.indexOf("authData");
    expect(idxFmt).toBeGreaterThan(0);
    expect(idxNone).toBeGreaterThan(idxFmt);
    expect(idxAttStmt).toBeGreaterThan(idxNone);
    expect(attObj[idxAttStmt + "attStmt".length]).toBe(0xa0);
    expect(idxAuthData).toBeGreaterThan(idxAttStmt);
    expect(attObj.slice(attObj.length - 37)).toEqual(authData);
  });

  it("converts IEEE P1363 <-> ASN.1 DER signatures including leading high-bit padding", () => {
    const raw = new Uint8Array(64);
    raw[0] = 0x80;
    raw[31] = 0x01;
    raw[32] = 0x00;
    raw[33] = 0x7f;
    raw[63] = 0x02;

    const der = p1363ToDer(raw);
    expect(der[0]).toBe(0x30);
    expect(der[2]).toBe(0x02);
    expect(der[3]).toBe(33);
    expect(der[4]).toBe(0x00);

    const roundTripped = derToP1363(der);
    expect(roundTripped).toEqual(raw);
  });
});

describe("webauthn PSL validation, exact rpId, and signCount=0", () => {
  it("rejects public suffixes and IP addresses in isRpIdValidForPage", () => {
    const check = (url: string, rpId: string) => {
      const page = parsePage(url);
      expect(page).not.toBeNull();
      return isRpIdValidForPage(page as NonNullable<typeof page>, rpId);
    };

    // Public suffixes MUST be rejected.
    expect(check("https://evil.com/login", "com")).toBe(false);
    expect(check("https://evil.co.uk/login", "co.uk")).toBe(false);
    expect(check("https://evil.github.io/login", "github.io")).toBe(false);
    // IP addresses MUST be rejected (including 127.0.0.1 claiming "1" or "127.0.0.1").
    expect(check("http://127.0.0.1:8080/login", "1")).toBe(false);
    expect(check("http://127.0.0.1:8080/login", "127.0.0.1")).toBe(false);
    expect(check("https://192.168.1.1/login", "192.168.1.1")).toBe(false);
    // Unrelated domains and lookalike suffixes MUST be rejected.
    expect(check("https://notexample.com/login", "example.com")).toBe(false);
    expect(check("https://evil.com/login", "example.com")).toBe(false);
    // Plain HTTP on non-localhost MUST be rejected.
    expect(check("http://example.com/login", "example.com")).toBe(false);

    // Legitimate origins and registrable subdomains MUST be allowed.
    expect(check("https://example.com/login", "example.com")).toBe(true);
    expect(check("https://app.example.com/login", "example.com")).toBe(true);
    expect(check("https://a.b.example.com/login", "b.example.com")).toBe(true);
    expect(check("https://evil.github.io/login", "evil.github.io")).toBe(true);
    expect(check("http://localhost:3000/login", "localhost")).toBe(true);
  });

  it("completes create -> sign round-trip with signCount=0 and verifies DER ECDSA signature", async () => {
    const createChallenge = toBase64Url(crypto.getRandomValues(new Uint8Array(32)));
    const userId = toBase64Url(new TextEncoder().encode("user-12345"));

    const { credential: regCred, passkey } = await createPasskeyCredential({
      rpId: "example.com",
      rpName: "Example",
      userId,
      userName: "alice@example.com",
      userDisplayName: "Alice",
      challenge: createChallenge,
      origin: "https://example.com",
      now: 1_700_000_000_000,
    });

    expect(() => PasskeyValue.parse(passkey)).not.toThrow();
    expect(passkey.rp_id).toBe("example.com");
    expect(passkey.algorithm).toBe(COSE_ALG_ES256);
    expect(passkey.sign_count).toBe(0);
    expect(regCred.id).toBe(passkey.credential_id);

    const regAuthData = fromBase64Url(regCred.response.authenticatorData);
    expect(regAuthData[32]).toBe(0x5d);
    expect(regAuthData.slice(37, 53)).toEqual(LISO_AAGUID);

    const regClientData = JSON.parse(
      new TextDecoder().decode(fromBase64Url(regCred.response.clientDataJSON)),
    ) as { type: string; challenge: string; origin: string; crossOrigin: boolean };
    expect(regClientData).toEqual({
      type: "webauthn.create",
      challenge: createChallenge,
      origin: "https://example.com",
      crossOrigin: false,
    });

    // Sign an assertion from a subdomain origin using the EXACT rpId "example.com".
    const getChallenge = toBase64Url(crypto.getRandomValues(new Uint8Array(32)));
    const { credential: assertion, nextSignCount } = await signPasskeyAssertion({
      passkey,
      challenge: getChallenge,
      origin: "https://app.example.com",
      rpId: "example.com",
    });

    // Synced passkey guidance: signCount stays 0.
    expect(nextSignCount).toBe(0);
    expect(assertion.id).toBe(passkey.credential_id);
    expect(assertion.response.userHandle).toBe(userId);

    const getAuthData = fromBase64Url(assertion.response.authenticatorData);
    expect(getAuthData.length).toBe(37);
    expect(getAuthData[32]).toBe(0x1d);
    expect(Array.from(getAuthData.slice(33, 37))).toEqual([0, 0, 0, 0]);

    const getClientDataBytes = fromBase64Url(assertion.response.clientDataJSON);
    const getClientData = JSON.parse(new TextDecoder().decode(getClientDataBytes)) as {
      type: string;
      challenge: string;
      origin: string;
    };
    expect(getClientData.type).toBe("webauthn.get");
    expect(getClientData.challenge).toBe(getChallenge);
    expect(getClientData.origin).toBe("https://app.example.com");

    // Verify ASN.1 DER signature cryptographically with crypto.subtle.verify.
    const derSig = fromBase64Url(assertion.response.signature);
    expect(derSig[0]).toBe(0x30);
    const rawSig = derToP1363(derSig);

    const clientDataHash = new Uint8Array(
      await crypto.subtle.digest("SHA-256", getClientDataBytes),
    );
    const signedData = new Uint8Array(getAuthData.length + clientDataHash.length);
    signedData.set(getAuthData, 0);
    signedData.set(clientDataHash, getAuthData.length);

    const pubKey = await crypto.subtle.importKey(
      "spki",
      fromBase64Url(regCred.response.publicKey),
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["verify"],
    );

    expect(
      await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pubKey, rawSig, signedData),
    ).toBe(true);

    const tampered = new Uint8Array(signedData);
    tampered[0] = (tampered[0] as number) ^ 0xff;
    expect(
      await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pubKey, rawSig, tampered),
    ).toBe(false);
  });

  it("enforces exact rpId equality per WebAuthn §6.3.3 (rejects subdomain rpId mismatch)", async () => {
    expect(rpIdMatches("example.com", "example.com")).toBe(true);
    expect(rpIdMatches("untrusted.example.com", "example.com")).toBe(false);
    expect(rpIdMatches("notexample.com", "example.com")).toBe(false);
    expect(rpIdMatches("evil.com", "example.com")).toBe(false);

    const { passkey } = await createPasskeyCredential({
      rpId: "example.com",
      userId: toBase64Url(new Uint8Array([1, 2, 3])),
      userName: "bob@example.com",
      challenge: toBase64Url(new Uint8Array(32).fill(7)),
      origin: "https://example.com",
    });

    await expect(
      signPasskeyAssertion({
        passkey,
        challenge: toBase64Url(new Uint8Array(32).fill(8)),
        origin: "https://untrusted.example.com",
        rpId: "untrusted.example.com",
      }),
    ).rejects.toThrow("rp_id_mismatch");

    await expect(
      signPasskeyAssertion({
        passkey,
        challenge: toBase64Url(new Uint8Array(32).fill(8)),
        origin: "https://evil.com",
        rpId: "evil.com",
      }),
    ).rejects.toThrow("rp_id_mismatch");
  });

  it("enforces userId <= 100 chars in parseRequest", () => {
    const challenge = toBase64Url(new Uint8Array(32).fill(1));
    expect(
      parseRequest({
        type: "PASSKEY_CREATE",
        rpId: "example.com",
        userId: "a".repeat(100),
        userName: "alice",
        challenge,
      }),
    ).not.toBeNull();
    expect(
      parseRequest({
        type: "PASSKEY_CREATE",
        rpId: "example.com",
        userId: "a".repeat(101),
        userName: "alice",
        challenge,
      }),
    ).toBeNull();
  });
});

describe("desktop-bridge native messaging", () => {
  it("detects native messaging availability", () => {
    expect(hasNativeMessagingApi(null)).toBe(false);
    expect(hasNativeMessagingApi({})).toBe(false);
    expect(hasNativeMessagingApi({ sendNativeMessage: async () => ({}) })).toBe(true);
  });

  it("invokes sendNativeMessage at most ONCE (Promise-returning and callback-style)", async () => {
    const promiseSpy = vi.fn(async () => ({ ok: true, amk: "abc123" }));
    const res1 = await requestDesktopUnlock({ sendNativeMessage: promiseSpy });
    expect(promiseSpy).toHaveBeenCalledTimes(1);
    expect(promiseSpy).toHaveBeenCalledWith(DESKTOP_BRIDGE_HOST, {
      op: "unlock_request",
      origin: "extension",
    });
    expect(res1).toEqual({ ok: true, amk: "abc123" });

    // Even if a Promise-style mock returns undefined, it must NOT be called a second time.
    const undefSpy = vi.fn(() => undefined);
    const res2 = await requestDesktopUnlock({ sendNativeMessage: undefSpy });
    expect(undefSpy).toHaveBeenCalledTimes(1);
    expect(res2).toEqual({ ok: false, available: true, error: "desktop_unlock_failed" });

    // 3-arg callback-style runtime is also invoked exactly once.
    const cbCalls: unknown[] = [];
    const cbRuntime: NativeMessagingRuntime = {
      sendNativeMessage(app, msg, cb) {
        cbCalls.push([app, msg]);
        cb({ ok: true, amk: "cb-amk" });
      },
    };
    const res3 = await requestDesktopUnlock(cbRuntime);
    expect(cbCalls).toHaveLength(1);
    expect(res3).toEqual({ ok: true, amk: "cb-amk" });
  });

  it("falls back gracefully when native host is not installed or API is missing", async () => {
    expect(await requestDesktopUnlock(null)).toEqual({
      ok: false,
      available: false,
      error: "desktop_unavailable",
    });

    const missingHost: NativeMessagingRuntime = {
      sendNativeMessage: async () => {
        throw new Error("Specified native messaging host not found.");
      },
    };
    expect(await requestDesktopUnlock(missingHost)).toEqual({
      ok: false,
      available: false,
      error: "desktop_unavailable",
    });

    const cancelled: NativeMessagingRuntime = {
      sendNativeMessage: async () => ({ ok: false, error: "cancelled" }),
    };
    expect(await requestDesktopUnlock(cancelled)).toEqual({
      ok: false,
      available: true,
      error: "cancelled",
    });
  });

  it("checks desktop bridge ping availability", async () => {
    expect(await checkDesktopBridgeAvailable(null)).toBe(false);
    expect(
      await checkDesktopBridgeAvailable({
        sendNativeMessage: async () => ({ ok: true }),
      }),
    ).toBe(true);
    expect(
      await checkDesktopBridgeAvailable({
        sendNativeMessage: async () => {
          throw new Error("not installed");
        },
      }),
    ).toBe(false);
  });
});

describe("background router: PASSKEY_CREATE, PASSKEY_GET, UNLOCK_WITH_DESKTOP", () => {
  const contentSender = (url = "https://github.com/login"): RuntimeSender => ({
    id: fakeBrowser.runtime.id,
    url,
    frameId: 0,
    tab: { id: 1, url },
  });
  const popupSender = (): RuntimeSender => ({
    id: fakeBrowser.runtime.id,
    url: fakeBrowser.runtime.getURL("/popup.html"),
  });

  it("enforces PSL, pubKeyCredParams, excludeCredentials, exact rpId, and read-only itemDetail", async () => {
    const storage = new MemoryStorage();
    await offlineAccount(storage);
    const engine = new BackgroundEngine({
      clipboard: { write: async () => undefined },
      openVault: offlineVaultFactory(storage),
      packs: packs(),
    });
    await engine.init();

    const challenge = toBase64Url(new Uint8Array(32).fill(9));
    const userId = toBase64Url(new TextEncoder().encode("octocat-id"));

    // Locked -> transparent fallback.
    const lockedRes = await route(
      engine,
      {
        type: "PASSKEY_CREATE",
        rpId: "github.com",
        rpName: "GitHub",
        userId,
        userName: "octocat",
        challenge,
      },
      contentSender(),
    );
    expect(lockedRes).toEqual({ ok: true, data: { handled: false, reason: "locked" } });

    await engine.unlock(PASSWORD);

    // Public suffix claim MUST be rejected.
    const pslRes = await route(
      engine,
      {
        type: "PASSKEY_CREATE",
        rpId: "com",
        userId,
        userName: "octocat",
        challenge,
      },
      contentSender("https://evil.com/login"),
    );
    expect(pslRes).toEqual({ ok: true, data: { handled: false, reason: "origin_disallowed" } });

    // pubKeyCredParams without -7 (ES256) MUST be rejected.
    const algRes = await route(
      engine,
      {
        type: "PASSKEY_CREATE",
        rpId: "github.com",
        userId,
        userName: "octocat",
        challenge,
        pubKeyCredParams: [-257],
      },
      contentSender(),
    );
    expect(algRes).toEqual({ ok: true, data: { handled: false, reason: "unsupported_algorithm" } });

    // Valid creation succeeds.
    const createRes = (await route(
      engine,
      {
        type: "PASSKEY_CREATE",
        rpId: "github.com",
        rpName: "GitHub",
        userId,
        userName: "octocat",
        challenge,
        pubKeyCredParams: [-7, -257],
      },
      contentSender(),
    )) as { ok: true; data: PasskeyCreateResponse };
    expect(createRes.ok).toBe(true);
    expect(createRes.data.handled).toBe(true);
    if (!createRes.data.handled) throw new Error("expected handled");
    const createdId = createRes.data.credential.id;

    // excludeCredentials matching an existing Liso passkey returns InvalidStateError.
    const exclRes = await route(
      engine,
      {
        type: "PASSKEY_CREATE",
        rpId: "github.com",
        userId,
        userName: "octocat",
        challenge,
        excludeCredentialIds: [createdId],
      },
      contentSender(),
    );
    expect(exclRes).toEqual({
      ok: true,
      data: { handled: false, reason: "excluded", error: "InvalidStateError" },
    });

    // Subdomain claiming its own rpId ("untrusted.github.com") MUST NOT sign with "github.com" passkey.
    const subGetRes = await route(
      engine,
      {
        type: "PASSKEY_GET",
        rpId: "untrusted.github.com",
        challenge: toBase64Url(new Uint8Array(32).fill(10)),
      },
      contentSender("https://untrusted.github.com/login"),
    );
    expect(subGetRes).toEqual({ ok: true, data: { handled: false, reason: "no_match" } });

    // Exact rpId "github.com" succeeds and keeps signCount=0.
    const getRes = (await route(
      engine,
      {
        type: "PASSKEY_GET",
        rpId: "github.com",
        challenge: toBase64Url(new Uint8Array(32).fill(10)),
        allowCredentialIds: [createdId],
      },
      contentSender(),
    )) as { ok: true; data: PasskeyGetResponse };
    expect(getRes.ok).toBe(true);
    expect(getRes.data.handled).toBe(true);
    if (!getRes.data.handled) throw new Error("expected handled");
    expect(getRes.data.credential.id).toBe(createdId);
    const authData = fromBase64Url(getRes.data.credential.response.authenticatorData);
    expect(Array.from(authData.slice(33, 37))).toEqual([0, 0, 0, 0]);

    // itemDetail exposes read-only non-sensitive summary for passkey field.
    const items = engine.current.items();
    const saved = items[0];
    if (!saved) throw new Error("expected saved item");
    const detail = (await route(
      engine,
      { type: "item.get", vaultId: saved.vaultId, recordId: saved.recordId },
      popupSender(),
    )) as { ok: true; data: ItemDetail };
    const pkField = detail.data.fields.find((f) => f.type === "passkey");
    expect(pkField).toBeDefined();
    expect(pkField?.sensitive).toBe(false);
    expect(pkField?.value).toBe("github.com · octocat");

    // Disabled passkeyProvider -> falls back cleanly.
    await engine.setSettings({ passkeyProvider: false });
    const disabledRes = await route(
      engine,
      {
        type: "PASSKEY_GET",
        rpId: "github.com",
        challenge: toBase64Url(new Uint8Array(32).fill(11)),
      },
      contentSender(),
    );
    expect(disabledRes).toEqual({ ok: true, data: { handled: false, reason: "disabled" } });
  });

  it("unlocks the vault via UNLOCK_WITH_DESKTOP and caches desktop.available ping", async () => {
    const storage = new MemoryStorage();
    await offlineAccount(storage);

    let capturedAmk = "";
    const sendNativeMessage = vi.fn(async (_app: string, msg: Record<string, unknown>) => {
      if (msg.op === "ping") return { ok: true };
      return { ok: true, amk: capturedAmk };
    });
    const engine = new BackgroundEngine({
      clipboard: { write: async () => undefined },
      openVault: offlineVaultFactory(storage),
      packs: packs(),
      nativeMessaging: { sendNativeMessage },
    });
    await engine.init();
    await engine.unlock(PASSWORD);
    const amkBytes = engine.current.exportAmk();
    capturedAmk = b64(amkBytes);
    amkBytes.fill(0);
    await engine.lock();
    expect(engine.current.isUnlocked).toBe(false);

    // Calling desktop.available twice within cache TTL pings native host only once.
    expect(await route(engine, { type: "desktop.available" }, popupSender())).toEqual({
      ok: true,
      data: true,
    });
    expect(await route(engine, { type: "desktop.available" }, popupSender())).toEqual({
      ok: true,
      data: true,
    });
    expect(sendNativeMessage).toHaveBeenCalledTimes(1);

    const unlockRes = (await route(engine, { type: "UNLOCK_WITH_DESKTOP" }, popupSender())) as {
      ok: true;
      data: StatusData;
    };
    expect(unlockRes.ok).toBe(true);
    expect(unlockRes.data.unlocked).toBe(true);
    expect(sendNativeMessage).toHaveBeenCalledTimes(2);
  });
});
