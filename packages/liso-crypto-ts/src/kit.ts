import { entropyToMnemonic } from "./bip39.js";
import {
  bytesEqual,
  concatBytes,
  fromBase64Url,
  fromUtf8,
  readU16,
  requireLength,
  toBase64Url,
  u16,
  utf8,
} from "./encoding.js";
import { fail } from "./errors.js";
import { sha256 } from "./hash.js";

export const KIT_PREFIX = "LISO2K:";
export const KIT_VERSION = 0x01;
export const KIT_MAX_SERVER_URL = 1024;

export interface EmergencyKit {
  accountId: Uint8Array;
  /** BIP-39 entropy of the recovery phrase (16 or 32 bytes). */
  entropy: Uint8Array;
  /** Sync server URL; "" means the default Liso Cloud. */
  serverUrl: string;
}

/** SPEC §13: "LISO2K:" ‖ base64url(v ‖ account_id ‖ u8 len ‖ entropy ‖ u16 len ‖ url ‖ SHA-256(...)[0..4]). */
export function encodeEmergencyKit(kit: EmergencyKit): string {
  requireLength(kit.accountId, 16, "accountId");
  if (kit.entropy.length !== 16 && kit.entropy.length !== 32)
    fail("invalid_argument", "entropy must be 16 or 32 bytes");
  const url = utf8(kit.serverUrl);
  if (url.length > KIT_MAX_SERVER_URL) fail("invalid_argument", "server URL too long");
  const body = concatBytes(
    Uint8Array.of(KIT_VERSION),
    kit.accountId,
    Uint8Array.of(kit.entropy.length),
    kit.entropy,
    u16(url.length),
    url,
  );
  return KIT_PREFIX + toBase64Url(concatBytes(body, sha256(body).subarray(0, 4)));
}

export function decodeEmergencyKit(text: string): EmergencyKit & { mnemonic: string } {
  const t = text.trim();
  if (!t.startsWith(KIT_PREFIX)) fail("malformed", "missing LISO2K: prefix");
  const b = fromBase64Url(t.slice(KIT_PREFIX.length));
  if (b.length < 1 + 16 + 1 + 16 + 2 + 4) fail("malformed", "kit too short");
  const body = b.subarray(0, b.length - 4);
  if (!bytesEqual(sha256(body).subarray(0, 4), b.subarray(b.length - 4)))
    fail("invalid_checksum", "kit checksum");
  if (body[0] !== KIT_VERSION) fail("unsupported", "kit version");
  const entLen = body[17] as number;
  if (entLen !== 16 && entLen !== 32) fail("malformed", "entropy length");
  const urlOff = 18 + entLen;
  if (body.length < urlOff + 2) fail("malformed", "kit too short");
  const urlLen = readU16(body, urlOff);
  if (urlLen > KIT_MAX_SERVER_URL || body.length !== urlOff + 2 + urlLen)
    fail("malformed", "server URL length");
  const entropy = body.slice(18, urlOff);
  return {
    accountId: body.slice(1, 17),
    entropy,
    serverUrl: fromUtf8(body.subarray(urlOff + 2)),
    mnemonic: entropyToMnemonic(entropy),
  };
}
