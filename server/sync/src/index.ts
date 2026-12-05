// @liso/sync-server: self-hostable zero-knowledge sync server. AGPL-3.0-only.
import { createSyncApp } from "./app.ts";
import type { Env } from "./env.ts";

export { createSyncApp, type SyncAppOptions } from "./app.ts";
export { AccountDO } from "./durable/account.ts";
export { PairingDO } from "./durable/pairing.ts";
export { VaultDO } from "./durable/vault.ts";
export type { Env } from "./env.ts";
export { type BlobStore, R2BlobStore } from "./hooks/blobstore.ts";
export type { Clock, Ids } from "./hooks/clock.ts";
export {
  bindingRateLimit,
  type EmergencyInviteContext,
  type MemberAddContext,
  type PolicyDecision,
  type PolicyHook,
  type RateBucket,
  type RegistrationContext,
  type ServerEvent,
  type ServerEventKind,
  type StorageKind,
  UnrestrictedSelfHostPolicy,
} from "./hooks/policy.ts";
export {
  type PushHook,
  type PushHookFactory,
  type PushPayload,
  type PushPayloadType,
  type PushResult,
  type PushTarget,
  SocketOnlyPushHook,
  socketOnlyPushHook,
} from "./hooks/push.ts";
// Non-handler values (constants, schemas) must not be exported from a Worker entry: workerd
// rejects them. The relay's wire contract lives at the "@liso/sync-server/push-relay" subpath.
export {
  defaultPushHook,
  RelayPushHook,
  relayPushHookFromEnv,
} from "./hooks/push-relay.ts";
// Account deletion cascade, shared by DELETE /v1/account and a deployment's operator route.
export {
  type AccountDeletionOptions,
  type AccountDeletionPreview,
  type AccountDeletionResult,
  deleteAccountCascade,
  previewAccountDeletion,
} from "./lib/account-deletion.ts";
// Route helpers for deployments that mount extra routes on the app returned by createSyncApp.
export { ApiError, fail, toApiError } from "./lib/errors.ts";
export {
  type AppEnv,
  type Ctx,
  clientIp,
  type Deps,
  emitServerEvent,
  parseJson,
  rateLimit,
  requireActiveAuth,
  requireAuth,
  runInBackground,
} from "./lib/http.ts";

const app = createSyncApp();

export default {
  fetch: (request, env, ctx) => app.fetch(request, env, ctx),
} satisfies ExportedHandler<Env>;
