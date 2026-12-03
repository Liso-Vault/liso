/** Error codes shared with the Dart implementation and the spec vectors. */
export type LisoErrorCode =
  | "malformed"
  | "unsupported"
  | "auth_failed"
  | "truncated"
  | "too_large"
  | "invalid_mnemonic"
  | "invalid_checksum"
  | "invalid_argument";

export class LisoCryptoError extends Error {
  readonly code: LisoErrorCode;

  constructor(code: LisoErrorCode, message?: string) {
    super(message ? `${code}: ${message}` : code);
    this.name = "LisoCryptoError";
    this.code = code;
  }
}

export function fail(code: LisoErrorCode, message?: string): never {
  throw new LisoCryptoError(code, message);
}
