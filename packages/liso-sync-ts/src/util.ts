// SPDX-License-Identifier: Apache-2.0
import { fromBase64Url, randomBytes, toBase64Url, toHex } from "@liso/crypto-ts";

export const b64 = toBase64Url;
export const unb64 = fromBase64Url;

/** RFC 9562 UUIDv7 (48-bit ms timestamp, random rest), lowercase canonical text. */
export function uuidv7(nowMs: number = Date.now()): string {
  const b = randomBytes(16);
  let t = nowMs;
  for (let i = 5; i >= 0; i--) {
    b[i] = t % 256;
    t = Math.floor(t / 256);
  }
  b[6] = ((b[6] as number) & 0x0f) | 0x70;
  b[8] = ((b[8] as number) & 0x3f) | 0x80;
  const h = toHex(b);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

/** Uniform random integer in [0, n) by rejection sampling over 32-bit values. */
export function randomInt(n: number): number {
  if (!Number.isInteger(n) || n <= 0 || n > 2 ** 32) throw new RangeError("randomInt bound");
  const limit = 2 ** 32 - (2 ** 32 % n);
  for (;;) {
    const r = randomBytes(4);
    const v =
      (((r[0] as number) << 24) |
        ((r[1] as number) << 16) |
        ((r[2] as number) << 8) |
        (r[3] as number)) >>>
      0;
    if (v < limit) return v % n;
  }
}

/** Constant-time comparison of two byte arrays. */
export function constantTimeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= (a[i] as number) ^ (b[i] as number);
  return d === 0;
}

export function sleep(ms: number): Promise<void> {
  return new Promise((r) => setTimeout(r, ms));
}

/** Lowercase origin with no trailing slash, as SPEC §10.2 binds it. */
export function normalizeServerUrl(url: string): string {
  const u = new URL(url);
  return `${u.protocol}//${u.host}`.toLowerCase();
}

/** A tiny typed event emitter (no Node `events`). */
export class Emitter<E extends Record<string, unknown>> {
  private readonly handlers = new Map<keyof E, Set<(v: never) => void>>();

  on<K extends keyof E>(event: K, fn: (value: E[K]) => void): () => void {
    let set = this.handlers.get(event);
    if (!set) {
      set = new Set();
      this.handlers.set(event, set);
    }
    set.add(fn as (v: never) => void);
    return () => set?.delete(fn as (v: never) => void);
  }

  emit<K extends keyof E>(event: K, value: E[K]): void {
    for (const fn of this.handlers.get(event) ?? []) {
      try {
        (fn as (v: E[K]) => void)(value);
      } catch {
        // listeners must not break the engine
      }
    }
  }
}

/** Serializes async work (one at a time, in call order). */
export class Mutex {
  private tail: Promise<unknown> = Promise.resolve();

  run<T>(fn: () => Promise<T>): Promise<T> {
    const next = this.tail.then(fn, fn);
    this.tail = next.catch(() => undefined);
    return next;
  }
}
