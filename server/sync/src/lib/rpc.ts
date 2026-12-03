import type { ErrorCode } from "@liso/contracts";
import { ApiError, toApiError } from "./errors.ts";

/**
 * Durable Object RPC carries only an error's message, and every thrown error is logged as an
 * exception. Public RPC methods therefore return typed API errors as a marked value, and the
 * caller-side stub wrapper throws them again as `ApiError` (with details intact).
 */
const MARK = "__liso_api_error__";

interface Marked {
  [MARK]: { code: ErrorCode; message: string; details?: unknown };
}

function isMarked(v: unknown): v is Marked {
  return typeof v === "object" && v !== null && MARK in v;
}

// biome-ignore lint/suspicious/noExplicitAny: wraps arbitrary class prototypes
export function exposeRpc(cls: { prototype: any }, methods: readonly string[]): void {
  for (const name of methods) {
    const orig = cls.prototype[name] as (...a: unknown[]) => unknown;
    if (typeof orig !== "function") throw new Error(`exposeRpc: ${name} is not a method`);
    cls.prototype[name] = async function (this: unknown, ...args: unknown[]) {
      try {
        return await orig.apply(this, args);
      } catch (err) {
        const api = toApiError(err);
        if (!api) throw err;
        const out: Marked = { [MARK]: { code: api.code, message: api.publicMessage } };
        if (api.details !== undefined) out[MARK].details = api.details;
        return out;
      }
    };
  }
}

/** Wraps a DO stub so marked errors returned by `exposeRpc` methods are thrown as ApiError. */
export function rpcStub<T extends object>(stub: T): T {
  return new Proxy(stub, {
    get(target, prop) {
      // biome-ignore lint/suspicious/noExplicitAny: forwarding to the RPC stub
      const t = target as any;
      if (
        typeof prop !== "string" ||
        prop === "fetch" ||
        prop === "then" ||
        prop === "id" ||
        prop === "name"
      ) {
        const v = t[prop];
        return typeof v === "function" ? v.bind(target) : v;
      }
      return async (...args: unknown[]) => {
        const r = await t[prop](...args);
        if (isMarked(r)) throw new ApiError(r[MARK].code, r[MARK].message, r[MARK].details);
        return r;
      };
    },
  });
}
