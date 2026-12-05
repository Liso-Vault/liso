import { z } from "zod";
import {
  B64Url,
  b64urlOf,
  DevicePlatform,
  KemAlgorithm,
  Sha256Hash,
  TimestampMs,
  XWingPublicKey,
} from "./common.ts";
import { ErrorCode } from "./errors.ts";
import { def } from "./registry.ts";

/**
 * QR device pairing (PLAN §5.3) through an ephemeral `PairingDO` (TTL 120 s).
 *
 * 1. New device: `POST /v1/pairing` -> `{pairing_id, secret}`; shows QR `PairingQr`.
 *    Opens `GET /v1/pairing/:pairing_id/ws` and sends `hello_new {secret}` first.
 * 2. Approver (signed in, after re-auth) opens the same socket and sends `hello_approver {token}`.
 *    The server sends it `peer_info` (platform, server-observed location) and tells the new
 *    device `approver_joined`.
 * 3. Approver shows a 6-digit code; the user types it on the new device, which sends
 *    `code_proof {mac}` with mac = HMAC-SHA256(key = utf8(code),
 *    msg = signingBytes("pairing_code", PairingCodeTranscript)). The server relays it.
 *    The approver verifies and answers `code_result {ok}`; the server sends both sides
 *    `code_verdict`. After 3 failures the channel closes (`attempts_exhausted`).
 * 4. On success the approver sends `grant {sealed}` (crypto_box_seal to eph_pub of
 *    `{account_id, AMK, enrollment_grant}`), relayed to the new device; then the channel closes
 *    with `completed`. The new device enrolls via `POST /v1/devices/enroll`.
 */

export const PairingCreateRequest = def(
  "PairingCreateRequest",
  z.object({
    kem: KemAlgorithm,
    eph_pub: XWingPublicKey,
    platform: DevicePlatform,
    device_name: z.string().min(1).max(64).optional(),
  }),
);
export type PairingCreateRequest = z.infer<typeof PairingCreateRequest>;

export const PairingCreateResponse = def(
  "PairingCreateResponse",
  z.object({
    pairing_id: z.string().regex(/^[0-9a-f]{64}$/),
    /** Proves the socket that sends `hello_new` is the device that created the session. */
    secret: B64Url.min(22),
    expires_at: TimestampMs,
  }),
);
export type PairingCreateResponse = z.infer<typeof PairingCreateResponse>;

export const PairingOfferResponse = def(
  "PairingOfferResponse",
  z.object({
    pairing_id: z.string().regex(/^[0-9a-f]{64}$/),
    expires_at: TimestampMs,
  }),
);
export type PairingOfferResponse = z.infer<typeof PairingOfferResponse>;

/** Encoded in the QR code shown by the new device (v2: X-Wing KEM + eph_pub_hash). */
export const PairingQr = def(
  "PairingQr",
  z.object({
    v: z.literal(2),
    pairing_id: z.string().regex(/^[0-9a-f]{64}$/),
    kem: KemAlgorithm,
    eph_pub_hash: Sha256Hash,
    server_url: z.string().url(),
  }),
);
export type PairingQr = z.infer<typeof PairingQr>;

/** Encoded in the QR code shown by the signed-in approver (reverse / offer pairing, SPEC §15.7). */
export const PairingOfferQr = def(
  "PairingOfferQr",
  z.object({
    v: z.literal(2),
    mode: z.literal("offer"),
    pairing_id: z.string().regex(/^[0-9a-f]{64}$/),
    join_key: b64urlOf(32),
    server_url: z.string().url(),
  }),
);
export type PairingOfferQr = z.infer<typeof PairingOfferQr>;

/** HMAC transcript for the code proof (purpose `pairing_code`). */
export const PairingCodeTranscript = def(
  "PairingCodeTranscript",
  z.object({
    pairing_id: z.string(),
    kem: KemAlgorithm,
    eph_pub_hash: Sha256Hash,
    platform: DevicePlatform,
  }),
);
export type PairingCodeTranscript = z.infer<typeof PairingCodeTranscript>;

export const PairingRole = def("PairingRole", z.enum(["new", "approver"]));
export type PairingRole = z.infer<typeof PairingRole>;

export const PairingCloseReason = def(
  "PairingCloseReason",
  z.enum(["expired", "attempts_exhausted", "cancelled", "completed", "replaced"]),
);
export type PairingCloseReason = z.infer<typeof PairingCloseReason>;

// Client -> server ------------------------------------------------------------------------------

export const PairingHelloNew = def(
  "PairingHelloNew",
  z.object({ type: z.literal("hello_new"), secret: B64Url }),
);
/** New device joining an approver-initiated offer session (SPEC §15.7). */
export const PairingHelloJoin = def(
  "PairingHelloJoin",
  z.object({
    type: z.literal("hello_join"),
    kem: KemAlgorithm,
    eph_pub: XWingPublicKey,
    platform: DevicePlatform,
    device_name: z.string().min(1).max(64).optional(),
    join_mac: b64urlOf(32),
  }),
);
export const PairingHelloApprover = def(
  "PairingHelloApprover",
  z.object({ type: z.literal("hello_approver"), token: z.string() }),
);
/** New device -> server -> approver (relayed unchanged). */
export const PairingCodeProof = def(
  "PairingCodeProof",
  z.object({ type: z.literal("code_proof"), mac: b64urlOf(32) }),
);
export const PairingCodeResult = def(
  "PairingCodeResult",
  z.object({ type: z.literal("code_result"), ok: z.boolean() }),
);
/** Approver -> server -> new device (relayed unchanged). */
export const PairingGrant = def(
  "PairingGrant",
  z.object({ type: z.literal("grant"), sealed: B64Url.min(1).max(32 * 1024) }),
);
export const PairingCancel = def("PairingCancel", z.object({ type: z.literal("cancel") }));
export const PairingPing = def("PairingPing", z.object({ type: z.literal("ping") }));

export const PairingClientMessage = def(
  "PairingClientMessage",
  z.discriminatedUnion("type", [
    PairingHelloNew,
    PairingHelloJoin,
    PairingHelloApprover,
    PairingCodeProof,
    PairingCodeResult,
    PairingGrant,
    PairingCancel,
    PairingPing,
  ]),
);
export type PairingClientMessage = z.infer<typeof PairingClientMessage>;

// Server -> client ------------------------------------------------------------------------------

export const PairingHelloOk = def(
  "PairingHelloOk",
  z.object({ type: z.literal("hello_ok"), role: PairingRole, expires_at: TimestampMs }),
);
export const PairingApproverJoined = def(
  "PairingApproverJoined",
  z.object({ type: z.literal("approver_joined") }),
);
export const PairingPeerInfo = def(
  "PairingPeerInfo",
  z.object({
    type: z.literal("peer_info"),
    pairing_id: z.string(),
    kem: KemAlgorithm,
    eph_pub: XWingPublicKey,
    platform: DevicePlatform,
    device_name: z.string().nullable(),
    /** Server-observed location of the new device (Cloudflare `request.cf`), when known. */
    country: z.string().nullable(),
    city: z.string().nullable(),
    /** Present in approver-initiated (`offer`) mode: HMAC-SHA256 under `join_key`. */
    join_mac: b64urlOf(32).optional(),
  }),
);
export const PairingCodeVerdict = def(
  "PairingCodeVerdict",
  z.object({
    type: z.literal("code_verdict"),
    ok: z.boolean(),
    attempts_left: z.number().int().nonnegative(),
  }),
);
export const PairingClosed = def(
  "PairingClosed",
  z.object({ type: z.literal("closed"), reason: PairingCloseReason }),
);
export const PairingError = def(
  "PairingError",
  z.object({ type: z.literal("error"), code: ErrorCode, message: z.string() }),
);
export const PairingPong = def("PairingPong", z.object({ type: z.literal("pong") }));

export const PairingServerMessage = def(
  "PairingServerMessage",
  z.discriminatedUnion("type", [
    PairingHelloOk,
    PairingApproverJoined,
    PairingPeerInfo,
    PairingCodeProof,
    PairingCodeVerdict,
    PairingGrant,
    PairingClosed,
    PairingError,
    PairingPong,
  ]),
);
export type PairingServerMessage = z.infer<typeof PairingServerMessage>;
