import { z } from "zod";
import { PROTOCOL_VERSION, RegistrationMode, SemVer, TimestampMs } from "./common.ts";
import { def } from "./registry.ts";

/** Clients send their version; the server answers 426 `client_outdated` below `min_client_version`. */
export const CLIENT_VERSION_HEADER = "X-Liso-Client-Version";
/** Present on every server response (PLAN §6.3). */
export const MIN_CLIENT_VERSION_HEADER = "X-Liso-Min-Client-Version";

export const Capabilities = def(
  "Capabilities",
  z.object({
    /** False when the server has no R2 binding: clients hide file features. */
    files: z.boolean(),
    registration_mode: RegistrationMode,
    /** True until the first (admin) account exists on `owner`/`invite` servers. */
    setup_required: z.boolean(),
    pairing: z.boolean(),
    max_record_bytes: z.number().int().positive(),
    file_part_bytes: z.number().int().positive(),
    max_mutations_per_batch: z.number().int().positive(),
    /** The server supports `POST /v1/account/moved` (read-only after a move, kept after deletion). */
    moved_notice: z.boolean().optional(),
    /** The server relays agent approvals (`/v1/approvals`). Absent from older servers. */
    agent_approvals: z.boolean().optional(),
    /** Relays `trust_seconds` answers ("Trust this agent"). */
    agent_trust: z.boolean().optional(),
    /** Push providers this server can send through (`PushProvider` values; `socket` is implied). */
    push: z.array(z.string().max(32)).max(16).optional(),
  }),
);
export type Capabilities = z.infer<typeof Capabilities>;

/** `GET /v1/meta` (unauthenticated). */
export const MetaResponse = def(
  "MetaResponse",
  z.object({
    server: z.literal("liso-sync"),
    server_version: SemVer,
    protocol: z.literal(PROTOCOL_VERSION),
    min_client_version: SemVer,
    capabilities: Capabilities,
    time: TimestampMs,
  }),
);
export type MetaResponse = z.infer<typeof MetaResponse>;

/**
 * QR / link payload printed by `selfhost/deploy.sh` so the app can connect to a self-hosted
 * server (and pre-fill the one-time setup code for the first account).
 */
export const ServerConnectQr = def(
  "ServerConnectQr",
  z.object({
    v: z.literal(1),
    kind: z.literal("liso-server"),
    server_url: z.string().url(),
    setup_code: z.string().min(6).max(128).optional(),
  }),
);
export type ServerConnectQr = z.infer<typeof ServerConnectQr>;
