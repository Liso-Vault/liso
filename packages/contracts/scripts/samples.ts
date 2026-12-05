// Source of the shared fixtures (fixtures/*.json), consumed by the TS tests and, after
// `gen:dart` copies them, by the Dart round-trip tests. Run `pnpm gen:fixtures` after editing.
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { signingString, toB64Url } from "../src/canonical.ts";
import { mergeVectors, recordFixtures, recordInvalid, recordValid } from "./record-samples.ts";

const bytes = (n: number, seed: number) =>
  toB64Url(Uint8Array.from({ length: n }, (_, i) => (i * 31 + seed) & 0xff));

const ACC = "0193a5b2-7c1e-7d3f-8a4b-1c2d3e4f5a6b";
const ACC2 = "0193a5b2-9999-7d3f-8a4b-1c2d3e4f5a6c";
const DEV = "5f0c6a1e-2b3d-4c5e-9f60-718293a4b5c6";
const VAULT = "0193a5b3-0000-7abc-8def-0123456789ab";
const FILE = "0193a5b4-1111-7abc-8def-0123456789ab";
const MUT = "0193a5b5-2222-7abc-8def-0123456789ab";
const PAIR = "a".repeat(64);
const PUB = bytes(32, 1);
const PUB2 = bytes(32, 2);
const XWING_PUB = bytes(1216, 21);
const MLDSA_PUB = bytes(1952, 22);
const MLDSA_SIG = bytes(3309, 23);
const SHA_HASH = bytes(32, 24);
const SIG = bytes(64, 4);
const T = 1764662400000;

const wrapped = {
  v: 1,
  alg: "xchacha20poly1305-ietf",
  kid: "amk",
  nonce: bytes(24, 5),
  ct: bytes(48, 6),
};
const kdf = { alg: "argon2id", m_kib: 65536, t: 3, p: 1, salt: bytes(16, 7) };
const bundle = {
  format: 1,
  slots: [
    { type: "recovery", wrapped_amk: { ...wrapped, kid: "recovery-kek" } },
    { type: "password", wrapped_amk: { ...wrapped, kid: "password-kek" }, kdf },
  ],
  wrapped_keyset: { ...wrapped, kid: "keyset" },
};
const statement = {
  account_id: ACC,
  device_id: DEV,
  device_pubkey: PUB2,
  pq_device_pubkey: MLDSA_PUB,
  platform: "macos",
  created_at: T,
  name: "Work Mac",
};
const deviceInfo = {
  device_id: DEV,
  device_pubkey: PUB2,
  pq_device_pubkey: MLDSA_PUB,
  platform: "macos",
  name: "Work Mac",
  created_at: T,
  last_seen_at: null,
  revoked_at: null,
  statement,
  identity_signature: SIG,
  pq_identity_signature: MLDSA_SIG,
};
const accountInfo = {
  account_id: ACC,
  liso_id: "ABCDEFGH2345XYZ7",
  identity_pubkey: PUB,
  recovery_auth_pubkey: PUB2,
  pq_sharing_pubkey: XWING_PUB,
  pq_identity_pubkey: MLDSA_PUB,
  pq_recovery_auth_pubkey: MLDSA_PUB,
  key_binding_sig: SIG,
  pq_key_binding_sig: MLDSA_SIG,
  bundle,
  bundle_version: 1,
  is_admin: true,
  created_at: T,
};
const session = {
  access_token: "v1.eyJhIjoiMDE5M2E1YjIifQ.c2lnbmF0dXJl",
  token_type: "Bearer",
  expires_at: T + 300000,
  account_id: ACC,
  device_id: DEV,
};
const record = {
  record_id: "item_01",
  record_type: "login",
  rev: 3,
  seq: 42,
  key_epoch: 1,
  ciphertext: bytes(64, 8),
  updated_by_device: DEV,
  updated_at: T,
  deleted_at: null,
};
const tombstone = { ...record, rev: 4, seq: 43, ciphertext: null, deleted_at: T + 1 };
const sealed = { "1": bytes(80, 9), "2": bytes(80, 10) };
const invite = {
  vault_id: VAULT,
  kind: "shared",
  inviter_account_id: ACC,
  invitee_account_id: ACC2,
  role: "editor",
  sealed_vault_keys: sealed,
  created_at: T,
  invite_sig: SIG,
  pq_invite_sig: MLDSA_SIG,
};
const member = {
  account_id: ACC,
  role: "owner",
  status: "active",
  invited_by: null,
  invite_sig: null,
  pq_invite_sig: null,
  invite_created_at: null,
  sealed_vault_keys: sealed,
  updated_at: T,
};
const member2 = {
  account_id: ACC2,
  role: "editor",
  status: "invited",
  invited_by: ACC,
  invite_sig: SIG,
  pq_invite_sig: MLDSA_SIG,
  invite_created_at: T,
  updated_at: T,
};
const fileInfo = {
  file_id: FILE,
  vault_id: VAULT,
  size: 9000000,
  status: "pending",
  uploaded: false,
  part_size: 8388608,
  part_count: 2,
  parts_received: 1,
  created_at: T,
  committed_at: null,
};
const capabilities = {
  files: false,
  registration_mode: "owner",
  setup_required: true,
  pairing: true,
  max_record_bytes: 262144,
  file_part_bytes: 8388608,
  max_mutations_per_batch: 100,
};

const GRANT = "0193a5b6-3333-7abc-8def-0123456789ab";
const APPROVAL = "0193a5b7-4444-7abc-8def-0123456789ab";
const DEV2 = "5f0c6a1e-2b3d-4c5e-9f60-718293a4b5c7";
const approvalStatement = {
  v: 1,
  account_id: ACC,
  approval_id: APPROVAL,
  request_hash: SHA_HASH,
  requester_device_id: DEV,
  approver_device_id: DEV2,
  decision: "approve",
  grant_seconds: 900,
  pause_seconds: 0,
  decided_at: T + 7000,
};
const approvalAnswer = { statement: approvalStatement, signature: SIG, pq_signature: MLDSA_SIG };
const approvalPending = {
  approval_id: APPROVAL,
  ciphertext: bytes(400, 25),
  nonce: bytes(24, 26),
  requester_device_id: DEV,
  expires_at: T + 120000,
  state: "pending",
  created_at: T,
};
const approvalAnswered = {
  ...approvalPending,
  ciphertext: null,
  nonce: null,
  state: "answered",
  answer: approvalAnswer,
};
const approvalPlaintext = {
  v: 1,
  action: "read",
  tool: "get_field",
  profile: "claude-code",
  client: { name: "Claude Code", version: "2.1.0" },
  item: { id: "github", title: "GitHub", vault_id: VAULT, vault: "Personal", folder: "Work" },
  field: "password",
  reason: "Deploy the site",
  requested_at: T,
  expires_at: T + 120000,
  nonce_b64: bytes(16, 27),
  requester: { device_id: DEV, hostname: "work-mac.local" },
  grantable: true,
  max_grant_seconds: 900,
};
const emergencyGrant = {
  grant_id: GRANT,
  grantor_account_id: ACC,
  grantee_account_id: ACC2,
  status: "confirmed",
  access_type: "view",
  wait_days: 7,
  created_at: T,
  updated_at: T + 1,
  requested_at: null,
  release_at: null,
  approved_at: null,
  keys: [{ vault_id: VAULT, epoch: 1 }],
};
const emergencyRequested = {
  ...emergencyGrant,
  status: "recovery_requested",
  requested_at: T + 2,
  release_at: T + 2 + 7 * 86400000,
  keys: undefined,
};
const emergencyEntry = { vault_id: VAULT, epoch: 1, entry: bytes(4593, 14) };

export const valid: Record<string, unknown[]> = {
  OkResponse: [{ ok: true }],
  ErrorResponse: [
    { error: { code: "rev_conflict", message: "expected rev 2, server has 3" } },
    {
      error: {
        code: "validation_failed",
        message: "bad body",
        details: [{ path: ["a"], message: "x" }],
      },
    },
  ],
  ErrorBody: [{ code: "not_found", message: "no such vault" }],
  AuthChallengeRequest: [{}],
  AuthChallengeResponse: [{ challenge: bytes(48, 11), expires_at: T + 120000 }],
  AuthStatement: [{ challenge: bytes(48, 11), account_id: ACC, device_id: DEV }],
  SessionRequest: [
    {
      account_id: ACC,
      device_id: DEV,
      challenge: bytes(48, 11),
      signature: SIG,
      pq_signature: MLDSA_SIG,
    },
  ],
  SessionResponse: [session],
  RecoveryAuthStatement: [{ challenge: bytes(48, 11), recovery_auth_pubkey: PUB2 }],
  RecoveryLoginRequest: [
    {
      recovery_auth_pubkey: PUB2,
      pq_recovery_auth_pubkey: MLDSA_PUB,
      challenge: bytes(48, 11),
      signature: SIG,
      pq_signature: MLDSA_SIG,
    },
  ],
  RecoveryLoginResponse: [{ account: accountInfo }],
  KdfParams: [kdf],
  WrappedKey: [wrapped],
  AccountSlot: bundle.slots,
  AccountBundle: [bundle],
  AccountInfo: [accountInfo, { ...accountInfo, is_admin: false, bundle_version: 7 }],
  RegisterStatement: [
    {
      challenge: bytes(48, 11),
      account_id: ACC,
      liso_id: "ABCDEFGH2345XYZ7",
      identity_pubkey: PUB,
      recovery_auth_pubkey: PUB2,
      pq_sharing_pubkey: XWING_PUB,
      pq_identity_pubkey: MLDSA_PUB,
      pq_recovery_auth_pubkey: MLDSA_PUB,
      key_binding_sig: SIG,
      pq_key_binding_sig: MLDSA_SIG,
    },
  ],
  RegisterRequest: [
    {
      account_id: ACC,
      liso_id: "ABCDEFGH2345XYZ7",
      identity_pubkey: PUB,
      recovery_auth_pubkey: PUB2,
      pq_sharing_pubkey: XWING_PUB,
      pq_identity_pubkey: MLDSA_PUB,
      pq_recovery_auth_pubkey: MLDSA_PUB,
      key_binding_sig: SIG,
      pq_key_binding_sig: MLDSA_SIG,
      bundle,
      challenge: bytes(48, 11),
      recovery_signature: SIG,
      pq_recovery_signature: MLDSA_SIG,
      device: {
        statement,
        identity_signature: SIG,
        device_signature: SIG,
        pq_identity_signature: MLDSA_SIG,
        pq_device_signature: MLDSA_SIG,
      },
      setup_code: "LISO-SETUP-1234",
    },
  ],
  RegisterResponse: [{ account: accountInfo, device: deviceInfo, session }],
  RegistrationInviteCreateRequest: [{}, { expires_in_seconds: 86400 }],
  RegistrationInviteResponse: [{ code: "INV-ABCD-EFGH", expires_at: T + 86400000 }],
  RecoveryRotateStatement: [
    {
      challenge: bytes(48, 11),
      account_id: ACC,
      new_recovery_auth_pubkey: PUB,
      new_pq_recovery_auth_pubkey: MLDSA_PUB,
    },
  ],
  RecoveryRotation: [
    {
      new_recovery_auth_pubkey: PUB,
      new_pq_recovery_auth_pubkey: MLDSA_PUB,
      challenge: bytes(48, 11),
      signature: SIG,
      pq_signature: MLDSA_SIG,
    },
  ],
  BundleUpdateRequest: [
    { expected_version: 1, bundle },
    {
      expected_version: 2,
      bundle,
      recovery_rotation: {
        new_recovery_auth_pubkey: PUB,
        new_pq_recovery_auth_pubkey: MLDSA_PUB,
        challenge: bytes(48, 11),
        signature: SIG,
        pq_signature: MLDSA_SIG,
      },
    },
  ],
  AccountDeleteStatement: [{ challenge: bytes(48, 11), account_id: ACC }],
  AccountDeleteRequest: [
    { challenge: bytes(48, 11), signature: SIG, pq_signature: MLDSA_SIG },
    {
      challenge: bytes(48, 11),
      signature: SIG,
      pq_signature: MLDSA_SIG,
      delete_owned_shared_vaults: true,
    },
  ],
  AccountDeleteResponse: [{ deleted: true, vaults_deleted: [VAULT], vaults_left: [] }],
  AccountMovedStatement: [
    {
      challenge: bytes(48, 11),
      account_id: ACC,
      to_server: "https://api.lisovault.com",
      moved_at: 1764662400000,
    },
  ],
  AccountMovedRequest: [
    {
      challenge: bytes(48, 11),
      to_server: "https://api.lisovault.com",
      moved_at: 1764662400000,
      signature: SIG,
      pq_signature: MLDSA_SIG,
    },
  ],
  AccountMovedNotice: [
    {
      challenge: bytes(48, 11),
      account_id: ACC,
      to_server: "https://api.lisovault.com",
      moved_at: 1764662400000,
      signature: SIG,
      pq_signature: MLDSA_SIG,
    },
  ],
  AccountMovedResponse: [
    {
      moved: {
        challenge: bytes(48, 11),
        account_id: ACC,
        to_server: "https://api.lisovault.com",
        moved_at: 1764662400000,
        signature: SIG,
        pq_signature: MLDSA_SIG,
      },
    },
    { moved: null },
  ],
  AccountLookupResponse: [
    {
      account_id: ACC,
      liso_id: "ABCDEFGH2345XYZ7",
      identity_pubkey: PUB,
      pq_sharing_pubkey: XWING_PUB,
      pq_identity_pubkey: MLDSA_PUB,
      key_binding_sig: SIG,
      pq_key_binding_sig: MLDSA_SIG,
    },
  ],
  DeviceStatement: [statement, { ...statement, name: undefined, platform: "android" }].map((s) =>
    JSON.parse(JSON.stringify(s)),
  ),
  DeviceEnrollRequest: [
    {
      statement,
      identity_signature: SIG,
      device_signature: SIG,
      pq_identity_signature: MLDSA_SIG,
      pq_device_signature: MLDSA_SIG,
    },
  ],
  DeviceEnrollResponse: [{ device: deviceInfo, session }],
  DeviceInfo: [
    deviceInfo,
    { ...deviceInfo, name: null, revoked_at: T + 5, last_seen_at: T + 1 },
    {
      ...deviceInfo,
      last_seen_at: T + 9,
      first_network: {
        ip: "203.0.113.x",
        city: "Lisbon",
        region: "Lisbon",
        country: "PT",
        network: "Example Telecom",
        at: T,
      },
      last_network: {
        ip: "2001:db8:1234::/48",
        city: null,
        region: null,
        country: "DE",
        network: null,
        at: T + 9,
      },
      online: true,
    },
  ],
  DeviceNetwork: [
    {
      ip: "203.0.113.x",
      city: "Lisbon",
      region: "Lisbon",
      country: "PT",
      network: "Example",
      at: T,
    },
    { ip: null, city: null, region: null, country: null, network: null, at: T },
  ],
  DeviceListResponse: [{ devices: [deviceInfo] }],
  DeviceResponse: [{ device: deviceInfo }],
  VaultCreateRequest: [
    { vault_id: VAULT, kind: "personal", sealed_vault_keys: { "1": bytes(80, 9) } },
  ],
  VaultSummary: [
    { vault_id: VAULT, kind: "shared", role: "editor", status: "active", updated_at: T },
  ],
  VaultListResponse: [
    {
      vaults: [
        { vault_id: VAULT, kind: "personal", role: "owner", status: "active", updated_at: T },
      ],
    },
  ],
  VaultDetail: [
    {
      vault_id: VAULT,
      kind: "shared",
      owner_account_id: ACC,
      current_epoch: 2,
      seq: 43,
      my_role: "owner",
      my_sealed_vault_keys: sealed,
      created_at: T,
    },
  ],
  MemberInfo: [member, member2],
  VaultMembersResponse: [{ vault_id: VAULT, current_epoch: 2, members: [member, member2] }],
  VaultInviteStatement: [
    {
      vault_id: VAULT,
      inviter_account_id: ACC,
      invitee_account_id: ACC2,
      role: "editor",
      sealed_vault_keys: sealed,
      created_at: T,
    },
  ],
  VaultInviteRequest: [
    {
      invitee_account_id: ACC2,
      role: "viewer",
      sealed_vault_keys: sealed,
      created_at: T,
      invite_sig: SIG,
      pq_invite_sig: MLDSA_SIG,
    },
  ],
  VaultInvite: [invite],
  InviteListResponse: [{ invites: [invite] }],
  KeyRotation: [{ new_epoch: 3, sealed_vault_keys: { [ACC]: bytes(80, 12) } }],
  MemberRemoveRequest: [
    { rotation: { new_epoch: 3, sealed_vault_keys: { [ACC]: bytes(80, 12) } } },
  ],
  VaultRotateRequest: [{ rotation: { new_epoch: 3, sealed_vault_keys: { [ACC]: bytes(80, 12) } } }],
  MemberRoleRequest: [{ role: "admin" }],
  VaultRecord: [record, tombstone],
  Mutation: [
    {
      mutation_id: MUT,
      record_id: "item_01",
      record_type: "login",
      expected_rev: 0,
      key_epoch: 1,
      ciphertext: bytes(64, 8),
    },
    {
      mutation_id: MUT,
      record_id: "item_01",
      record_type: "login",
      expected_rev: 3,
      key_epoch: 1,
      delete: true,
    },
    {
      mutation_id: MUT,
      record_id: "file_manifest_1",
      record_type: "file_manifest",
      expected_rev: 0,
      key_epoch: 2,
      ciphertext: bytes(64, 8),
      file_ids: [FILE],
    },
  ],
  MutationBatchRequest: [
    {
      mutations: [
        {
          mutation_id: MUT,
          record_id: "item_01",
          record_type: "login",
          expected_rev: 0,
          key_epoch: 1,
          ciphertext: bytes(64, 8),
        },
      ],
    },
  ],
  MutationResult: [
    {
      mutation_id: MUT,
      record_id: "item_01",
      status: "applied",
      record,
      error: null,
      replayed: false,
    },
    {
      mutation_id: MUT,
      record_id: "item_01",
      status: "conflict",
      record,
      error: "rev_conflict",
      replayed: false,
    },
    {
      mutation_id: MUT,
      record_id: "item_01",
      status: "rejected",
      record: null,
      error: "forbidden",
      replayed: true,
    },
  ],
  MutationBatchResponse: [
    {
      vault_id: VAULT,
      seq: 42,
      results: [
        {
          mutation_id: MUT,
          record_id: "item_01",
          status: "applied",
          record,
          error: null,
          replayed: false,
        },
      ],
    },
  ],
  ChangesResponse: [
    {
      vault_id: VAULT,
      records: [record, tombstone],
      next_since: 43,
      has_more: false,
      current_seq: 43,
      current_epoch: 1,
    },
  ],
  RecordResponse: [{ record }],
  RecordRevision: [
    {
      record_id: "item_01",
      rev: 2,
      key_epoch: 1,
      ciphertext: bytes(64, 8),
      updated_by_device: DEV,
      created_at: T,
    },
  ],
  RevisionListResponse: [
    {
      record_id: "item_01",
      revisions: [
        {
          record_id: "item_01",
          rev: 2,
          key_epoch: 1,
          ciphertext: null,
          updated_by_device: DEV,
          created_at: T,
        },
      ],
    },
  ],
  FileCreateRequest: [{ file_id: FILE, size: 9000000 }],
  FileInfo: [
    fileInfo,
    { ...fileInfo, status: "committed", uploaded: true, parts_received: 2, committed_at: T + 9 },
  ],
  FileResponse: [{ file: fileInfo }],
  FilePartResponse: [{ file_id: FILE, part_number: 1, size: 8388608 }],
  PairingCreateRequest: [
    { kem: "xwing", eph_pub: XWING_PUB, platform: "android", device_name: "Pixel" },
  ],
  PairingCreateResponse: [{ pairing_id: PAIR, secret: bytes(32, 13), expires_at: T + 120000 }],
  PairingOfferResponse: [{ pairing_id: PAIR, expires_at: T + 120000 }],
  PairingQr: [
    {
      v: 2,
      kem: "xwing",
      pairing_id: PAIR,
      eph_pub_hash: SHA_HASH,
      server_url: "https://sync.example.com",
    },
  ],
  PairingOfferQr: [
    {
      v: 2,
      mode: "offer",
      pairing_id: PAIR,
      join_key: bytes(32, 16),
      server_url: "https://sync.example.com",
    },
  ],
  PairingCodeTranscript: [
    { pairing_id: PAIR, kem: "xwing", eph_pub_hash: SHA_HASH, platform: "android" },
  ],
  PairingClientMessage: [
    { type: "hello_new", secret: bytes(32, 13) },
    {
      type: "hello_join",
      kem: "xwing",
      eph_pub: XWING_PUB,
      platform: "ios",
      device_name: "iPhone",
      join_mac: bytes(32, 17),
    },
    { type: "hello_approver", token: session.access_token },
    { type: "code_proof", mac: bytes(32, 14) },
    { type: "code_result", ok: false },
    { type: "grant", sealed: bytes(120, 15) },
    { type: "cancel" },
    { type: "ping" },
  ],
  PairingServerMessage: [
    { type: "hello_ok", role: "new", expires_at: T + 120000 },
    { type: "approver_joined" },
    {
      type: "peer_info",
      pairing_id: PAIR,
      kem: "xwing",
      eph_pub: XWING_PUB,
      platform: "ios",
      device_name: null,
      country: "PH",
      city: null,
    },
    { type: "code_proof", mac: bytes(32, 14) },
    { type: "code_verdict", ok: false, attempts_left: 2 },
    { type: "grant", sealed: bytes(120, 15) },
    { type: "closed", reason: "attempts_exhausted" },
    { type: "error", code: "pairing_expired", message: "expired" },
    { type: "pong" },
  ],
  WsClientMessage: [
    { type: "auth", token: session.access_token },
    { type: "ping" },
    { type: "ping", id: "7" },
  ],
  WsServerMessage: [
    { type: "auth_ok", account_id: ACC, device_id: DEV },
    { type: "pong", time: T },
    { type: "error", code: "unauthorized", message: "bad token" },
    { type: "vault_changed", vault_id: VAULT, seq: 43, records: [record], pull: false },
    { type: "vault_changed", vault_id: VAULT, seq: 99, records: [], pull: true },
    {
      type: "membership_changed",
      vault_id: VAULT,
      kind: "shared",
      change: "key_rotated",
      account_id: ACC2,
      role: null,
      current_epoch: 3,
    },
    { type: "device_revoked", device_id: DEV, revoked_at: T },
    { type: "account_updated", bundle_version: 4, fields: ["bundle", "recovery"] },
    { type: "invite", invite },
    {
      type: "approval_requested",
      approval_id: APPROVAL,
      expires_at: T + 120000,
      requester_device_id: DEV,
    },
    {
      type: "approval_closed",
      approval_id: APPROVAL,
      outcome: "approved",
      approver_device_id: DEV2,
    },
    {
      type: "approval_closed",
      approval_id: APPROVAL,
      outcome: "expired",
      approver_device_id: null,
    },
  ],
  Capabilities: [
    capabilities,
    { ...capabilities, agent_approvals: true, push: ["apns", "fcm", "unifiedpush", "webpush"] },
  ],
  ApprovalState: ["pending", "answered", "cancelled", "expired"],
  AgentApprovalDecision: ["approve", "deny"],
  AgentApprovalOutcome: ["approved", "denied", "cancelled", "expired"],
  AgentApprovalAction: ["read", "write", "create", "delete", "share", "exec", "external"],
  AgentApprovalClient: [{ name: "Claude Code", version: "2.1.0" }],
  AgentApprovalItem: [{ id: "github", title: "GitHub", vault_id: VAULT, vault: "Personal" }],
  AgentApprovalRequester: [{ device_id: DEV, hostname: "work-mac.local" }],
  ApprovalRequestPlaintext: [
    approvalPlaintext,
    {
      v: 1,
      action: "exec",
      tool: "run_with_secrets",
      profile: "ci",
      client: { name: "Codex", version: "1.0.0" },
      requested_at: T,
      expires_at: T + 120000,
      nonce_b64: bytes(16, 28),
      requester: { device_id: DEV, hostname: "build-box" },
      grantable: false,
      max_grant_seconds: 0,
    },
  ],
  ApprovalCreateRequest: [
    {
      approval_id: APPROVAL,
      nonce: bytes(24, 26),
      ciphertext: bytes(400, 25),
      expires_at: T + 120000,
    },
    {
      approval_id: APPROVAL,
      nonce: bytes(24, 26),
      ciphertext: bytes(400, 25),
      expires_at: T + 120000,
      client_hint: "Claude Code",
    },
  ],
  ApprovalAnswerStatement: [
    approvalStatement,
    { ...approvalStatement, decision: "deny", grant_seconds: 0, pause_seconds: 3600 },
  ],
  ApprovalAnswerRequest: [approvalAnswer],
  ApprovalInfo: [approvalPending, approvalAnswered],
  ApprovalResponse: [{ approval: approvalPending }],
  ApprovalListResponse: [{ approvals: [approvalPending] }, { approvals: [] }],
  ApprovalWaitResponse: [{ state: "pending" }, { state: "answered", answer: approvalAnswer }],
  PushProvider: ["apns", "socket"],
  PushEnvironment: ["prod", "sandbox"],
  WebPushKeys: [{ p256dh: bytes(65, 29), auth: bytes(16, 30) }],
  PushRegistrationRequest: [
    { provider: "apns", token: "a1b2c3d4e5f6", env: "sandbox" },
    {
      provider: "apns",
      token: "a1b2c3d4e5f6",
      env: "prod",
      live_activity_token: "80f1e2d3c4b5a69788796a5b4c3d2e1f",
    },
    { provider: "fcm", token: "fcm-registration-token" },
    { provider: "unifiedpush", endpoint: "https://ntfy.example.com/upAbCdEf" },
    {
      provider: "webpush",
      endpoint: "https://fcm.googleapis.com/fcm/send/abc",
      keys: { p256dh: bytes(65, 29), auth: bytes(16, 30) },
    },
    { provider: "socket" },
  ],
  MetaResponse: [
    {
      server: "liso-sync",
      server_version: "0.1.0",
      protocol: 1,
      min_client_version: "2.0.0",
      capabilities,
      time: T,
    },
  ],
  ServerConnectQr: [
    { v: 1, kind: "liso-server", server_url: "https://liso-sync.example.workers.dev" },
    {
      v: 1,
      kind: "liso-server",
      server_url: "https://sync.example.com",
      setup_code: "K7Q2-M9XD-4TFB",
    },
  ],
  // Enums & PQC schemas.
  KemAlgorithm: ["xwing"],
  KeyBindingStatement: [
    {
      v: 2,
      account_id: ACC,
      identity_pubkey: PUB,
      pq_sharing_pubkey: XWING_PUB,
      pq_identity_pubkey: MLDSA_PUB,
    },
  ],
  EmergencyKeyEntry: [emergencyEntry],
  EmergencyKeyRef: [{ vault_id: VAULT, epoch: 2 }],
  EmergencyGrant: [emergencyGrant, emergencyRequested],
  EmergencyGrantListResponse: [{ grants: [emergencyGrant] }, { grants: [] }],
  EmergencyGrantResponse: [{ grant: emergencyRequested }],
  EmergencyInviteRequest: [{ grantee_account_id: ACC2, wait_days: 7 }],
  EmergencyKeysRequest: [{ keys: [emergencyEntry] }, { keys: [] }],
  EmergencyWaitRequest: [{ wait_days: 30 }],
  EmergencyVault: [
    { vault_id: VAULT, kind: "personal", sealed_vault_keys: { "1": bytes(4593, 15) } },
  ],
  EmergencyVaultListResponse: [
    {
      grant_id: GRANT,
      grantor_account_id: ACC,
      vaults: [{ vault_id: VAULT, kind: "shared", sealed_vault_keys: { "1": bytes(4593, 15) } }],
    },
  ],
  EmergencyStatus: ["invited", "recovery_approved"],
  EmergencyAccessType: ["view"],
  DevicePlatform: ["ios", "extension", "cli"],
  VaultRole: ["owner", "viewer"],
  RegistrationMode: ["owner", "invite", "open"],
  ErrorCode: ["rev_conflict", "device_revoked"],
  SlotType: ["recovery", "password"],
  VaultKind: ["personal", "shared"],
  MemberStatus: ["invited", "removed"],
  MutationStatus: ["applied", "conflict", "rejected"],
  FileStatus: ["pending", "committed"],
  PairingRole: ["new", "approver"],
  PairingCloseReason: ["expired", "completed"],
  MembershipChange: ["created", "key_rotated"],
  AccountUpdateField: ["bundle", "entitlements"],
  ...recordValid,
};

export const invalid: Record<string, unknown[]> = {
  EmergencyInviteRequest: [
    { grantee_account_id: ACC2, wait_days: 0 },
    { grantee_account_id: ACC2, wait_days: 31 },
  ],
  EmergencyKeyEntry: [{ vault_id: VAULT, epoch: 1, entry: bytes(105, 14) }],
  SessionRequest: [{ account_id: "not-a-uuid", device_id: DEV, challenge: "x", signature: SIG }],
  Mutation: [
    {
      mutation_id: MUT,
      record_id: "has space",
      record_type: "login",
      expected_rev: 0,
      key_epoch: 1,
    },
    { mutation_id: MUT, record_id: "a", record_type: "login", expected_rev: -1, key_epoch: 1 },
  ],
  DeviceStatement: [{ ...statement, device_pubkey: "short" }],
  WsClientMessage: [{ type: "subscribe" }],
  VaultInviteRequest: [
    {
      invitee_account_id: ACC2,
      role: "boss",
      sealed_vault_keys: {},
      created_at: T,
      invite_sig: SIG,
    },
  ],
  AuthChallengeResponse: [{ challenge: "has+plus/slash=", expires_at: T }],
  ApprovalAnswerStatement: [
    { ...approvalStatement, grant_seconds: 28801 },
    { ...approvalStatement, pause_seconds: 86401 },
    { ...approvalStatement, decision: "maybe" },
    { ...approvalStatement, v: 2 },
  ],
  ApprovalCreateRequest: [
    { approval_id: APPROVAL, nonce: bytes(23, 26), ciphertext: bytes(400, 25), expires_at: T },
    { approval_id: APPROVAL, nonce: bytes(24, 26), ciphertext: bytes(8193, 25), expires_at: T },
  ],
  PushRegistrationRequest: [{ provider: "gcm", token: "x" }],
  ...recordInvalid,
};

/** Canonical JSON / signing-string vectors shared with Dart. */
export const canonicalCases = [
  {
    purpose: "device_enroll",
    statement,
  },
  {
    purpose: "auth",
    statement: { device_id: DEV, challenge: "abc", account_id: ACC },
  },
  {
    purpose: "vault_invite",
    statement: {
      vault_id: VAULT,
      inviter_account_id: ACC,
      invitee_account_id: ACC2,
      role: "editor",
      sealed_vault_keys: { "2": "b", "10": "c", "1": "a" },
      created_at: T,
    },
  },
  {
    purpose: "account_moved",
    statement: {
      challenge: "Y2hhbGxlbmdl",
      account_id: "0193a5b2-7c1e-7d3f-8a4b-1c2d3e4f5a6b",
      to_server: "https://api.lisovault.com",
      moved_at: T,
    },
  },
  {
    purpose: "agent_approval",
    statement: approvalStatement,
  },
  {
    purpose: "pairing_code",
    statement: { z: [1, true, null, 'é\n"\\\u0001'], a: { y: 0, b: -5 }, B: "upper" },
  },
].map((c) => ({ ...c, expected: signingString(c.purpose as never, c.statement as never) }));

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  mkdirSync(join(root, "fixtures"), { recursive: true });
  writeFileSync(
    join(root, "fixtures", "samples.json"),
    `${JSON.stringify({ valid, invalid }, null, 2)}\n`,
  );
  writeFileSync(
    join(root, "fixtures", "canonical.json"),
    `${JSON.stringify(canonicalCases, null, 2)}\n`,
  );
  writeFileSync(
    join(root, "fixtures", "records.json"),
    `${JSON.stringify(recordFixtures, null, 2)}\n`,
  );
  writeFileSync(
    join(root, "fixtures", "merge-vectors.json"),
    `${JSON.stringify(mergeVectors, null, 2)}\n`,
  );
  console.log("wrote fixtures/{samples,canonical,records,merge-vectors}.json");
}
