import type { AccountDO } from "./durable/account.ts";
import type { PairingDO } from "./durable/pairing.ts";
import type { VaultDO } from "./durable/vault.ts";

/** Bindings and variables (see wrangler.jsonc and .dev.vars.example). */
export interface Env {
  ACCOUNT: DurableObjectNamespace<AccountDO>;
  VAULT: DurableObjectNamespace<VaultDO>;
  PAIRING: DurableObjectNamespace<PairingDO>;
  DB: D1Database;
  /** Optional: without it `capabilities.files` is false. */
  FILES?: R2Bucket;
  RL_AUTH?: RateLimit;
  RL_RECOVERY?: RateLimit;
  RL_PAIRING?: RateLimit;
  RL_REGISTER?: RateLimit;

  /** Secret (>= 32 chars) for access tokens and challenges. */
  TOKEN_SECRET?: string;
  /** Secret one-time setup code for the first (admin) account on owner/invite servers. */
  SETUP_CODE?: string;
  /** owner (default) | invite | open */
  REGISTRATION_MODE?: string;
  MIN_CLIENT_VERSION?: string;
  /** Comma-separated CORS origin allowlist (web app, extension origins). */
  CORS_ORIGINS?: string;
  /** "off" disables rate limiting (tests, trusted LAN). */
  RATE_LIMITS?: string;
  /** Seconds before an uncommitted upload is deleted (default 86400). */
  STALE_UPLOAD_SECONDS?: string;
}
