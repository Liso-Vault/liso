import { ERROR_STATUS, type ErrorCode } from "@liso/contracts";

const PREFIX = "liso-error:";

/**
 * A typed API error. Durable Object RPC only carries an error's message across the boundary,
 * so the code is encoded in the message and decoded again by `toApiError`.
 */
export class ApiError extends Error {
  readonly code: ErrorCode;
  readonly details: unknown;

  constructor(code: ErrorCode, message: string = code, details?: unknown) {
    super(`${PREFIX}${code}:${message}`);
    this.code = code;
    this.details = details;
  }

  get status(): number {
    return ERROR_STATUS[this.code];
  }

  get publicMessage(): string {
    return this.message.slice(PREFIX.length + this.code.length + 1);
  }
}

export function fail(code: ErrorCode, message?: string, details?: unknown): never {
  throw new ApiError(code, message, details);
}

/** Recovers an ApiError from anything thrown locally or across a DO RPC boundary. */
export function toApiError(err: unknown): ApiError | null {
  if (err instanceof ApiError) return err;
  if (err instanceof Error) {
    const i = err.message.indexOf(PREFIX);
    if (i >= 0) {
      const rest = err.message.slice(i + PREFIX.length);
      const colon = rest.indexOf(":");
      const code = rest.slice(0, colon) as ErrorCode;
      if (code in ERROR_STATUS) return new ApiError(code, rest.slice(colon + 1));
    }
  }
  return null;
}
