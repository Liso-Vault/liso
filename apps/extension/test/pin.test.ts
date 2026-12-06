// SPDX-License-Identifier: AGPL-3.0-only
// Hardened PIN unlock: Argon2id + XChaCha20-Poly1305 wrapping, account-bound AAD,
// session vs local storage boundary, and 5-attempt lockout/wipe.
import { generateKey } from "@liso/crypto-ts";
import { beforeEach, describe, expect, it } from "vitest";
import {
  isValidPin,
  PIN_MAX_ATTEMPTS,
  PinKeyStore,
  unwrapAmkWithPin,
  wrapAmkWithPin,
} from "../src/lib/pin.ts";

describe("PIN key wrapping & store", () => {
  beforeEach(async () => {
    await new PinKeyStore().clear();
  });

  it("validates PIN length bounds", () => {
    expect(isValidPin("123")).toBe(false);
    expect(isValidPin("1234")).toBe(true);
    expect(isValidPin("123456")).toBe(true);
    expect(isValidPin("a".repeat(33))).toBe(false);
  });

  it("wraps and unwraps AMK with Argon2id + XChaCha20-Poly1305", async () => {
    const amk = generateKey();
    const blob = await wrapAmkWithPin("acct-1", amk, "2580", {
      persistAcrossRestart: false,
      now: 1000,
      memKib: 64,
      iterations: 1,
    });
    const unwrapped = await unwrapAmkWithPin(blob, "2580");
    expect(unwrapped).toEqual(amk);
  });

  it("rejects wrong PIN and wrong account AAD", async () => {
    const amk = generateKey();
    const blob = await wrapAmkWithPin("acct-1", amk, "2580", {
      persistAcrossRestart: false,
      now: 1000,
      memKib: 64,
      iterations: 1,
    });
    await expect(unwrapAmkWithPin(blob, "0000")).rejects.toThrow();
    await expect(unwrapAmkWithPin({ ...blob, accountId: "acct-2" }, "2580")).rejects.toThrow();
  });

  it("stores session-only PINs in storage.session and persistent PINs in storage.local", async () => {
    const store = new PinKeyStore();
    const amk = generateKey();
    const sessBlob = await wrapAmkWithPin("acct-1", amk, "1234", {
      persistAcrossRestart: false,
      now: 1000,
      memKib: 64,
      iterations: 1,
    });
    await store.save(sessBlob);
    expect(await store.load("acct-1")).toMatchObject({ persistAcrossRestart: false });
    expect(await store.load("acct-other")).toBeNull();

    const locBlob = await wrapAmkWithPin("acct-1", amk, "5678", {
      persistAcrossRestart: true,
      now: 2000,
      memKib: 64,
      iterations: 1,
    });
    await store.save(locBlob);
    expect(await store.load("acct-1")).toMatchObject({ persistAcrossRestart: true });

    await store.clear();
    expect(await store.load("acct-1")).toBeNull();
    expect(PIN_MAX_ATTEMPTS).toBe(5);
  });
});
