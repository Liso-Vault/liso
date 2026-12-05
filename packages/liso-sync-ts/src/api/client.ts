// SPDX-License-Identifier: Apache-2.0

import type {
  AccountDeleteRequest,
  BundleUpdateRequest,
  DeviceEnrollRequest,
  EmergencyInviteRequest,
  EmergencyKeysRequest,
  EmergencyWaitRequest,
  FileCreateRequest,
  MemberRemoveRequest,
  MemberRoleRequest,
  MutationBatchRequest,
  PairingCreateRequest,
  RecoveryLoginRequest,
  RegisterRequest,
  RegistrationInviteCreateRequest,
  SessionRequest,
  VaultCreateRequest,
  VaultInviteRequest,
  VaultRotateRequest,
} from "@liso/contracts";
import {
  AccountDeleteResponse,
  AccountInfo,
  AccountLookupResponse,
  AccountMovedResponse,
  AuthChallengeResponse,
  ChangesResponse,
  CLIENT_VERSION_HEADER,
  DeviceEnrollResponse,
  DeviceListResponse,
  DeviceResponse,
  EmergencyGrantListResponse,
  EmergencyGrantResponse,
  EmergencyVaultListResponse,
  ErrorResponse,
  FilePartResponse,
  FileResponse,
  InviteListResponse,
  MetaResponse,
  MIN_CLIENT_VERSION_HEADER,
  MutationBatchResponse,
  OkResponse,
  PairingCreateResponse,
  RecordResponse,
  RecoveryLoginResponse,
  RegisterResponse,
  RegistrationInviteResponse,
  RevisionListResponse,
  SessionResponse,
  signingBytes,
  VaultDetail,
  VaultListResponse,
  VaultMembersResponse,
} from "@liso/contracts";
import { mldsa65Sign, signDetached } from "@liso/crypto-ts";
import type { DeviceSigner } from "../account/device.js";
import { LisoApiError } from "../errors.js";
import { b64 } from "../util.js";

/** Minimal `fetch` signature, so hosts can inject their own (tests, proxies, service workers). */
export type FetchLike = (input: string, init?: RequestInit) => Promise<Response>;

/**
 * A device's long-lived hybrid signing identity, used to obtain 5-minute access tokens: either
 * raw secret keys, or a `DeviceSigner` (e.g. a non-extractable WebCrypto key). The client owns
 * it: `dispose()` and replacing it with another credential wipe the keys / dispose the signer.
 */
export type DeviceCredential = {
  accountId: string;
  deviceId: string;
} & (
  | {
      /** 64-byte libsodium Ed25519 secret key of the device. */
      deviceSecretKey: Uint8Array;
      /** 4032-byte ML-DSA-65 secret key of the device. */
      pqDeviceSecretKey: Uint8Array;
      signer?: never;
    }
  | { signer: DeviceSigner; deviceSecretKey?: never; pqDeviceSecretKey?: never }
);

/** True when both credentials hold the same key material (same signer or same key arrays). */
function sameKeys(a: DeviceCredential, b: DeviceCredential | null): boolean {
  if (!b) return false;
  if (a.signer || b.signer) return a.signer === b.signer;
  return a.deviceSecretKey === b.deviceSecretKey && a.pqDeviceSecretKey === b.pqDeviceSecretKey;
}

function wipeCredential(c: DeviceCredential): void {
  if (c.signer) {
    c.signer.dispose();
  } else {
    c.deviceSecretKey.fill(0);
    c.pqDeviceSecretKey.fill(0);
  }
}

export interface ApiClientOptions {
  /** Sync server base URL, e.g. `https://sync.example.com`. */
  serverUrl: string;
  fetch?: FetchLike;
  /** Sent as `X-Liso-Client-Version`; the server answers 426 `client_outdated` below its minimum. */
  clientVersion?: string;
  /** Validate every response with the contract schemas (default true). */
  validate?: boolean;
  /** Renew the access token this many ms before it expires (default 30 s). */
  renewMarginMs?: number;
  now?: () => number;
}

interface Schema<T> {
  parse(v: unknown): T;
}

interface RequestOpts<T> {
  body?: unknown;
  raw?: Uint8Array;
  auth?: boolean;
  query?: Record<string, string | number | undefined>;
  schema: Schema<T> | null;
  /** Non-2xx statuses whose body is still a success payload (409 for mutation batches). */
  okStatuses?: number[];
  headers?: Record<string, string>;
}

const enc = (s: string) => encodeURIComponent(s);

function isErrorEnvelope(
  v: unknown,
): v is { error: { code: string; message?: unknown; details?: unknown } } {
  if (!v || typeof v !== "object" || "results" in v) return false;
  const e = (v as { error?: unknown }).error;
  return !!e && typeof e === "object" && typeof (e as { code?: unknown }).code === "string";
}

/**
 * Typed client for every `/v1` endpoint (`@liso/contracts` ENDPOINTS). Bearer endpoints get a
 * token automatically: the client signs a server challenge with the device key (purpose `auth`)
 * whenever the token is missing, about to expire, or rejected with `token_expired`.
 */
export class ApiClient {
  readonly serverUrl: string;
  private readonly fetchImpl: FetchLike;
  private readonly validate: boolean;
  private readonly clientVersion: string | undefined;
  private readonly renewMarginMs: number;
  private readonly now: () => number;
  private credential: DeviceCredential | null = null;
  private session: SessionResponse | null = null;
  private renewing: Promise<SessionResponse> | null = null;
  /** Last `X-Liso-Min-Client-Version` seen. */
  minClientVersion: string | null = null;

  constructor(opts: ApiClientOptions) {
    this.serverUrl = opts.serverUrl.replace(/\/+$/, "");
    const f = opts.fetch ?? (globalThis.fetch as FetchLike | undefined);
    if (!f) throw new Error("no fetch available; pass ApiClientOptions.fetch");
    this.fetchImpl = (input, init) => f.call(globalThis, input, init);
    this.validate = opts.validate ?? true;
    this.clientVersion = opts.clientVersion;
    this.renewMarginMs = opts.renewMarginMs ?? 30_000;
    this.now = opts.now ?? Date.now;
  }

  // ------------------------------------------------------------------------------- credentials

  setCredential(credential: DeviceCredential | null): void {
    if (this.credential && !sameKeys(this.credential, credential)) wipeCredential(this.credential);
    if (
      this.credential &&
      (!credential ||
        credential.accountId !== this.credential.accountId ||
        credential.deviceId !== this.credential.deviceId)
    ) {
      this.session = null;
    }
    this.credential = credential;
  }

  get hasCredential(): boolean {
    return this.credential !== null;
  }

  /** Wipes both Ed25519 and ML-DSA-65 device secret keys (or disposes the signer) and clears the session. */
  dispose(): void {
    if (this.credential) wipeCredential(this.credential);
    this.credential = null;
    this.session = null;
  }

  /** Alias for `dispose()`. */
  close(): void {
    this.dispose();
  }

  /** Installs a session returned by register/enroll so the first call needs no challenge. */
  setSession(session: SessionResponse | null): void {
    this.session = session;
  }

  /** A valid access token, renewing it with a device-signed challenge when needed. */
  async accessToken(): Promise<string> {
    if (this.session && this.session.expires_at - this.renewMarginMs > this.now()) {
      return this.session.access_token;
    }
    return (await this.renewSession()).access_token;
  }

  /** Forces a new session (challenge → hybrid device signatures → token). */
  renewSession(): Promise<SessionResponse> {
    if (!this.renewing) {
      this.renewing = (async () => {
        const cred = this.credential;
        if (!cred) throw new LisoApiError("unauthorized", 401, "no device credential");
        const { challenge } = await this.authChallenge();
        const msg = signingBytes("auth", {
          challenge,
          account_id: cred.accountId,
          device_id: cred.deviceId,
        });
        let signature: string;
        let pq_signature: string;
        if (cred.signer) {
          const sigs = await cred.signer.sign(msg);
          signature = b64(sigs.signature);
          pq_signature = b64(sigs.pqSignature);
        } else {
          signature = b64(signDetached(msg, cred.deviceSecretKey));
          pq_signature = b64(mldsa65Sign(msg, cred.pqDeviceSecretKey));
        }
        const s = await this.authSession({
          account_id: cred.accountId,
          device_id: cred.deviceId,
          challenge,
          signature,
          pq_signature,
        });
        this.session = s;
        return s;
      })().finally(() => {
        this.renewing = null;
      });
    }
    return this.renewing;
  }

  // ------------------------------------------------------------------------------- transport

  url(path: string, query?: Record<string, string | number | undefined>): string {
    let u = `${this.serverUrl}${path}`;
    if (query) {
      const q = Object.entries(query)
        .filter(([, v]) => v !== undefined)
        .map(([k, v]) => `${enc(k)}=${enc(String(v))}`)
        .join("&");
      if (q) u += `?${q}`;
    }
    return u;
  }

  /** `ws(s)://…` URL for a socket path. */
  wsUrl(path: string, query?: Record<string, string>): string {
    return this.url(path, query).replace(/^http/, "ws");
  }

  private async send(method: string, path: string, opts: RequestOpts<unknown>, token?: string) {
    const headers: Record<string, string> = { ...(opts.headers ?? {}) };
    if (this.clientVersion) headers[CLIENT_VERSION_HEADER] = this.clientVersion;
    if (token) headers.Authorization = `Bearer ${token}`;
    let body: BodyInit | undefined;
    if (opts.raw) {
      headers["Content-Type"] = "application/octet-stream";
      body = opts.raw as unknown as BodyInit;
    } else if (opts.body !== undefined) {
      headers["Content-Type"] = "application/json";
      body = JSON.stringify(opts.body);
    }
    let res: Response;
    try {
      res = await this.fetchImpl(this.url(path, opts.query), {
        method,
        headers,
        ...(body !== undefined ? { body } : {}),
      });
    } catch (err) {
      throw new LisoApiError("network", 0, String((err as Error)?.message ?? err));
    }
    const min = res.headers.get(MIN_CLIENT_VERSION_HEADER);
    if (min) this.minClientVersion = min;
    return res;
  }

  private async errorFrom(res: Response): Promise<LisoApiError> {
    const text = await res.text().catch(() => "");
    try {
      const e = ErrorResponse.parse(JSON.parse(text));
      return new LisoApiError(e.error.code, res.status, e.error.message, e.error.details);
    } catch {
      return new LisoApiError("bad_response", res.status, text.slice(0, 200) || res.statusText);
    }
  }

  private async raw(method: string, path: string, opts: RequestOpts<unknown>): Promise<Response> {
    if (!opts.auth) return this.send(method, path, opts);
    let res = await this.send(method, path, opts, await this.accessToken());
    if (res.status === 401 && this.credential) {
      const err = await this.errorFrom(res.clone());
      if (err.code === "token_expired" || err.code === "unauthorized") {
        this.session = null;
        res = await this.send(method, path, opts, await this.accessToken());
      }
    }
    return res;
  }

  async request<T>(method: string, path: string, opts: RequestOpts<T>): Promise<T> {
    const res = await this.raw(method, path, opts as RequestOpts<unknown>);
    if (!res.ok && !(opts.okStatuses ?? []).includes(res.status)) throw await this.errorFrom(res);
    const text = await res.text();
    let json: unknown;
    try {
      json = text ? JSON.parse(text) : {};
    } catch {
      throw new LisoApiError("bad_response", res.status, "response is not JSON");
    }
    // An allowed non-2xx status can still carry an error envelope (409 `account_moved`).
    if (!res.ok && isErrorEnvelope(json)) {
      const e = json.error;
      throw new LisoApiError(e.code as never, res.status, String(e.message ?? ""), e.details);
    }
    if (!opts.schema || !this.validate) return json as T;
    try {
      return opts.schema.parse(json);
    } catch (err) {
      throw new LisoApiError("bad_response", res.status, `response failed validation: ${err}`);
    }
  }

  // ------------------------------------------------------------------------------- meta + auth

  meta(): Promise<MetaResponse> {
    return this.request("GET", "/v1/meta", { schema: MetaResponse });
  }

  authChallenge(): Promise<AuthChallengeResponse> {
    return this.request("POST", "/v1/auth/challenge", { body: {}, schema: AuthChallengeResponse });
  }

  authSession(req: SessionRequest): Promise<SessionResponse> {
    return this.request("POST", "/v1/auth/session", { body: req, schema: SessionResponse });
  }

  authRecovery(req: RecoveryLoginRequest): Promise<RecoveryLoginResponse> {
    return this.request("POST", "/v1/auth/recovery", { body: req, schema: RecoveryLoginResponse });
  }

  register(req: RegisterRequest): Promise<RegisterResponse> {
    return this.request("POST", "/v1/accounts", { body: req, schema: RegisterResponse });
  }

  enrollDevice(req: DeviceEnrollRequest): Promise<DeviceEnrollResponse> {
    return this.request("POST", "/v1/devices/enroll", { body: req, schema: DeviceEnrollResponse });
  }

  // ------------------------------------------------------------------------------- account

  accountLookup(q: { liso_id: string } | { account_id: string }): Promise<AccountLookupResponse> {
    return this.request("GET", "/v1/accounts/lookup", {
      auth: true,
      query: q,
      schema: AccountLookupResponse,
    });
  }

  account(): Promise<AccountInfo> {
    return this.request("GET", "/v1/account", { auth: true, schema: AccountInfo });
  }

  updateBundle(req: BundleUpdateRequest): Promise<AccountInfo> {
    return this.request("PUT", "/v1/account/bundle", {
      auth: true,
      body: req,
      schema: AccountInfo,
    });
  }

  deleteAccount(req: AccountDeleteRequest): Promise<AccountDeleteResponse> {
    return this.request("DELETE", "/v1/account", {
      auth: true,
      body: req,
      schema: AccountDeleteResponse,
    });
  }

  /** `GET /v1/account/moved`: the signed notice when this account moved to another server. */
  accountMovedGet(): Promise<AccountMovedResponse> {
    return this.request("GET", "/v1/account/moved", { auth: true, schema: AccountMovedResponse });
  }

  invites(): Promise<InviteListResponse> {
    return this.request("GET", "/v1/account/invites", { auth: true, schema: InviteListResponse });
  }

  createRegistrationInvite(
    req: RegistrationInviteCreateRequest = {},
  ): Promise<RegistrationInviteResponse> {
    return this.request("POST", "/v1/registration-invites", {
      auth: true,
      body: req,
      schema: RegistrationInviteResponse,
    });
  }

  devices(): Promise<DeviceListResponse> {
    return this.request("GET", "/v1/devices", { auth: true, schema: DeviceListResponse });
  }

  revokeDevice(deviceId: string): Promise<DeviceResponse> {
    return this.request("POST", `/v1/devices/${enc(deviceId)}/revoke`, {
      auth: true,
      body: {},
      schema: DeviceResponse,
    });
  }

  // ------------------------------------------------------------------------------- vaults

  createVault(req: VaultCreateRequest): Promise<VaultDetail> {
    return this.request("POST", "/v1/vaults", { auth: true, body: req, schema: VaultDetail });
  }

  vaults(): Promise<VaultListResponse> {
    return this.request("GET", "/v1/vaults", { auth: true, schema: VaultListResponse });
  }

  vault(vaultId: string): Promise<VaultDetail> {
    return this.request("GET", `/v1/vaults/${enc(vaultId)}`, { auth: true, schema: VaultDetail });
  }

  deleteVault(vaultId: string): Promise<OkResponse> {
    return this.request("DELETE", `/v1/vaults/${enc(vaultId)}`, { auth: true, schema: OkResponse });
  }

  members(vaultId: string): Promise<VaultMembersResponse> {
    return this.request("GET", `/v1/vaults/${enc(vaultId)}/members`, {
      auth: true,
      schema: VaultMembersResponse,
    });
  }

  invite(vaultId: string, req: VaultInviteRequest): Promise<VaultMembersResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/invites`, {
      auth: true,
      body: req,
      schema: VaultMembersResponse,
    });
  }

  acceptInvite(vaultId: string): Promise<VaultDetail> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/invites/accept`, {
      auth: true,
      body: {},
      schema: VaultDetail,
    });
  }

  declineInvite(vaultId: string): Promise<OkResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/invites/decline`, {
      auth: true,
      body: {},
      schema: OkResponse,
    });
  }

  removeMember(
    vaultId: string,
    accountId: string,
    req: MemberRemoveRequest,
  ): Promise<VaultMembersResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/members/${enc(accountId)}/remove`, {
      auth: true,
      body: req,
      schema: VaultMembersResponse,
    });
  }

  setMemberRole(
    vaultId: string,
    accountId: string,
    req: MemberRoleRequest,
  ): Promise<VaultMembersResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/members/${enc(accountId)}/role`, {
      auth: true,
      body: req,
      schema: VaultMembersResponse,
    });
  }

  leaveVault(vaultId: string): Promise<OkResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/leave`, {
      auth: true,
      body: {},
      schema: OkResponse,
    });
  }

  rotateVault(vaultId: string, req: VaultRotateRequest): Promise<VaultMembersResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/rotate`, {
      auth: true,
      body: req,
      schema: VaultMembersResponse,
    });
  }

  /** 200 when every mutation applied, 409 (same body) when any conflicted or was rejected. */
  mutate(vaultId: string, req: MutationBatchRequest): Promise<MutationBatchResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/mutations`, {
      auth: true,
      body: req,
      schema: MutationBatchResponse,
      okStatuses: [409],
    });
  }

  changes(vaultId: string, since: number, limit?: number): Promise<ChangesResponse> {
    return this.request("GET", `/v1/vaults/${enc(vaultId)}/changes`, {
      auth: true,
      query: { since, limit },
      schema: ChangesResponse,
    });
  }

  record(vaultId: string, recordId: string): Promise<RecordResponse> {
    return this.request("GET", `/v1/vaults/${enc(vaultId)}/records/${enc(recordId)}`, {
      auth: true,
      schema: RecordResponse,
    });
  }

  revisions(vaultId: string, recordId: string): Promise<RevisionListResponse> {
    return this.request("GET", `/v1/vaults/${enc(vaultId)}/records/${enc(recordId)}/revisions`, {
      auth: true,
      schema: RevisionListResponse,
    });
  }

  // ------------------------------------------------------------------------------- emergency access

  /** Grants where this account is the grantor (with the stored key refs). */
  emergencyContacts(): Promise<EmergencyGrantListResponse> {
    return this.request("GET", "/v1/emergency/contacts", {
      auth: true,
      schema: EmergencyGrantListResponse,
    });
  }

  emergencyInvite(req: EmergencyInviteRequest): Promise<EmergencyGrantResponse> {
    return this.request("POST", "/v1/emergency/contacts", {
      auth: true,
      body: req,
      schema: EmergencyGrantResponse,
    });
  }

  emergencyConfirm(grantId: string, req: EmergencyKeysRequest): Promise<EmergencyGrantResponse> {
    return this.request("POST", `/v1/emergency/contacts/${enc(grantId)}/confirm`, {
      auth: true,
      body: req,
      schema: EmergencyGrantResponse,
    });
  }

  emergencyKeys(grantId: string, req: EmergencyKeysRequest): Promise<EmergencyGrantResponse> {
    return this.request("POST", `/v1/emergency/contacts/${enc(grantId)}/keys`, {
      auth: true,
      body: req,
      schema: EmergencyGrantResponse,
    });
  }

  emergencyWait(grantId: string, req: EmergencyWaitRequest): Promise<EmergencyGrantResponse> {
    return this.request("POST", `/v1/emergency/contacts/${enc(grantId)}/wait`, {
      auth: true,
      body: req,
      schema: EmergencyGrantResponse,
    });
  }

  emergencyApprove(grantId: string): Promise<EmergencyGrantResponse> {
    return this.request("POST", `/v1/emergency/contacts/${enc(grantId)}/approve`, {
      auth: true,
      body: {},
      schema: EmergencyGrantResponse,
    });
  }

  emergencyReject(grantId: string): Promise<EmergencyGrantResponse> {
    return this.request("POST", `/v1/emergency/contacts/${enc(grantId)}/reject`, {
      auth: true,
      body: {},
      schema: EmergencyGrantResponse,
    });
  }

  emergencyRevoke(grantId: string): Promise<OkResponse> {
    return this.request("DELETE", `/v1/emergency/contacts/${enc(grantId)}`, {
      auth: true,
      schema: OkResponse,
    });
  }

  /** Grants where this account is the trusted contact. */
  emergencyGranted(): Promise<EmergencyGrantListResponse> {
    return this.request("GET", "/v1/emergency/granted", {
      auth: true,
      schema: EmergencyGrantListResponse,
    });
  }

  emergencyAccept(grantId: string): Promise<EmergencyGrantResponse> {
    return this.request("POST", `/v1/emergency/granted/${enc(grantId)}/accept`, {
      auth: true,
      body: {},
      schema: EmergencyGrantResponse,
    });
  }

  emergencyRequest(grantId: string): Promise<EmergencyGrantResponse> {
    return this.request("POST", `/v1/emergency/granted/${enc(grantId)}/request`, {
      auth: true,
      body: {},
      schema: EmergencyGrantResponse,
    });
  }

  emergencyLeave(grantId: string): Promise<OkResponse> {
    return this.request("DELETE", `/v1/emergency/granted/${enc(grantId)}`, {
      auth: true,
      schema: OkResponse,
    });
  }

  /** The grantor's vaults and released key entries; `forbidden` until access is granted. */
  emergencyVaults(grantId: string): Promise<EmergencyVaultListResponse> {
    return this.request("GET", `/v1/emergency/granted/${enc(grantId)}/vaults`, {
      auth: true,
      schema: EmergencyVaultListResponse,
    });
  }

  emergencyChanges(
    grantId: string,
    vaultId: string,
    since: number,
    limit?: number,
  ): Promise<ChangesResponse> {
    return this.request(
      "GET",
      `/v1/emergency/granted/${enc(grantId)}/vaults/${enc(vaultId)}/changes`,
      { auth: true, query: { since, limit }, schema: ChangesResponse },
    );
  }

  // ------------------------------------------------------------------------------- files

  createFile(vaultId: string, req: FileCreateRequest): Promise<FileResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/files`, {
      auth: true,
      body: req,
      schema: FileResponse,
    });
  }

  uploadFilePart(
    vaultId: string,
    fileId: string,
    partNumber: number,
    bytes: Uint8Array,
  ): Promise<FilePartResponse> {
    return this.request(
      "PUT",
      `/v1/vaults/${enc(vaultId)}/files/${enc(fileId)}/parts/${partNumber}`,
      {
        auth: true,
        raw: bytes,
        schema: FilePartResponse,
      },
    );
  }

  completeFile(vaultId: string, fileId: string): Promise<FileResponse> {
    return this.request("POST", `/v1/vaults/${enc(vaultId)}/files/${enc(fileId)}/complete`, {
      auth: true,
      body: {},
      schema: FileResponse,
    });
  }

  fileInfo(vaultId: string, fileId: string): Promise<FileResponse> {
    return this.request("GET", `/v1/vaults/${enc(vaultId)}/files/${enc(fileId)}/info`, {
      auth: true,
      schema: FileResponse,
    });
  }

  /** Downloads (a byte range of) an encrypted file. `range` is inclusive `[start, end]`. */
  async downloadFile(
    vaultId: string,
    fileId: string,
    range?: [number, number],
  ): Promise<Uint8Array> {
    const opts: RequestOpts<unknown> = {
      auth: true,
      schema: null,
      ...(range ? { headers: { Range: `bytes=${range[0]}-${range[1]}` } } : {}),
    };
    const res = await this.raw("GET", `/v1/vaults/${enc(vaultId)}/files/${enc(fileId)}`, opts);
    if (!res.ok) throw await this.errorFrom(res);
    return new Uint8Array(await res.arrayBuffer());
  }

  deleteFile(vaultId: string, fileId: string): Promise<OkResponse> {
    return this.request("DELETE", `/v1/vaults/${enc(vaultId)}/files/${enc(fileId)}`, {
      auth: true,
      schema: OkResponse,
    });
  }

  // ------------------------------------------------------------------------------- pairing + sockets

  createPairing(req: PairingCreateRequest): Promise<PairingCreateResponse> {
    return this.request("POST", "/v1/pairing", { body: req, schema: PairingCreateResponse });
  }

  pairingSocketUrl(pairingId: string): string {
    return this.wsUrl(`/v1/pairing/${enc(pairingId)}/ws`);
  }

  accountSocketUrl(accountId: string, deviceId: string): string {
    return this.wsUrl("/v1/ws", { account_id: accountId, device_id: deviceId });
  }
}
