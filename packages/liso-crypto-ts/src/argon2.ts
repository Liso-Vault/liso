import { concatBytes, readU32, requireLength, u8, u32, utf8 } from "./encoding.js";
import { fail } from "./errors.js";
import { randomBytes, sodium } from "./sodium.js";

export const KDF_ALG_ARGON2ID13 = 0x01;
export const KDF_PARAMS_LENGTH = 26;
export const DEFAULT_ARGON2_MEM_KIB = 65536;
export const DEFAULT_ARGON2_ITERATIONS = 3;
export const ARGON2_MIN_MEM_KIB = 8;
export const ARGON2_MAX_MEM_KIB = 1048576;
export const ARGON2_MAX_ITERATIONS = 10;
export const ARGON2_WRITER_MIN_MEM_KIB = 65536;
export const ARGON2_WRITER_MIN_ITERATIONS = 2;
/** Client-side DoS cap for Argon2id slots (Audit C4c): 256 MiB, t <= 6. */
export const ARGON2_CLIENT_MAX_MEM_KIB = 262144;
export const ARGON2_CLIENT_MAX_ITERATIONS = 6;

export interface KdfParams {
  alg: "argon2id13";
  /** Memory in KiB (libsodium memlimit = memKib * 1024). */
  memKib: number;
  /** Passes (libsodium opslimit). */
  iterations: number;
  /** Must be 1 (libsodium supports p = 1 only). */
  parallelism: number;
  /** 16-byte salt. */
  salt: Uint8Array;
}

/** Fresh params with a random salt; defaults m = 64 MiB, t = 3, p = 1. */
export function newKdfParams(opts: { memKib?: number; iterations?: number } = {}): KdfParams {
  const p: KdfParams = {
    alg: "argon2id13",
    memKib: opts.memKib ?? DEFAULT_ARGON2_MEM_KIB,
    iterations: opts.iterations ?? DEFAULT_ARGON2_ITERATIONS,
    parallelism: 1,
    salt: randomBytes(16),
  };
  validateKdfParams(p);
  return p;
}

export function validateKdfParams(p: KdfParams): void {
  if (p.alg !== "argon2id13") fail("unsupported", "KDF algorithm");
  if (p.parallelism !== 1) fail("unsupported", "Argon2 parallelism must be 1");
  if (
    !Number.isInteger(p.memKib) ||
    p.memKib < ARGON2_MIN_MEM_KIB ||
    p.memKib > ARGON2_MAX_MEM_KIB
  ) {
    fail("unsupported", "Argon2 memory out of range");
  }
  if (!Number.isInteger(p.iterations) || p.iterations < 1 || p.iterations > ARGON2_MAX_ITERATIONS) {
    fail("unsupported", "Argon2 iterations out of range");
  }
  requireLength(p.salt, 16, "salt");
}

/** SPEC §3.1 writer floor (Audit C4a): m >= 64 MiB, t >= 2, p = 1. */
export function assertWriterKdfParams(p: KdfParams): void {
  validateKdfParams(p);
  if (p.memKib < ARGON2_WRITER_MIN_MEM_KIB || p.iterations < ARGON2_WRITER_MIN_ITERATIONS) {
    fail("invalid_argument", "Argon2 writer params below spec floor (m >= 65536 KiB, t >= 2)");
  }
}

/** Client-side DoS cap (Audit C4c): rejects m > 256 MiB or t > 6 with `unsupported`. */
export function assertClientKdfParams(p: KdfParams): void {
  validateKdfParams(p);
  if (p.memKib > ARGON2_CLIENT_MAX_MEM_KIB || p.iterations > ARGON2_CLIENT_MAX_ITERATIONS) {
    fail("unsupported", "Argon2 params exceed client memory/iteration cap");
  }
}

/** SPEC §3.1: alg u8 ‖ m_kib u32 ‖ t u32 ‖ p u8 ‖ salt(16). */
export function encodeKdfParams(p: KdfParams): Uint8Array {
  validateKdfParams(p);
  return concatBytes(
    u8(KDF_ALG_ARGON2ID13),
    u32(p.memKib),
    u32(p.iterations),
    u8(p.parallelism),
    p.salt,
  );
}

export function decodeKdfParams(bytes: Uint8Array): KdfParams {
  if (bytes.length < KDF_PARAMS_LENGTH) fail("malformed", "KDF params too short");
  if (bytes[0] !== KDF_ALG_ARGON2ID13) fail("unsupported", "KDF algorithm");
  const p: KdfParams = {
    alg: "argon2id13",
    memKib: readU32(bytes, 1),
    iterations: readU32(bytes, 5),
    parallelism: bytes[9] as number,
    salt: bytes.slice(10, 26),
  };
  validateKdfParams(p);
  return p;
}

/** Argon2id v1.3 (libsodium crypto_pwhash), 32-byte output. Passwords are UTF-8, not normalized. */
export function deriveArgon2idKey(password: string | Uint8Array, params: KdfParams): Uint8Array {
  validateKdfParams(params);
  const pw = typeof password === "string" ? utf8(password) : password;
  const s = sodium();
  return s.crypto_pwhash(
    32,
    pw,
    params.salt,
    params.iterations,
    params.memKib * 1024,
    s.crypto_pwhash_ALG_ARGON2ID13,
  );
}
