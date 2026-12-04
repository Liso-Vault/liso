import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { beforeAll, describe, expect, it } from "vitest";
import * as L from "../src/index.js";

type V = any;

const vectorsDir = join(
  dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
  "crypto-spec",
  "vectors",
);
const v: V = JSON.parse(readFileSync(join(vectorsDir, "send-and-signing.json"), "utf8"));

function expectError(fn: () => unknown, code: L.LisoErrorCode): void {
  let caught: unknown;
  try {
    fn();
  } catch (e) {
    caught = e;
  }
  expect(caught, `expected ${code}`).toBeInstanceOf(L.LisoCryptoError);
  expect((caught as L.LisoCryptoError).code).toBe(code);
}

beforeAll(async () => {
  await L.ready();
});

describe("send-and-signing.json: Liso Send v1", () => {
  it.each(v.send.valid as V[])("valid: $name", (c) => {
    const payload: L.SendPayload = {
      title: c.payload.title,
      text: c.payload.text,
      ...(c.payload.notes !== undefined ? { notes: c.payload.notes } : {}),
      createdAt: c.payload.created_at,
    };

    const sealed = L.sealSendPayload(payload, {
      ...(c.password ? { password: c.password } : {}),
      ...(c.mem_kib !== undefined ? { memKib: c.mem_kib } : {}),
      ...(c.iterations !== undefined ? { iterations: c.iterations } : {}),
      linkKey: L.fromHex(c.link_key),
      nonce: L.fromHex(c.nonce),
      ...(c.salt !== undefined ? { salt: L.fromHex(c.salt) } : {}),
    });
    expect(sealed.keyB64Url).toBe(c.key_b64url);
    expect(sealed.ciphertext).toBe(c.ciphertext);

    const opened = L.openSendPayload(
      c.ciphertext,
      c.key_b64url,
      c.password ? { password: c.password } : {},
    );
    expect(opened).toEqual(payload);
  });

  it.each(v.send.invalid as V[])("invalid: $name", (c) => {
    expectError(
      () =>
        L.openSendPayload(c.ciphertext, c.key_b64url, c.password ? { password: c.password } : {}),
      c.error,
    );
  });

  it("round-trips random keys with and without password", () => {
    const p1: L.SendPayload = {
      title: "One-time code",
      text: "839-201",
      notes: "Expires soon",
      createdAt: 1730000123456,
    };
    const s1 = L.sealSendPayload(p1);
    expect(L.fromBase64Url(s1.keyB64Url).length).toBe(32);
    expect(L.openSendPayload(s1.ciphertext, s1.keyB64Url)).toEqual(p1);

    const p2: L.SendPayload = {
      title: "Protected note",
      text: "secret payload",
      createdAt: 1730000123999,
    };
    const s2 = L.sealSendPayload(p2, { password: "pw", memKib: 256, iterations: 2 });
    expect(L.openSendPayload(s2.ciphertext, s2.keyB64Url, { password: "pw" })).toEqual(p2);
  });

  it("enforces Argon2id DoS caps on untrusted Send envelopes", () => {
    const keyB64Url = L.toBase64Url(new Uint8Array(32).fill(7));
    const nonce = L.toBase64Url(new Uint8Array(24).fill(8));
    const salt = L.toBase64Url(new Uint8Array(16).fill(9));
    const ct = L.toBase64Url(new Uint8Array(32).fill(1));

    const highMemEnv = L.toBase64Url(
      L.utf8(
        JSON.stringify({
          v: 1,
          pw: true,
          salt,
          m: L.SEND_MAX_OPEN_ARGON2_MEM_KIB + 1,
          t: 2,
          p: 1,
          n: nonce,
          ct,
        }),
      ),
    );
    expectError(() => L.openSendPayload(highMemEnv, keyB64Url, { password: "pw" }), "unsupported");

    const highIterEnv = L.toBase64Url(
      L.utf8(
        JSON.stringify({
          v: 1,
          pw: true,
          salt,
          m: 256,
          t: L.SEND_MAX_OPEN_ARGON2_ITERATIONS + 1,
          p: 1,
          n: nonce,
          ct,
        }),
      ),
    );
    expectError(() => L.openSendPayload(highIterEnv, keyB64Url, { password: "pw" }), "unsupported");
  });
});

describe("send-and-signing.json: Armored Hybrid Signed Messages v2", () => {
  const sigSec = v.armored_signing;

  it.each(sigSec.valid as V[])("valid: $name", (c) => {
    const kp = L.signingKeyPairFromSeed(L.fromHex(sigSec.identity_seed));
    const pqKp = L.mldsa65KeyPairFromSeed(L.fromHex(sigSec.pq_identity_seed));
    expect(L.toHex(kp.publicKey)).toBe(sigSec.identity_public_key);
    expect(L.toBase64Url(kp.publicKey)).toBe(sigSec.public_key_b64url);
    expect(L.toHex(pqKp.publicKey)).toBe(sigSec.pq_identity_public_key);
    expect(L.toBase64Url(pqKp.publicKey)).toBe(sigSec.pq_public_key_b64url);
    expect(L.lisoId(kp.publicKey, pqKp.publicKey)).toBe(sigSec.signer);

    // Non-CRLF vectors match signArmoredTextV2 (deterministic) byte-for-byte
    if (!c.armored.includes("\r\n")) {
      const signed = L.signArmoredTextV2(c.message, kp.secretKey, pqKp.secretKey, {
        signer: sigSec.signer,
        publicKey: kp.publicKey,
        pqPublicKey: pqKp.publicKey,
        deterministic: true,
      });
      expect(signed).toBe(c.armored);
    }

    const verified = L.verifyArmoredText(c.armored, {
      expectedPublicKey: sigSec.public_key_b64url,
      expectedPqPublicKey: sigSec.pq_public_key_b64url,
    });
    expect(verified.message).toBe(c.expected_message);
    expect(verified.signer).toBe(sigSec.signer);
    expect(verified.publicKey).toBe(sigSec.public_key_b64url);
    expect(verified.pqPublicKey).toBe(sigSec.pq_public_key_b64url);
    expect(verified.quantumSafe).toBe(true);
  });

  it.each(sigSec.invalid as V[])("invalid: $name", (c) => {
    expectError(
      () =>
        L.verifyArmoredText(c.armored, {
          ...(c.expected_public_key ? { expectedPublicKey: c.expected_public_key } : {}),
          ...(c.expected_pq_public_key ? { expectedPqPublicKey: c.expected_pq_public_key } : {}),
        }),
      c.error,
    );
  });

  it("round-trips random hybrid keypair including empty message and domain-separated text", () => {
    const ks = L.generateAccountKeyset();
    const signer = L.lisoId(ks.identityPublicKey, ks.pqIdentityPublicKey);
    for (const message of ["", 'liso/v2/sig/key_binding\n{"account_id":"x","v":1}', "a\u0000b"]) {
      const armored = L.signArmoredTextV2(message, ks.identitySecretKey, ks.pqIdentitySecretKey, {
        signer,
        publicKey: ks.identityPublicKey,
        pqPublicKey: ks.pqIdentityPublicKey,
      });
      const verified = L.verifyArmoredText(armored, {
        expectedPublicKey: ks.identityPublicKey,
        expectedPqPublicKey: ks.pqIdentityPublicKey,
      });
      expect(verified.message).toBe(message);
      expect(verified.signer).toBe(signer);
      expect(verified.publicKey).toBe(L.toBase64Url(ks.identityPublicKey));
      expect(verified.pqPublicKey).toBe(L.toBase64Url(ks.pqIdentityPublicKey));
      expect(verified.quantumSafe).toBe(true);
    }
  });
});
