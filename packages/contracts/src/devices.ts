import { z } from "zod";
import {
  AccountId,
  DeviceId,
  DevicePlatform,
  Ed25519PublicKey,
  Ed25519Signature,
  MlDsa65PublicKey,
  MlDsa65Signature,
  TimestampMs,
} from "./common.ts";
import { def } from "./registry.ts";

/**
 * Device enrollment statement (PLAN §5.2). Signed by the account identity key with purpose
 * `device_enroll`, and by the device key itself with purpose `device_possession`.
 */
export const DeviceStatement = def(
  "DeviceStatement",
  z.object({
    account_id: AccountId,
    device_id: DeviceId,
    device_pubkey: Ed25519PublicKey,
    pq_device_pubkey: MlDsa65PublicKey,
    platform: DevicePlatform,
    created_at: TimestampMs,
    /** Optional user-visible device name. Omitted (not null) when absent, because it is signed. */
    name: z.string().min(1).max(64).optional(),
  }),
);
export type DeviceStatement = z.infer<typeof DeviceStatement>;

/** `POST /v1/devices/enroll` (no bearer token: the identity signature is the authorization). */
export const DeviceEnrollRequest = def(
  "DeviceEnrollRequest",
  z.object({
    statement: DeviceStatement,
    identity_signature: Ed25519Signature,
    device_signature: Ed25519Signature,
    pq_identity_signature: MlDsa65Signature,
    pq_device_signature: MlDsa65Signature,
  }),
);
export type DeviceEnrollRequest = z.infer<typeof DeviceEnrollRequest>;

export const DeviceInfo = def(
  "DeviceInfo",
  z.object({
    device_id: DeviceId,
    device_pubkey: Ed25519PublicKey,
    pq_device_pubkey: MlDsa65PublicKey,
    platform: DevicePlatform,
    name: z.string().nullable(),
    created_at: TimestampMs,
    last_seen_at: TimestampMs.nullable(),
    revoked_at: TimestampMs.nullable(),
    statement: DeviceStatement,
    identity_signature: Ed25519Signature,
    pq_identity_signature: MlDsa65Signature,
  }),
);
export type DeviceInfo = z.infer<typeof DeviceInfo>;

export const DeviceListResponse = def(
  "DeviceListResponse",
  z.object({ devices: z.array(DeviceInfo) }),
);
export type DeviceListResponse = z.infer<typeof DeviceListResponse>;

export const DeviceResponse = def("DeviceResponse", z.object({ device: DeviceInfo }));
export type DeviceResponse = z.infer<typeof DeviceResponse>;
