import sodiumModule from "libsodium-wrappers-sumo";
import { fail } from "./errors.js";

type Sodium = typeof sodiumModule;

let instance: Sodium | undefined;

/** Loads libsodium (WASM). Await once before calling any other function. */
export async function ready(): Promise<void> {
  if (instance) return;
  await sodiumModule.ready;
  instance = sodiumModule;
}

export function sodium(): Sodium {
  if (!instance) fail("invalid_argument", "call ready() before using @liso/crypto-ts");
  return instance;
}

/** Cryptographically secure random bytes (libsodium randombytes_buf). */
export function randomBytes(length: number): Uint8Array {
  return sodium().randombytes_buf(length);
}

/** Overwrites a buffer with zeros (best effort in JS). */
export function wipe(bytes: Uint8Array): void {
  bytes.fill(0);
}
