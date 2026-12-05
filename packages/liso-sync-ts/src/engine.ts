// SPDX-License-Identifier: Apache-2.0
import {
  type AccountBundle,
  type AccountDeleteResponse,
  type AccountEvent,
  type AccountInfo,
  type DeviceEnrollRequest,
  type DevicePlatform,
  type DeviceStatement,
  type FileManifestRecord,
  LIMITS,
  type MemberInfo,
  type MembershipChange,
  type MutationResult,
  mergeRecord,
  RecordCodecError,
  type RecordConflict,
  type RecordPayload,
  SINGLETON_RECORD_IDS,
  signingBytes,
  type VaultInvite,
  type VaultKind,
  type VaultMembersResponse,
  type VaultRecord,
  type VaultRole,
} from "@liso/contracts";
import {
  type AccountKeyset,
  createPasswordSlot,
  createRecoverySlot,
  derivePqRecoveryAuthKeyPair,
  deriveRecoveryAuthKeyPair,
  deriveRecoveryKek,
  generateAccountKeyset,
  generateKey,
  generateMnemonic,
  LisoCryptoError,
  lisoId,
  mldsa65Sign,
  mldsa65Verify,
  mnemonicToSeed,
  newKdfParams,
  openPasswordSlot,
  openRecoverySlot,
  ready,
  safetyNumberV2,
  signArmoredTextV2,
  signDetached,
  uuidToBytes,
  verifyDetached,
  wipeAccountKeyset,
} from "@liso/crypto-ts";
import {
  buildBundle,
  findSlot,
  openSharedVaultKey,
  passwordSlotFromJson,
  type SharedEntrySigner,
  sealPersonalVaultKey,
  sealSharedVaultKey,
  signAccountKeyBinding,
  unwrapKeyset,
  verifyAccountKeyBinding,
  withPasswordSlot,
  withRecoverySlot,
  wrapKeyset,
  wrappedKeyFromJson,
} from "./account/bundle.js";
import {
  type DeviceKeyStore,
  type DeviceSigner,
  decodeDeviceSeed,
  deviceKeyPairFromSeed,
  generateDeviceKeyPair,
  seedDeviceSigner,
  wipeDeviceKeyPair,
} from "./account/device.js";
import {
  MOVED_NOTICE_META,
  MOVED_PREF_KEY,
  type MovedNotice,
  parseMovedNotice,
  sameServer,
  serverNoticeFromError,
  verifyServerMovedNotice,
} from "./account/moved.js";
import { ApproverPairing, NewDevicePairing, type PairingGrantPayload } from "./account/pairing.js";
import { ApiClient, type FetchLike } from "./api/client.js";
import { AccountSocket, type WebSocketFactory } from "./api/socket.js";
import { LisoApiError, LisoSyncError, syncFail } from "./errors.js";
import type {
  PendingWrite,
  StorageAdapter,
  StoredRecord,
  StoredSigner,
  StoredVault,
} from "./storage/types.js";
import { b64, Emitter, Mutex, unb64, uuidv7 } from "./util.js";
import { UnlockedKeys, VaultKeyring } from "./vault/crypto.js";
import {
  checkFileName,
  encryptedRange,
  FILE_PART_BYTES,
  manifestFolder,
  openFile,
  openFileRange,
  sealFile,
  updateManifest,
} from "./vault/files.js";
import {
  type IndexedRecord,
  RecordIndex,
  recordIdOf,
  type SearchHit,
  type SearchOptions,
} from "./vault/index.js";

/** Persisted (meta `account`) device enrollment and the opaque account bundle. */
export interface AccountState {
  v: 2;
  server_url: string;
  account_id: string;
  device_id: string;
  /**
   * base64url 65-byte DeviceSeed v2 (`0x02 ‖ ed25519_seed(32) ‖ mldsa65_seed(32)`). Absent when
   * `device_key` names the `DeviceKeyStore` that holds this device's keys instead.
   */
  device_seed?: string;
  /** `DeviceKeyStore.kind` holding the device keys (Audit E1b); set instead of `device_seed`. */
  device_key?: string;
  device_public_key: string;
  pq_device_public_key: string;
  platform: DevicePlatform;
  liso_id: string;
  identity_pubkey: string;
  pq_sharing_pubkey: string;
  pq_identity_pubkey: string;
  recovery_auth_pubkey: string;
  pq_recovery_auth_pubkey: string;
  key_binding_sig: string;
  pq_key_binding_sig: string;
  bundle: AccountBundle;
  bundle_version: number;
}

export interface VaultInfo {
  vaultId: string;
  kind: VaultKind;
  role: VaultRole;
  currentEpoch: number;
  cursor: number;
  ownerAccountId: string | null;
  /** All epoch keys opened (false when locked or a key failed to open). */
  keysLoaded: boolean;
  /** Identity public keys of shared vault signers pinned on first use without Safety Number check (Audit C6d). */
  unverifiedSigners: string[];
}

export interface ConflictEvent {
  vaultId: string;
  recordId: string;
  /** `merged`: 3-way merge ran (see `conflicts` for same-field clashes); `delete_vs_edit`. */
  kind: "merged" | "delete_vs_edit" | "resurrected";
  conflicts: RecordConflict[];
}

export interface LisoVaultEvents extends Record<string, unknown> {
  unlocked: undefined;
  locked: undefined;
  /** Records changed in the index (local write, remote change or conflict merge). */
  change: { vaultId: string; recordIds: string[]; source: "local" | "remote" | "merge" };
  vaultsChanged: undefined;
  conflict: ConflictEvent;
  /** A write the server refused for good (`forbidden`, `payload_too_large`, ...); it is parked. */
  writeRejected: { vaultId: string; recordId: string; code: string };
  invite: VaultInvite;
  /** Rev or seq went backwards (PLAN §5.4: the server may roll back; warn the user). */
  regression: { vaultId: string; recordId?: string; known: number; got: number };
  /** Audit C6d (D3): a shared vault epoch was opened with a first-seen (unverified) signer. */
  unverifiedSigner: {
    vaultId: string;
    accountId: string;
    identityPubkey: string;
    pqIdentityPubkey: string;
  };
  syncError: unknown;
  /** This device was revoked: local data has been wiped. */
  revoked: undefined;
  realtime: { connected: boolean };
  accountUpdated: AccountInfo;
  /**
   * The account moved to another server (settings pref or a verified server notice). While a
   * notice is known the old server is no longer synced with and can never wipe this device;
   * call `followMove()` to switch.
   */
  moved: MovedNotice;
}

export interface LisoVaultOptions {
  storage: StorageAdapter;
  /** Needed before an account exists on this device (create, recover, pair). */
  serverUrl?: string;
  fetch?: FetchLike;
  webSocket?: WebSocketFactory;
  clientVersion?: string;
  /** Device platform for enrollment (default `extension`). */
  platform?: DevicePlatform;
  deviceName?: string;
  /** Argon2id parameters for new password slots (default m = 64 MiB, t = 3). */
  kdf?: { memKib?: number; iterations?: number; allowWeakForTesting?: boolean };
  /**
   * Where new device keys live (Audit E1b), e.g. `WebCryptoDeviceKeyStore` for non-extractable
   * browser keys. Without it, or when its `create` returns null, the device keeps a dual seed
   * in the account state.
   */
  deviceKeyStore?: DeviceKeyStore;
  /** Debounce for automatic flushes after local writes (default 250 ms; `-1` disables). */
  flushDebounceMs?: number;
  now?: () => number;
}

const WRITE_ROLES: VaultRole[] = ["owner", "admin", "editor"];
const ACCOUNT_KEY = "account";
const IDENTITIES_KEY = "identities";
const FILE_HEADER_BYTES = 28;

/** Another account's hybrid public keys as this device pinned them (trust on first use). */
export interface PinnedIdentity {
  account_id: string;
  liso_id: string;
  identity_pubkey: string;
  pq_identity_pubkey: string;
  pq_sharing_pubkey: string;
}

/** A device being enrolled: its signer, how its keys are saved, and the enrollment request. */
interface NewDevice {
  deviceId: string;
  signer: DeviceSigner;
  /** True when `deviceKeyStore` holds the keys. */
  external: boolean;
  keyFields: { device_seed: string } | { device_key: string };
  request: DeviceEnrollRequest;
}

function hasUpdatedAt(p: RecordPayload): p is RecordPayload & { updated_at: number } {
  return "updated_at" in p;
}

/**
 * The vault engine: account flows (create, recover, unlock, pair), per-epoch vault keys, an
 * encrypted local store (StorageAdapter, ciphertext only), local-first writes flushed as
 * idempotent mutations with 3-way conflict merge, change-feed catch-up, the account socket with
 * reconnect, and an in-memory decrypted index with search. `lock()` wipes every key and the index.
 */
export class LisoVault extends Emitter<LisoVaultEvents> {
  readonly storage: StorageAdapter;
  private readonly opts: LisoVaultOptions;
  private readonly now: () => number;
  private state: AccountState | null = null;
  private apiClient: ApiClient | null = null;
  private keys: UnlockedKeys | null = null;
  private readonly keyrings = new Map<string, VaultKeyring>();
  private readonly index = new RecordIndex();
  private socket: AccountSocket | null = null;
  private readonly syncMutex = new Mutex();
  private flushTimer: ReturnType<typeof setTimeout> | null = null;
  /** A move this device knows about and has not followed yet (meta `move.notice`). */
  private moved: MovedNotice | null = null;

  private constructor(opts: LisoVaultOptions) {
    super();
    this.opts = opts;
    this.storage = opts.storage;
    this.now = opts.now ?? Date.now;
  }

  /**
   * Loads libsodium and any enrollment saved in `storage`.
   * If `storage` holds leftover Liso 2.0 data (v1 account state or a 32-byte v1 device seed),
   * clears local storage and throws `LisoSyncError("legacy_data_cleared")`.
   */
  static async open(opts: LisoVaultOptions): Promise<LisoVault> {
    await ready();
    const v = new LisoVault(opts);
    const raw = await opts.storage.getMeta<Record<string, unknown>>(ACCOUNT_KEY);
    if (raw) {
      let legacy =
        raw.v !== 2 ||
        (typeof raw.device_seed !== "string" && typeof raw.device_key !== "string") ||
        typeof raw.pq_identity_pubkey !== "string" ||
        typeof raw.pq_sharing_pubkey !== "string";
      if (!legacy && typeof raw.device_seed === "string") {
        try {
          const { edSeed, pqSeed } = decodeDeviceSeed(unb64(raw.device_seed as string));
          edSeed.fill(0);
          pqSeed.fill(0);
        } catch (err) {
          if (err instanceof LisoCryptoError && err.code === "unsupported") {
            legacy = true;
          } else {
            throw err;
          }
        }
      }
      if (legacy) {
        await opts.storage.clear();
        syncFail(
          "legacy_data_cleared",
          "This device held data from Liso 2.0, which has been cleared. Please sign in again on Liso 2.1.",
        );
      }
      v.state = raw as unknown as AccountState;
      await v.installApi(v.state);
      const n = parseMovedNotice(await opts.storage.getMeta(MOVED_NOTICE_META));
      v.moved = n && !sameServer(n.to_server, v.state.server_url) ? n : null;
    }
    return v;
  }

  // ------------------------------------------------------------------------------- state

  get isEnrolled(): boolean {
    return this.state !== null;
  }
  get isUnlocked(): boolean {
    return this.keys !== null;
  }
  get accountId(): string | null {
    return this.state?.account_id ?? null;
  }
  get deviceId(): string | null {
    return this.state?.device_id ?? null;
  }
  get lisoId(): string | null {
    return this.state?.liso_id ?? null;
  }
  get account(): Readonly<AccountState> | null {
    return this.state;
  }
  get realtimeConnected(): boolean {
    return this.socket?.connected ?? false;
  }

  /** The API client (with this device's credential once enrolled). */
  get api(): ApiClient {
    if (this.apiClient) return this.apiClient;
    const url = this.opts.serverUrl ?? syncFail("not_enrolled", "no server URL");
    this.apiClient = this.newApi(url);
    return this.apiClient;
  }

  private newApi(serverUrl: string): ApiClient {
    return new ApiClient({
      serverUrl,
      ...(this.opts.fetch ? { fetch: this.opts.fetch } : {}),
      ...(this.opts.clientVersion ? { clientVersion: this.opts.clientVersion } : {}),
      now: this.now,
    });
  }

  private async installApi(st: AccountState): Promise<void> {
    if (!this.apiClient || this.apiClient.serverUrl !== st.server_url.replace(/\/+$/, "")) {
      this.apiClient?.dispose();
      this.apiClient = this.newApi(st.server_url);
    }
    if (st.device_key !== undefined) {
      const store = this.opts.deviceKeyStore;
      if (!store || store.kind !== st.device_key) {
        syncFail("device_key_unavailable", `no device key store "${st.device_key}"`);
      }
      const signer = await store.load(this.storage, st.device_id);
      this.apiClient.setCredential({ accountId: st.account_id, deviceId: st.device_id, signer });
      return;
    }
    const kp = deviceKeyPairFromSeed(
      unb64(st.device_seed ?? syncFail("device_key_unavailable", "no device seed")),
    );
    kp.seed.fill(0);
    this.apiClient.setCredential({
      accountId: st.account_id,
      deviceId: st.device_id,
      deviceSecretKey: kp.secretKey,
      pqDeviceSecretKey: kp.pqSecretKey,
    });
  }

  private requireState(): AccountState {
    return this.state ?? syncFail("not_enrolled");
  }

  private requireKeys(): UnlockedKeys {
    return this.keys ?? syncFail("locked");
  }

  private async saveState(st: AccountState): Promise<void> {
    this.state = st;
    await this.storage.setMeta(ACCOUNT_KEY, st);
    await this.installApi(st);
  }

  private kdfParams() {
    return newKdfParams(this.opts.kdf ?? {});
  }

  // ------------------------------------------------------------------------------- account flows

  /**
   * Creates a new account on the server with this device as its first device, a recovery slot,
   * a password slot and a personal vault. Returns the recovery phrase (24 words by default):
   * show it once.
   */
  async createAccount(input: {
    password: string;
    setupCode?: string;
    inviteCode?: string;
    words?: 12 | 24;
    personalVaultName?: string;
  }): Promise<{ recoveryPhrase: string; accountId: string; personalVaultId: string }> {
    if (this.state) syncFail("invalid_argument", "this storage already holds an account");
    const api = this.api;
    const phrase = generateMnemonic(input.words ?? 24);
    const seed = mnemonicToSeed(phrase);
    const rkek = deriveRecoveryKek(seed);
    const rauth = deriveRecoveryAuthKeyPair(seed);
    const pqRauth = derivePqRecoveryAuthKeyPair(seed);
    seed.fill(0);
    const amk = generateKey();
    const keyset = generateAccountKeyset();
    const accountId = uuidv7(this.now());
    const accountIdBytes = uuidToBytes(accountId);
    let device: NewDevice;
    try {
      device = await this.newDevice(accountId, keyset);
    } catch (err) {
      rkek.fill(0);
      rauth.seed.fill(0);
      rauth.secretKey.fill(0);
      pqRauth.seed.fill(0);
      pqRauth.secretKey.fill(0);
      amk.fill(0);
      wipeAccountKeyset(keyset);
      throw err;
    }
    try {
      const bundle = buildBundle({
        recoverySlot: createRecoverySlot({ recoveryKek: rkek, amk, accountId: accountIdBytes }),
        passwordSlot: createPasswordSlot({
          password: input.password,
          amk,
          accountId: accountIdBytes,
          params: this.kdfParams(),
          ...(this.opts.kdf?.allowWeakForTesting ? { allowWeakForTesting: true } : {}),
        }),
        wrappedKeyset: wrapKeyset(amk, keyset, accountIdBytes),
      });
      const id = lisoId(keyset.identityPublicKey, keyset.pqIdentityPublicKey).replaceAll("-", "");
      const { key_binding_sig, pq_key_binding_sig } = signAccountKeyBinding(accountId, keyset);
      const { challenge } = await api.authChallenge();
      const pubs = {
        account_id: accountId,
        liso_id: id,
        identity_pubkey: b64(keyset.identityPublicKey),
        recovery_auth_pubkey: b64(rauth.publicKey),
        pq_sharing_pubkey: b64(keyset.pqSharingPublicKey),
        pq_identity_pubkey: b64(keyset.pqIdentityPublicKey),
        pq_recovery_auth_pubkey: b64(pqRauth.publicKey),
        key_binding_sig,
        pq_key_binding_sig,
      };
      const regMsg = signingBytes("register", { challenge, ...pubs });
      const recoverySignature = b64(signDetached(regMsg, rauth.secretKey));
      const pqRecoverySignature = b64(mldsa65Sign(regMsg, pqRauth.secretKey));
      const res = await api.register({
        ...pubs,
        bundle,
        challenge,
        recovery_signature: recoverySignature,
        pq_recovery_signature: pqRecoverySignature,
        device: device.request,
        ...(input.setupCode ? { setup_code: input.setupCode } : {}),
        ...(input.inviteCode ? { invite_code: input.inviteCode } : {}),
      });
      await this.saveState({
        v: 2,
        server_url: api.serverUrl,
        device_id: device.deviceId,
        ...device.keyFields,
        device_public_key: device.request.statement.device_pubkey,
        pq_device_public_key: device.request.statement.pq_device_pubkey,
        platform: device.request.statement.platform,
        ...pubs,
        bundle: res.account.bundle,
        bundle_version: res.account.bundle_version,
      });
      this.api.setSession(res.session);
      this.setUnlocked(new UnlockedKeys(accountId, amk, keyset));
    } catch (err) {
      amk.fill(0);
      wipeAccountKeyset(keyset);
      throw err;
    } finally {
      rkek.fill(0);
      rauth.seed.fill(0);
      rauth.secretKey.fill(0);
      pqRauth.seed.fill(0);
      pqRauth.secretKey.fill(0);
      await this.releaseDevice(device);
    }
    const personalVaultId = await this.createVault("personal", {
      name: input.personalVaultName ?? "Personal",
    });
    return { recoveryPhrase: phrase, accountId, personalVaultId };
  }

  /**
   * New device keys (from `deviceKeyStore` when it can hold them, else a dual seed) and the
   * hybrid-signed enrollment request. Call `releaseDevice` when done.
   */
  private async newDevice(accountId: string, keyset: AccountKeyset): Promise<NewDevice> {
    const deviceId = uuidv7(this.now());
    const store = this.opts.deviceKeyStore;
    const external = store ? await store.create(this.storage, deviceId) : null;
    let signer: DeviceSigner;
    let keyFields: NewDevice["keyFields"];
    if (external && store) {
      signer = external;
      keyFields = { device_key: store.kind };
    } else {
      const kp = generateDeviceKeyPair();
      try {
        signer = seedDeviceSigner(kp);
        keyFields = { device_seed: b64(kp.seed) };
      } finally {
        wipeDeviceKeyPair(kp);
      }
    }
    try {
      const statement: DeviceStatement = {
        account_id: accountId,
        device_id: deviceId,
        device_pubkey: b64(signer.publicKey),
        pq_device_pubkey: b64(signer.pqPublicKey),
        platform: this.opts.platform ?? "extension",
        created_at: this.now(),
        ...(this.opts.deviceName ? { name: this.opts.deviceName } : {}),
      };
      const enrollMsg = signingBytes("device_enroll", statement);
      const possession = await signer.sign(signingBytes("device_possession", statement));
      return {
        deviceId,
        signer,
        external: external !== null,
        keyFields,
        request: {
          statement,
          identity_signature: b64(signDetached(enrollMsg, keyset.identitySecretKey)),
          pq_identity_signature: b64(mldsa65Sign(enrollMsg, keyset.pqIdentitySecretKey)),
          device_signature: b64(possession.signature),
          pq_device_signature: b64(possession.pqSignature),
        },
      };
    } catch (err) {
      signer.dispose();
      if (external && store) await store.remove(this.storage, deviceId).catch(() => undefined);
      throw err;
    }
  }

  /**
   * Disposes a new device's signer; a store-held key is deleted unless its enrollment was saved
   * as this storage's account state.
   */
  private async releaseDevice(device: NewDevice): Promise<void> {
    device.signer.dispose();
    const store = this.opts.deviceKeyStore;
    if (device.external && store && this.state?.device_id !== device.deviceId) {
      await store.remove(this.storage, device.deviceId).catch(() => undefined);
    }
  }

  /** Enrolls this device with the hybrid identity keys and saves the v2 enrollment. */
  private async enrollThisDevice(account: AccountInfo, keyset: AccountKeyset): Promise<void> {
    if (
      account.identity_pubkey !== b64(keyset.identityPublicKey) ||
      account.pq_identity_pubkey !== b64(keyset.pqIdentityPublicKey) ||
      account.pq_sharing_pubkey !== b64(keyset.pqSharingPublicKey)
    ) {
      throw new LisoCryptoError("auth_failed", "keyset does not match the account identity keys");
    }
    verifyAccountKeyBinding(account);
    const device = await this.newDevice(account.account_id, keyset);
    try {
      const res = await this.api.enrollDevice(device.request);
      await this.saveState({
        v: 2,
        server_url: this.api.serverUrl,
        account_id: account.account_id,
        device_id: device.deviceId,
        ...device.keyFields,
        device_public_key: device.request.statement.device_pubkey,
        pq_device_public_key: device.request.statement.pq_device_pubkey,
        platform: device.request.statement.platform,
        liso_id: account.liso_id,
        identity_pubkey: account.identity_pubkey,
        pq_sharing_pubkey: account.pq_sharing_pubkey,
        pq_identity_pubkey: account.pq_identity_pubkey,
        recovery_auth_pubkey: account.recovery_auth_pubkey,
        pq_recovery_auth_pubkey: account.pq_recovery_auth_pubkey,
        key_binding_sig: account.key_binding_sig,
        pq_key_binding_sig: account.pq_key_binding_sig,
        bundle: account.bundle,
        bundle_version: account.bundle_version,
      });
      this.api.setSession(res.session);
    } finally {
      await this.releaseDevice(device);
    }
  }

  /**
   * Recovery-phrase login on a new device (PLAN §5.2): challenge signed by BOTH Recovery Auth
   * Keys (Ed25519 + ML-DSA-65) → account bundle → AMK from the recovery slot → enroll this device.
   * Accepts 12-word or 24-word phrases. With `password`, also writes a new password slot.
   * Leaves the vault unlocked and synced.
   */
  async recoverAccount(input: { phrase: string; password?: string }): Promise<void> {
    if (this.state) syncFail("invalid_argument", "this storage already holds an account");
    const api = this.api;
    const seed = mnemonicToSeed(input.phrase);
    const rkek = deriveRecoveryKek(seed);
    const rauth = deriveRecoveryAuthKeyPair(seed);
    const pqRauth = derivePqRecoveryAuthKeyPair(seed);
    seed.fill(0);
    try {
      const { challenge } = await api.authChallenge();
      const pub = b64(rauth.publicKey);
      const pqPub = b64(pqRauth.publicKey);
      const msg = signingBytes("recovery_auth", { challenge, recovery_auth_pubkey: pub });
      const { account } = await api.authRecovery({
        recovery_auth_pubkey: pub,
        pq_recovery_auth_pubkey: pqPub,
        challenge,
        signature: b64(signDetached(msg, rauth.secretKey)),
        pq_signature: b64(mldsa65Sign(msg, pqRauth.secretKey)),
      });
      const accountIdBytes = uuidToBytes(account.account_id);
      const slot =
        findSlot(account.bundle, "recovery") ?? syncFail("not_found", "no recovery slot");
      const amk = openRecoverySlot({
        recoveryKek: rkek,
        slot: wrappedKeyFromJson(slot.wrapped_amk),
        accountId: accountIdBytes,
      });
      const keyset = unwrapKeyset(amk, account.bundle, accountIdBytes);
      await this.enrollThisDevice(account, keyset);
      this.setUnlocked(new UnlockedKeys(account.account_id, amk, keyset));
      if (input.password !== undefined) await this.changePassword(input.password);
    } finally {
      rkek.fill(0);
      rauth.seed.fill(0);
      rauth.secretKey.fill(0);
      pqRauth.seed.fill(0);
      pqRauth.secretKey.fill(0);
    }
    await this.syncOnce();
  }

  /** Unlocks with the master password from the locally cached bundle (works offline). */
  async unlock(password: string): Promise<void> {
    const st = this.requireState();
    const slot = findSlot(st.bundle, "password") ?? syncFail("no_password_slot");
    const accountIdBytes = uuidToBytes(st.account_id);
    const amk = openPasswordSlot({
      password,
      slot: passwordSlotFromJson(slot),
      accountId: accountIdBytes,
    });
    await this.unlockWithAmk(amk);
  }

  /**
   * Unlocks with a raw AMK (e.g. restored from extension `storage.session` after a service
   * worker restart). Takes ownership of `amk` (it is wiped by `lock()`).
   */
  async unlockWithAmk(amk: Uint8Array): Promise<void> {
    const st = this.requireState();
    let keyset: AccountKeyset;
    try {
      keyset = unwrapKeyset(amk, st.bundle, uuidToBytes(st.account_id));
    } catch (err) {
      amk.fill(0);
      if (err instanceof LisoCryptoError && err.code === "unsupported") {
        await this.signOut();
        syncFail(
          "legacy_data_cleared",
          "This device held a legacy keyset from Liso 2.0, which has been cleared. Please sign in again on Liso 2.1.",
        );
      }
      throw err;
    }
    if (
      b64(keyset.identityPublicKey) !== st.identity_pubkey ||
      b64(keyset.pqIdentityPublicKey) !== st.pq_identity_pubkey
    ) {
      amk.fill(0);
      wipeAccountKeyset(keyset);
      throw new LisoCryptoError("auth_failed", "keyset does not match the account identity keys");
    }
    this.setUnlocked(new UnlockedKeys(st.account_id, amk, keyset));
    await this.rebuildIndex();
  }

  /** A copy of the AMK for memory-only session storage. Never persist it to disk. */
  exportAmk(): Uint8Array {
    return Uint8Array.from(this.requireKeys().amk);
  }

  private setUnlocked(keys: UnlockedKeys): void {
    if (this.keys && this.keys !== keys) this.keys.wipe();
    this.keys = keys;
    this.emit("unlocked", undefined);
  }

  /** Wipes the AMK, keyset, vault keys and the decrypted index; stops the socket. */
  lock(): void {
    this.stopRealtime();
    if (this.flushTimer) clearTimeout(this.flushTimer);
    this.flushTimer = null;
    this.keys?.wipe();
    this.keys = null;
    for (const k of this.keyrings.values()) k.wipe();
    this.keyrings.clear();
    this.index.clear();
    this.emit("locked", undefined);
  }

  /** Wipes all unlocked keys, vault keys, index, and both Ed25519 + ML-DSA-65 device keys. */
  dispose(): void {
    this.lock();
    this.apiClient?.dispose();
  }

  /** Alias for `dispose()`. */
  close(): void {
    this.dispose();
  }

  /** Locks and deletes every local trace of the account on this device. */
  async signOut(): Promise<void> {
    this.lock();
    await this.storage.clear();
    this.state = null;
    this.apiClient?.dispose();
  }

  /** Writes a new password slot (re-wraps the AMK) and pushes the bundle. */
  async changePassword(newPassword: string): Promise<void> {
    const keys = this.requireKeys();
    const st = this.requireState();
    const slot = createPasswordSlot({
      password: newPassword,
      amk: keys.amk,
      accountId: uuidToBytes(st.account_id),
      params: this.kdfParams(),
      ...(this.opts.kdf?.allowWeakForTesting ? { allowWeakForTesting: true } : {}),
    });
    let current = st;
    for (let attempt = 0; ; attempt++) {
      try {
        const info = await this.api.updateBundle({
          expected_version: current.bundle_version,
          bundle: withPasswordSlot(current.bundle, slot),
        });
        await this.saveState({
          ...current,
          bundle: info.bundle,
          bundle_version: info.bundle_version,
        });
        return;
      } catch (err) {
        if (attempt > 0 || !(err instanceof LisoApiError) || err.code !== "conflict") throw err;
        const info = await this.api.account();
        current = { ...current, bundle: info.bundle, bundle_version: info.bundle_version };
      }
    }
  }

  /**
   * Generates a new recovery phrase (24 words by default), re-wraps the AMK in a new recovery
   * slot, and hybrid-signs the recovery key rotation with BOTH new recovery auth keys.
   */
  async rotateRecoveryPhrase(input: { words?: 12 | 24 } = {}): Promise<{ recoveryPhrase: string }> {
    const keys = this.requireKeys();
    const st = this.requireState();
    const phrase = generateMnemonic(input.words ?? 24);
    const seed = mnemonicToSeed(phrase);
    const rkek = deriveRecoveryKek(seed);
    const rauth = deriveRecoveryAuthKeyPair(seed);
    const pqRauth = derivePqRecoveryAuthKeyPair(seed);
    seed.fill(0);
    try {
      const slot = createRecoverySlot({
        recoveryKek: rkek,
        amk: keys.amk,
        accountId: uuidToBytes(st.account_id),
      });
      const newPub = b64(rauth.publicKey);
      const newPqPub = b64(pqRauth.publicKey);
      let current = st;
      for (let attempt = 0; ; attempt++) {
        try {
          const { challenge } = await this.api.authChallenge();
          const msg = signingBytes("recovery_rotate", {
            challenge,
            account_id: current.account_id,
            new_recovery_auth_pubkey: newPub,
            new_pq_recovery_auth_pubkey: newPqPub,
          });
          const info = await this.api.updateBundle({
            expected_version: current.bundle_version,
            bundle: withRecoverySlot(current.bundle, slot),
            recovery_rotation: {
              new_recovery_auth_pubkey: newPub,
              new_pq_recovery_auth_pubkey: newPqPub,
              challenge,
              signature: b64(signDetached(msg, rauth.secretKey)),
              pq_signature: b64(mldsa65Sign(msg, pqRauth.secretKey)),
            },
          });
          await this.saveState({
            ...current,
            bundle: info.bundle,
            bundle_version: info.bundle_version,
            recovery_auth_pubkey: info.recovery_auth_pubkey,
            pq_recovery_auth_pubkey: info.pq_recovery_auth_pubkey,
          });
          return { recoveryPhrase: phrase };
        } catch (err) {
          if (attempt > 0 || !(err instanceof LisoApiError) || err.code !== "conflict") throw err;
          const info = await this.api.account();
          current = { ...current, bundle: info.bundle, bundle_version: info.bundle_version };
        }
      }
    } finally {
      rkek.fill(0);
      rauth.seed.fill(0);
      rauth.secretKey.fill(0);
      pqRauth.seed.fill(0);
      pqRauth.secretKey.fill(0);
    }
  }

  /**
   * Deletes the account on the server (hybrid-signed `account_delete` with BOTH identity keys)
   * and wipes all local data.
   */
  async deleteAccount(
    opts: { deleteOwnedSharedVaults?: boolean } = {},
  ): Promise<AccountDeleteResponse> {
    const keys = this.requireKeys();
    const st = this.requireState();
    const { challenge } = await this.api.authChallenge();
    const msg = signingBytes("account_delete", { challenge, account_id: st.account_id });
    const res = await this.api.deleteAccount({
      challenge,
      signature: b64(signDetached(msg, keys.keyset.identitySecretKey)),
      pq_signature: b64(mldsa65Sign(msg, keys.keyset.pqIdentitySecretKey)),
      ...(opts.deleteOwnedSharedVaults ? { delete_owned_shared_vaults: true } : {}),
    });
    await this.signOut();
    return res;
  }

  /** Signs `message` into a quantum-safe `LISO SIGNED MESSAGE` v2 armored block (SPEC §17.1). */
  signMessage(message: string): string {
    const keys = this.requireKeys();
    const st = this.requireState();
    return signArmoredTextV2(
      message,
      keys.keyset.identitySecretKey,
      keys.keyset.pqIdentitySecretKey,
      {
        signer: st.liso_id,
        publicKey: keys.keyset.identityPublicKey,
        pqPublicKey: keys.keyset.pqIdentityPublicKey,
      },
    );
  }

  /** Computes the order-independent Safety Number v2 (SPEC §9.1) with another account. */
  safetyNumber(other: { identity_pubkey: string; pq_identity_pubkey: string }): string {
    const st = this.requireState();
    return safetyNumberV2(
      unb64(st.identity_pubkey),
      unb64(st.pq_identity_pubkey),
      unb64(other.identity_pubkey),
      unb64(other.pq_identity_pubkey),
    );
  }

  /** Re-reads the account (bundle, keys) from the server and caches it. */
  async refreshAccount(): Promise<AccountInfo> {
    const st = this.requireState();
    const info = await this.api.account();
    if (
      info.identity_pubkey !== st.identity_pubkey ||
      info.pq_identity_pubkey !== st.pq_identity_pubkey ||
      info.pq_sharing_pubkey !== st.pq_sharing_pubkey
    ) {
      throw new LisoCryptoError("auth_failed", "server returned different identity keys");
    }
    verifyAccountKeyBinding(info);
    await this.saveState({
      ...st,
      bundle: info.bundle,
      bundle_version: info.bundle_version,
      recovery_auth_pubkey: info.recovery_auth_pubkey,
      pq_recovery_auth_pubkey: info.pq_recovery_auth_pubkey,
    });
    this.emit("accountUpdated", info);
    return info;
  }

  // ------------------------------------------------------------------------------- pairing

  /** NEW device role: opens a pairing session; show `qrText`, then `submitCode`, then `finishPairing`. */
  async startPairing(): Promise<NewDevicePairing> {
    if (this.state) syncFail("invalid_argument", "this storage already holds an account");
    return NewDevicePairing.start({
      api: this.api,
      platform: this.opts.platform ?? "extension",
      ...(this.opts.deviceName ? { deviceName: this.opts.deviceName } : {}),
      ...(this.opts.webSocket ? { webSocket: this.opts.webSocket } : {}),
    });
  }

  /** Waits for the approver's grant, enrolls this dual-seed device and syncs (leaves it unlocked). */
  async finishPairing(p: NewDevicePairing, input: { password?: string } = {}): Promise<void> {
    const g = await p.grant;
    const tmp = this.api;
    const keyset = g.keyset;
    let device: NewDevice;
    try {
      device = await this.newDevice(g.accountId, keyset);
    } catch (err) {
      g.amk.fill(0);
      wipeAccountKeyset(keyset);
      throw err;
    }
    try {
      const res = await tmp.enrollDevice(device.request);
      // Signs with the creation signer until saveState installs the stored key.
      tmp.setCredential({
        accountId: g.accountId,
        deviceId: device.deviceId,
        signer: device.signer,
      });
      tmp.setSession(res.session);
      const account = await tmp.account();
      if (
        account.identity_pubkey !== b64(keyset.identityPublicKey) ||
        account.pq_identity_pubkey !== b64(keyset.pqIdentityPublicKey) ||
        account.pq_sharing_pubkey !== b64(keyset.pqSharingPublicKey)
      ) {
        throw new LisoCryptoError("auth_failed", "grant keyset does not match the account");
      }
      verifyAccountKeyBinding(account);
      await this.saveState({
        v: 2,
        server_url: tmp.serverUrl,
        account_id: account.account_id,
        device_id: device.deviceId,
        ...device.keyFields,
        device_public_key: device.request.statement.device_pubkey,
        pq_device_public_key: device.request.statement.pq_device_pubkey,
        platform: device.request.statement.platform,
        liso_id: account.liso_id,
        identity_pubkey: account.identity_pubkey,
        pq_sharing_pubkey: account.pq_sharing_pubkey,
        pq_identity_pubkey: account.pq_identity_pubkey,
        recovery_auth_pubkey: account.recovery_auth_pubkey,
        pq_recovery_auth_pubkey: account.pq_recovery_auth_pubkey,
        key_binding_sig: account.key_binding_sig,
        pq_key_binding_sig: account.pq_key_binding_sig,
        bundle: account.bundle,
        bundle_version: account.bundle_version,
      });
      tmp.setSession(res.session);
      this.setUnlocked(new UnlockedKeys(account.account_id, g.amk, keyset));
    } catch (err) {
      g.amk.fill(0);
      wipeAccountKeyset(keyset);
      throw err;
    } finally {
      await this.releaseDevice(device);
    }
    if (input.password !== undefined) await this.changePassword(input.password);
    await this.syncOnce();
  }

  /** APPROVER role: connects to the pairing session in `qr` (requires an unlocked vault). */
  async approvePairing(qr: string): Promise<{
    session: ApproverPairing;
    /** Call after the user confirmed `session.peer` and re-authenticated. */
    approve: () => Promise<void>;
  }> {
    this.requireKeys();
    const session = await ApproverPairing.start({
      api: this.api,
      qr,
      ...(this.opts.webSocket ? { webSocket: this.opts.webSocket } : {}),
    });
    return {
      session,
      approve: async () => {
        const keys = this.requireKeys();
        const grant: Omit<PairingGrantPayload, "pairingId"> = {
          accountId: keys.accountId,
          amk: keys.amk,
          keyset: keys.keyset,
        };
        await session.approve(grant);
      },
    };
  }

  // ------------------------------------------------------------------------------- vaults

  vaultInfos(): Promise<VaultInfo[]> {
    return this.storage.listVaults().then((vs) =>
      vs.map((v) => ({
        vaultId: v.vault_id,
        kind: v.kind,
        role: v.role,
        currentEpoch: v.current_epoch,
        cursor: v.cursor,
        ownerAccountId: v.owner_account_id,
        keysLoaded: this.keyrings.get(v.vault_id)?.has(v.current_epoch) ?? false,
        unverifiedSigners: (v.signers ?? [])
          .filter((s) => s.unverified)
          .map((s) => s.identity_pubkey),
      })),
    );
  }

  async personalVaultId(): Promise<string | null> {
    return (await this.storage.listVaults()).find((v) => v.kind === "personal")?.vault_id ?? null;
  }

  /** Creates a vault (epoch-1 key sealed for this account) and writes its `vault_meta`. */
  async createVault(
    kind: VaultKind,
    meta: { name: string; description?: string },
  ): Promise<string> {
    const keys = this.requireKeys();
    const vaultId = uuidv7(this.now());
    const idBytes = uuidToBytes(vaultId);
    const vk = generateKey();
    const sealed =
      kind === "personal"
        ? sealPersonalVaultKey(keys.amk, idBytes, vk)
        : sealSharedVaultKey(keys.keyset.pqSharingPublicKey, idBytes, 1, vk, {
            signer: keys.keyset,
            recipientIdentityPublicKey: keys.keyset.identityPublicKey,
          });
    const detail = await this.api.createVault({
      vault_id: vaultId,
      kind,
      sealed_vault_keys: { "1": sealed },
    });
    const ring = new VaultKeyring(vaultId, kind);
    ring.setVaultKey(1, vk);
    vk.fill(0);
    this.keyrings.set(vaultId, ring);
    await this.storage.putVault({
      vault_id: vaultId,
      kind,
      role: detail.my_role,
      status: "active",
      owner_account_id: detail.owner_account_id,
      current_epoch: detail.current_epoch,
      sealed_keys: detail.my_sealed_vault_keys,
      cursor: 0,
      updated_at: detail.created_at,
    });
    this.emit("vaultsChanged", undefined);
    await this.put(vaultId, {
      type: "vault_meta",
      schema: 1,
      name: meta.name,
      icon: null,
      color: null,
      description: meta.description ?? "",
      updated_at: this.now(),
    });
    return vaultId;
  }

  private keyring(v: StoredVault): VaultKeyring {
    let ring = this.keyrings.get(v.vault_id);
    if (!ring) {
      ring = new VaultKeyring(v.vault_id, v.kind);
      this.keyrings.set(v.vault_id, ring);
    }
    if (this.keys) ring.load(this.keys, v.sealed_keys, this.signerKeys(v));
    return ring;
  }

  /** Hybrid identity keys trusted to sign this vault's shared key entries: own keys + pinned signers. */
  private signerKeys(v: StoredVault): SharedEntrySigner[] {
    const keys = this.requireKeys();
    const out: SharedEntrySigner[] = [
      {
        identityPublicKey: keys.keyset.identityPublicKey,
        pqIdentityPublicKey: keys.keyset.pqIdentityPublicKey,
      },
    ];
    for (const s of v.signers ?? []) {
      try {
        out.push({
          identityPublicKey: unb64(s.identity_pubkey),
          pqIdentityPublicKey: unb64(s.pq_identity_pubkey),
        });
      } catch {
        // ignore a corrupt entry
      }
    }
    return out;
  }

  /**
   * Loads a vault's epoch keys; for a shared vault whose entries were signed by a member not yet
   * trusted (an admin who rotated the key), pins the owner's, admins' and inviter's hybrid
   * identity keys (trust on first use, verified against their v2 key binding and hybrid Liso ID)
   * and tries again. Per Audit C6d (D3 default), unverified first-seen signers do not block:
   * they are flagged as `unverified` and surfaced via the `unverifiedSigner` event.
   */
  private async loadVaultKeys(v: StoredVault): Promise<StoredVault> {
    if (!this.keys) return v;
    const ring = this.keyring(v);
    const missing = Object.keys(v.sealed_keys).filter((e) => !ring.has(Number(e)));
    if (v.kind !== "shared" || !missing.length) return v;
    let members: MemberInfo[];
    try {
      members = (await this.api.members(v.vault_id)).members;
    } catch {
      return v;
    }
    const me = this.keys.accountId;
    const candidates = new Set<string>();
    if (v.owner_account_id) candidates.add(v.owner_account_id);
    for (const m of members) {
      if (m.role === "owner" || m.role === "admin") candidates.add(m.account_id);
      if (m.account_id === me && m.invited_by) candidates.add(m.invited_by);
    }
    candidates.delete(me);
    const byEdPub = new Map<string, StoredSigner>(
      (v.signers ?? []).map((s) => [s.identity_pubkey, s]),
    );
    const newlyAdded: StoredSigner[] = [];
    for (const id of candidates) {
      try {
        const p = await this.resolveIdentity(id);
        if (!byEdPub.has(p.identity_pubkey)) {
          const signer: StoredSigner = {
            account_id: id,
            identity_pubkey: p.identity_pubkey,
            pq_identity_pubkey: p.pq_identity_pubkey,
            unverified: true,
          };
          byEdPub.set(p.identity_pubkey, signer);
          newlyAdded.push(signer);
        }
      } catch {
        // unknown or changed key: never trusted
      }
    }
    const next: StoredVault = { ...v, signers: [...byEdPub.values()] };
    if (newlyAdded.length) {
      await this.storage.putVault(next);
      for (const s of newlyAdded) {
        this.emit("unverifiedSigner", {
          vaultId: v.vault_id,
          accountId: s.account_id ?? "",
          identityPubkey: s.identity_pubkey,
          pqIdentityPubkey: s.pq_identity_pubkey,
        });
      }
    }
    this.keyring(next);
    return next;
  }

  /**
   * Queries the server's identity directory (`GET /v1/accounts/lookup`), verifies BOTH
   * `key_binding_sig` (`key_binding`) and `pq_key_binding_sig` (`key_binding_pq`) plus the
   * hybrid Liso ID, and pins all three public keys (`identity_pubkey`, `pq_identity_pubkey`,
   * `pq_sharing_pubkey`). Fails with `auth_failed` if the server swaps or alters a pinned key.
   */
  async lookupIdentity(
    query: { liso_id: string } | { account_id: string },
  ): Promise<PinnedIdentity> {
    // SPEC §15.6: typed Liso IDs may carry dashes, spaces and lowercase; the wire form has none.
    const wireLisoId =
      "liso_id" in query ? query.liso_id.replace(/[\s-]/g, "").toUpperCase() : null;
    const r = await this.api.accountLookup(wireLisoId !== null ? { liso_id: wireLisoId } : query);
    if ("account_id" in query && r.account_id !== query.account_id) {
      throw new LisoCryptoError("auth_failed", "lookup returned another account");
    }
    if (wireLisoId !== null && r.liso_id !== wireLisoId) {
      throw new LisoCryptoError("auth_failed", "lookup returned another Liso ID");
    }
    verifyAccountKeyBinding(r);
    const pinned =
      (await this.storage.getMeta<Record<string, PinnedIdentity>>(IDENTITIES_KEY)) ?? {};
    const known = pinned[r.account_id];
    if (known) {
      if (
        known.identity_pubkey !== r.identity_pubkey ||
        known.pq_identity_pubkey !== r.pq_identity_pubkey ||
        known.pq_sharing_pubkey !== r.pq_sharing_pubkey ||
        known.liso_id !== r.liso_id
      ) {
        throw new LisoCryptoError(
          "auth_failed",
          `server altered pinned identity keys for ${r.account_id}`,
        );
      }
      return known;
    }
    const id: PinnedIdentity = {
      account_id: r.account_id,
      liso_id: r.liso_id,
      identity_pubkey: r.identity_pubkey,
      pq_identity_pubkey: r.pq_identity_pubkey,
      pq_sharing_pubkey: r.pq_sharing_pubkey,
    };
    await this.storage.setMeta(IDENTITIES_KEY, { ...pinned, [r.account_id]: id });
    return id;
  }

  /**
   * Another account's hybrid public keys, pinned on first use (meta `identities`). Verifies the
   * v2 cross-signed key binding and hybrid Liso ID on lookup; refuses any mismatch with expected
   * or previously pinned keys.
   */
  async resolveIdentity(
    accountId: string,
    expect?: { identityPubkey?: string; pqIdentityPubkey?: string },
  ): Promise<PinnedIdentity> {
    const pinned =
      (await this.storage.getMeta<Record<string, PinnedIdentity>>(IDENTITIES_KEY)) ?? {};
    const known = pinned[accountId];
    if (known) {
      if (expect?.identityPubkey && expect.identityPubkey !== known.identity_pubkey)
        throw new LisoCryptoError("auth_failed", `identity key of ${accountId} changed`);
      if (expect?.pqIdentityPubkey && expect.pqIdentityPubkey !== known.pq_identity_pubkey)
        throw new LisoCryptoError("auth_failed", `PQ identity key of ${accountId} changed`);
      return known;
    }
    const id = await this.lookupIdentity({ account_id: accountId });
    if (expect?.identityPubkey && expect.identityPubkey !== id.identity_pubkey)
      throw new LisoCryptoError("auth_failed", `identity key of ${accountId} does not match`);
    if (expect?.pqIdentityPubkey && expect.pqIdentityPubkey !== id.pq_identity_pubkey)
      throw new LisoCryptoError("auth_failed", `PQ identity key of ${accountId} does not match`);
    return id;
  }

  /**
   * Syncs the vault list with the server: new or changed vaults are fetched (sealed keys),
   * vaults this account left or lost are deleted locally.
   */
  async refreshVaults(): Promise<void> {
    const { vaults } = await this.api.vaults();
    const local = new Map((await this.storage.listVaults()).map((v) => [v.vault_id, v]));
    let changed = false;
    const active = new Set<string>();
    for (const s of vaults) {
      if (s.status !== "active") continue;
      active.add(s.vault_id);
      const cur = local.get(s.vault_id);
      if (cur && cur.role === s.role && cur.updated_at >= s.updated_at) continue;
      const d = await this.api.vault(s.vault_id);
      const next: StoredVault = {
        vault_id: d.vault_id,
        kind: d.kind,
        role: d.my_role,
        status: "active",
        owner_account_id: d.owner_account_id,
        current_epoch: d.current_epoch,
        sealed_keys: d.my_sealed_vault_keys,
        cursor: cur?.cursor ?? 0,
        updated_at: Math.max(s.updated_at, cur?.updated_at ?? 0),
        ...(cur?.signers ? { signers: cur.signers } : {}),
      };
      const pendingSigner = this.pendingSigners.get(d.vault_id);
      if (pendingSigner) {
        const existing = next.signers ?? [];
        if (!existing.some((x) => x.identity_pubkey === pendingSigner.identity_pubkey)) {
          next.signers = [...existing, pendingSigner];
        }
        this.pendingSigners.delete(d.vault_id);
      }
      await this.storage.putVault(next);
      await this.loadVaultKeys(next);
      changed = true;
    }
    for (const id of local.keys()) {
      if (active.has(id) || this.moved) continue;
      await this.storage.deleteVault(id);
      this.keyrings.get(id)?.wipe();
      this.keyrings.delete(id);
      this.index.dropVault(id);
      changed = true;
    }
    if (changed) this.emit("vaultsChanged", undefined);
  }

  /** Re-fetches one vault's detail (new epoch keys after rotation). */
  private async refreshVault(vaultId: string): Promise<StoredVault | undefined> {
    const cur = await this.storage.getVault(vaultId);
    const d = await this.api.vault(vaultId);
    const next: StoredVault = {
      vault_id: d.vault_id,
      kind: d.kind,
      role: d.my_role,
      status: "active",
      owner_account_id: d.owner_account_id,
      current_epoch: d.current_epoch,
      sealed_keys: d.my_sealed_vault_keys,
      cursor: cur?.cursor ?? 0,
      updated_at: cur?.updated_at ?? 0,
      ...(cur?.signers ? { signers: cur.signers } : {}),
    };
    await this.storage.putVault(next);
    return this.loadVaultKeys(next);
  }

  /** Pending invites addressed to this account. */
  async listInvites(): Promise<VaultInvite[]> {
    return (await this.api.invites()).invites;
  }

  /**
   * Verifies an invite's hybrid signatures (`invite_sig` + `pq_invite_sig`) with the inviter's
   * identity keys (which the user must have checked through Safety Number v2) and accepts it.
   */
  async acceptInvite(
    invite: VaultInvite,
    inviterIdentityPubkey: string,
    inviterPqIdentityPubkey?: string,
  ): Promise<void> {
    const keys = this.requireKeys();
    if (invite.invitee_account_id !== keys.accountId)
      throw new LisoCryptoError("auth_failed", "invite is for another account");
    let inviterPqKeyB64 = inviterPqIdentityPubkey;
    if (!inviterPqKeyB64) {
      const resolved = await this.resolveIdentity(invite.inviter_account_id, {
        identityPubkey: inviterIdentityPubkey,
      });
      inviterPqKeyB64 = resolved.pq_identity_pubkey;
    } else {
      await this.resolveIdentity(invite.inviter_account_id, {
        identityPubkey: inviterIdentityPubkey,
        pqIdentityPubkey: inviterPqKeyB64,
      }).catch((err) => {
        if (err instanceof LisoCryptoError) throw err;
      });
    }
    const inviterKey = unb64(inviterIdentityPubkey);
    const inviterPqKey = unb64(inviterPqKeyB64);
    const msg = signingBytes("vault_invite", {
      vault_id: invite.vault_id,
      inviter_account_id: invite.inviter_account_id,
      invitee_account_id: invite.invitee_account_id,
      role: invite.role,
      sealed_vault_keys: invite.sealed_vault_keys,
      created_at: invite.created_at,
    });
    const edOk = verifyDetached(unb64(invite.invite_sig), msg, inviterKey);
    const pqOk = mldsa65Verify(unb64(invite.pq_invite_sig), msg, inviterPqKey);
    if (!edOk || !pqOk)
      throw new LisoCryptoError("auth_failed", "invite signature does not verify");
    // Every sealed key must be hybrid-signed by the inviter and open for this account (SPEC §15.5).
    const idBytes = uuidToBytes(invite.vault_id);
    const signerObj: SharedEntrySigner = {
      identityPublicKey: inviterKey,
      pqIdentityPublicKey: inviterPqKey,
    };
    for (const [epoch, entry] of Object.entries(invite.sealed_vault_keys)) {
      openSharedVaultKey(keys.keyset, idBytes, Number(epoch), entry, [signerObj]).fill(0);
    }
    await this.api.acceptInvite(invite.vault_id);
    const storedSigner: StoredSigner = {
      account_id: invite.inviter_account_id,
      identity_pubkey: inviterIdentityPubkey,
      pq_identity_pubkey: inviterPqKeyB64,
      unverified: false,
    };
    const cur = await this.storage.getVault(invite.vault_id);
    if (cur) {
      const rest = (cur.signers ?? []).filter((s) => s.identity_pubkey !== inviterIdentityPubkey);
      await this.storage.putVault({ ...cur, signers: [...rest, storedSigner] });
    } else {
      // Not listed yet: remember the signer for when the vault arrives.
      this.pendingSigners.set(invite.vault_id, storedSigner);
    }
    await this.refreshVaults();
    await this.pull(invite.vault_id);
  }

  private readonly pendingSigners = new Map<string, StoredSigner>();

  /** Opens every epoch key of a shared vault this device holds (raw vault keys; wipe them). */
  private openAllSharedKeys(v: StoredVault): Map<number, Uint8Array> {
    const keys = this.requireKeys();
    const idBytes = uuidToBytes(v.vault_id);
    const out = new Map<number, Uint8Array>();
    for (const [epoch, s] of Object.entries(v.sealed_keys)) {
      try {
        out.set(
          Number(epoch),
          openSharedVaultKey(keys.keyset, idBytes, Number(epoch), s, this.signerKeys(v)),
        );
      } catch {
        // an epoch this device cannot open is not re-shared
      }
    }
    return out;
  }

  /**
   * Invites another account to a shared vault: seals and hybrid-signs every epoch key this device
   * holds to the invitee's X-Wing sharing key (SPEC §15.5). The invitee's keys are verified
   * against its v2 key binding and hybrid Liso ID, then pinned.
   */
  async inviteMember(vaultId: string, inviteeAccountId: string, role: VaultRole): Promise<void> {
    const keys = this.requireKeys();
    const v = (await this.storage.getVault(vaultId)) ?? syncFail("unknown_vault");
    if (v.kind !== "shared") syncFail("invalid_argument", "only shared vaults take members");
    const invitee = await this.resolveIdentity(inviteeAccountId);
    const pk = unb64(invitee.pq_sharing_pubkey);
    const recipientIdentityPublicKey = unb64(invitee.identity_pubkey);
    const idBytes = uuidToBytes(vaultId);
    const sealed: Record<string, string> = {};
    const all = this.openAllSharedKeys(v);
    for (const [epoch, vk] of all) {
      sealed[String(epoch)] = sealSharedVaultKey(pk, idBytes, epoch, vk, {
        signer: keys.keyset,
        recipientIdentityPublicKey,
      });
      vk.fill(0);
    }
    if (!sealed[String(v.current_epoch)])
      syncFail("no_vault_key", `${vaultId} epoch ${v.current_epoch}`);
    const created_at = this.now();
    const statement = {
      vault_id: vaultId,
      inviter_account_id: keys.accountId,
      invitee_account_id: inviteeAccountId,
      role,
      sealed_vault_keys: sealed,
      created_at,
    };
    const msg = signingBytes("vault_invite", statement);
    await this.api.invite(vaultId, {
      invitee_account_id: inviteeAccountId,
      role,
      sealed_vault_keys: sealed,
      created_at,
      invite_sig: b64(signDetached(msg, keys.keyset.identitySecretKey)),
      pq_invite_sig: b64(mldsa65Sign(msg, keys.keyset.pqIdentitySecretKey)),
    });
  }

  /**
   * Removes a member and rotates the vault key: a new epoch key sealed and hybrid-signed for every
   * remaining active member (SPEC §8.3, §15.5), then old records are re-encrypted under it. The
   * removed member may still hold plaintext it saw before.
   */
  removeMember(vaultId: string, accountId: string): Promise<VaultMembersResponse> {
    return this.rotate(vaultId, accountId);
  }

  /** Rotates a shared vault's key without removing anyone (owner/admin). */
  rotateVaultKey(vaultId: string): Promise<VaultMembersResponse> {
    return this.rotate(vaultId);
  }

  private async rotate(vaultId: string, remove?: string): Promise<VaultMembersResponse> {
    const keys = this.requireKeys();
    const v = (await this.storage.getVault(vaultId)) ?? syncFail("unknown_vault", vaultId);
    if (v.kind !== "shared") syncFail("invalid_argument", "only shared vaults rotate keys");
    const members = await this.api.members(vaultId);
    const newEpoch = members.current_epoch + 1;
    const idBytes = uuidToBytes(vaultId);
    const vk = generateKey();
    let res: VaultMembersResponse;
    try {
      const sealed: Record<string, string> = {};
      for (const m of members.members) {
        if (m.status !== "active" || m.account_id === remove) continue;
        let pqSharing: Uint8Array;
        let identity: Uint8Array;
        if (m.account_id === keys.accountId) {
          pqSharing = keys.keyset.pqSharingPublicKey;
          identity = keys.keyset.identityPublicKey;
        } else {
          const p = await this.resolveIdentity(m.account_id);
          pqSharing = unb64(p.pq_sharing_pubkey);
          identity = unb64(p.identity_pubkey);
        }
        sealed[m.account_id] = sealSharedVaultKey(pqSharing, idBytes, newEpoch, vk, {
          signer: keys.keyset,
          recipientIdentityPublicKey: identity,
        });
      }
      const rotation = { new_epoch: newEpoch, sealed_vault_keys: sealed };
      res = remove
        ? await this.api.removeMember(vaultId, remove, { rotation })
        : await this.api.rotateVault(vaultId, { rotation });
    } finally {
      vk.fill(0);
    }
    await this.refreshVault(vaultId);
    await this.reencryptOldEpochs(vaultId);
    return res;
  }

  /**
   * Re-encrypts live records still under an older key epoch with the current one (queued as
   * ordinary writes and flushed). Returns how many were queued.
   */
  async reencryptOldEpochs(vaultId: string): Promise<number> {
    this.requireKeys();
    const v = (await this.storage.getVault(vaultId)) ?? syncFail("unknown_vault", vaultId);
    if (!WRITE_ROLES.includes(v.role)) return 0;
    let n = 0;
    for (const r of await this.storage.listRecords(vaultId)) {
      if (r.deleted_at !== null || r.ciphertext === null || r.key_epoch >= v.current_epoch)
        continue;
      if (await this.storage.getPending(vaultId, r.record_id)) continue;
      const cur = this.index.get(vaultId, r.record_id);
      if (!cur?.payload) continue;
      await this.put(vaultId, cur.payload, r.record_id);
      n++;
    }
    if (n) await this.flush();
    return n;
  }

  // ------------------------------------------------------------------------------- files

  /**
   * File manifests of a vault, newest first. By default every file whatever its folder; with
   * `allFolders: false`, only the files directly in `folderId` (null or absent = the vault root).
   * A file whose folder no longer exists counts as being at the root.
   */
  listFiles(
    vaultId: string,
    opts: { folderId?: string | null; allFolders?: boolean } = {},
  ): FileManifestRecord[] {
    let files = this.index
      .list(vaultId)
      .map((r) => r.payload)
      .filter((p): p is FileManifestRecord => p?.type === "file_manifest");
    if (opts.allFolders === false) {
      const want = opts.folderId ?? null;
      files = files.filter((m) => this.fileFolder(vaultId, m) === want);
    }
    return files.sort(
      (a, b) =>
        b.created_at - a.created_at || (a.file_id < b.file_id ? 1 : a.file_id > b.file_id ? -1 : 0),
    );
  }

  /** The folder a file is shown in: its `folder_id` if that folder exists, else null (root). */
  fileFolder(vaultId: string, m: FileManifestRecord): string | null {
    return manifestFolder(m, (id) => this.hasFolder(vaultId, id));
  }

  private hasFolder(vaultId: string, folderId: string): boolean {
    return this.index.get(vaultId, folderId)?.payload?.type === "folder";
  }

  private checkFolder(vaultId: string, folderId: string | null | undefined): void {
    if (folderId != null && !this.hasFolder(vaultId, folderId))
      syncFail("not_found", `no folder ${folderId} in vault ${vaultId}`);
  }

  private checkName(name: string): void {
    try {
      checkFileName(name);
    } catch (e) {
      syncFail("invalid_argument", (e as Error).message);
    }
  }

  /** Renames a file. Only the manifest changes; the encrypted contents and file_id stay. */
  async renameFile(vaultId: string, fileId: string, name: string): Promise<FileManifestRecord> {
    this.checkName(name);
    const next = updateManifest(this.manifest(vaultId, fileId), { name });
    await this.put(vaultId, next, fileId);
    return next;
  }

  /** Moves a file into `folderId`, a folder of the same vault (null = the vault root). */
  async moveFile(
    vaultId: string,
    fileId: string,
    folderId: string | null,
  ): Promise<FileManifestRecord> {
    this.checkFolder(vaultId, folderId);
    const next = updateManifest(this.manifest(vaultId, fileId), { folderId });
    await this.put(vaultId, next, fileId);
    return next;
  }

  private manifest(vaultId: string, fileId: string): FileManifestRecord {
    const p = this.index.get(vaultId, fileId)?.payload;
    if (p?.type !== "file_manifest") return syncFail("not_found", `no file manifest ${fileId}`);
    return p;
  }

  /**
   * Encrypts `bytes` (LISO2F, 64 KiB chunks), uploads them as 8 MiB multipart parts and writes
   * the `file_manifest` record, whose mutation commits the upload (PLAN §6.6, SPEC §15.8).
   */
  async uploadFile(
    vaultId: string,
    bytes: Uint8Array,
    opts: {
      name: string;
      mime?: string;
      chunkSize?: number;
      /** A folder of this vault; null or absent = the vault root. */
      folderId?: string | null;
      onProgress?: (sent: number, total: number) => void;
    },
  ): Promise<FileManifestRecord> {
    this.requireKeys();
    this.checkName(opts.name);
    this.checkFolder(vaultId, opts.folderId);
    const v = (await this.storage.getVault(vaultId)) ?? syncFail("unknown_vault", vaultId);
    if (!WRITE_ROLES.includes(v.role)) syncFail("read_only", `role ${v.role}`);
    const ring = this.keyring(v);
    const fileId = uuidv7(this.now());
    const { encrypted, manifest } = sealFile({
      ring,
      epoch: v.current_epoch,
      fileId,
      plaintext: bytes,
      name: opts.name,
      mime: opts.mime ?? "application/octet-stream",
      ...(opts.chunkSize ? { chunkSize: opts.chunkSize } : {}),
      folderId: opts.folderId ?? null,
      now: this.now(),
    });
    await this.guard(() =>
      this.api.createFile(vaultId, { file_id: fileId, size: encrypted.length }),
    );
    let sent = 0;
    for (let part = 1; sent < encrypted.length; part++) {
      const end = Math.min(sent + FILE_PART_BYTES, encrypted.length);
      const chunk = encrypted.subarray(sent, end);
      await this.guard(() => this.api.uploadFilePart(vaultId, fileId, part, chunk));
      sent = end;
      opts.onProgress?.(sent, encrypted.length);
    }
    await this.guard(() => this.api.completeFile(vaultId, fileId));
    await this.put(vaultId, manifest, fileId, { fileIds: [fileId] });
    return manifest;
  }

  /** Downloads and decrypts a whole file; checks its file id and SHA-256. */
  async downloadFile(vaultId: string, fileId: string): Promise<Uint8Array> {
    this.requireKeys();
    const m = this.manifest(vaultId, fileId);
    const v = (await this.storage.getVault(vaultId)) ?? syncFail("unknown_vault", vaultId);
    const enc = await this.guard(() => this.api.downloadFile(vaultId, fileId));
    return openFile(this.keyring(v), m, enc);
  }

  /** Decrypts plaintext bytes `[start, start + length)` with HTTP range requests. */
  async downloadFileRange(
    vaultId: string,
    fileId: string,
    start: number,
    length: number,
  ): Promise<Uint8Array> {
    this.requireKeys();
    const m = this.manifest(vaultId, fileId);
    if (start < 0 || length < 0 || start + length > m.size)
      syncFail("invalid_argument", "range outside the file");
    if (length === 0) return new Uint8Array(0);
    const v = (await this.storage.getVault(vaultId)) ?? syncFail("unknown_vault", vaultId);
    const r = encryptedRange(m, start, length);
    const header = await this.guard(() =>
      this.api.downloadFile(vaultId, fileId, [0, FILE_HEADER_BYTES - 1]),
    );
    const body = await this.guard(() =>
      this.api.downloadFile(vaultId, fileId, [r.encStart, r.encEnd - 1]),
    );
    return openFileRange(this.keyring(v), m, header, body, start, length);
  }

  /** Deletes a file's manifest (and the server object; the server also drops orphans itself). */
  async deleteFile(vaultId: string, fileId: string): Promise<void> {
    await this.delete(vaultId, fileId);
    await this.flush().catch(() => 0);
    await this.api.deleteFile(vaultId, fileId).catch(() => undefined);
  }

  // ------------------------------------------------------------------------------- records (read)

  get(vaultId: string, recordId: string): IndexedRecord | undefined {
    return this.index.get(vaultId, recordId);
  }

  list(vaultId?: string): IndexedRecord[] {
    return this.index.list(vaultId);
  }

  items(opts: { vaultId?: string; includeTrashed?: boolean } = {}) {
    return this.index.items(opts);
  }

  search(query: string, opts: SearchOptions = {}): SearchHit[] {
    return this.index.search(query, opts);
  }

  private decryptStored(
    ring: VaultKeyring,
    r: {
      record_id: string;
      record_type: string;
      key_epoch: number;
      rev: number;
      ciphertext: string | null;
    },
  ): Pick<IndexedRecord, "payload" | "error" | "raw"> {
    if (!r.ciphertext) return { payload: null, error: "deleted" };
    try {
      return {
        payload: ring.decrypt(r.ciphertext, r.record_id, r.record_type, r.key_epoch, r.rev),
      };
    } catch (err) {
      if (err instanceof RecordCodecError) {
        return {
          payload: null,
          error: err.code,
          ...(err.raw !== undefined ? { raw: err.raw } : {}),
        };
      }
      if (err instanceof LisoCryptoError) return { payload: null, error: err.code };
      if (err instanceof LisoSyncError) return { payload: null, error: err.code };
      return { payload: null, error: String(err) };
    }
  }

  /** Recomputes one index entry from storage (pending write wins over the server copy). */
  private async reindex(vaultId: string, recordId: string): Promise<void> {
    if (!this.keys) return;
    const v = await this.storage.getVault(vaultId);
    if (!v) return;
    const ring = this.keyring(v);
    const p = await this.storage.getPending(vaultId, recordId);
    const r = await this.storage.getRecord(vaultId, recordId);
    if (p) {
      if (p.ciphertext === null) {
        this.index.delete(vaultId, recordId);
        return;
      }
      const d = this.decryptStored(ring, {
        record_id: recordId,
        record_type: p.record_type,
        key_epoch: p.key_epoch,
        rev: p.expected_rev + 1,
        ciphertext: p.ciphertext,
      });
      this.index.set({
        vaultId,
        recordId,
        recordType: p.record_type,
        rev: p.expected_rev,
        pending: true,
        ...d,
      });
      return;
    }
    if (!r || r.deleted_at !== null || r.ciphertext === null) {
      this.index.delete(vaultId, recordId);
      return;
    }
    this.index.set({
      vaultId,
      recordId,
      recordType: r.record_type,
      rev: r.rev,
      pending: false,
      ...this.decryptStored(ring, r),
    });
  }

  private async rebuildIndex(): Promise<void> {
    this.index.clear();
    for (const v of await this.storage.listVaults()) {
      const ring = this.keyring(v);
      const pend = new Map(
        (await this.storage.listPending(v.vault_id)).map((p) => [p.record_id, p]),
      );
      for (const r of await this.storage.listRecords(v.vault_id)) {
        if (pend.has(r.record_id)) continue;
        if (r.deleted_at !== null || r.ciphertext === null) continue;
        this.index.set({
          vaultId: v.vault_id,
          recordId: r.record_id,
          recordType: r.record_type,
          rev: r.rev,
          pending: false,
          ...this.decryptStored(ring, r),
        });
      }
      for (const p of pend.values()) {
        if (p.ciphertext === null) continue;
        const d = this.decryptStored(ring, {
          record_id: p.record_id,
          record_type: p.record_type,
          key_epoch: p.key_epoch,
          rev: p.expected_rev + 1,
          ciphertext: p.ciphertext,
        });
        this.index.set({
          vaultId: v.vault_id,
          recordId: p.record_id,
          recordType: p.record_type,
          rev: p.expected_rev,
          pending: true,
          ...d,
        });
      }
    }
  }

  // ------------------------------------------------------------------------------- records (write)

  /**
   * Local-first write: encrypts `payload`, queues an idempotent mutation, updates the index and
   * schedules a flush. Returns the record id. `installed_pack` payloads need `recordId`.
   */
  async put(
    vaultId: string,
    payload: RecordPayload,
    recordId?: string,
    opts: { fileIds?: string[] } = {},
  ): Promise<string> {
    this.requireKeys();
    const rid =
      recordId ?? recordIdOf(payload) ?? syncFail("invalid_argument", "recordId required");
    const v = (await this.storage.getVault(vaultId)) ?? syncFail("unknown_vault", vaultId);
    if (!WRITE_ROLES.includes(v.role)) syncFail("read_only", `role ${v.role}`);
    const existing = this.index.get(vaultId, rid);
    if (existing?.error && existing.error !== "deleted") syncFail("read_only", existing.error);
    const ring = this.keyring(v);
    const write = await this.nextWrite(v, rid, payload.type);
    write.ciphertext = ring.encrypt(payload, rid, write.key_epoch, write.expected_rev + 1);
    if (opts.fileIds?.length)
      write.file_ids = [...new Set([...(write.file_ids ?? []), ...opts.fileIds])];
    await this.storage.putPending(write);
    this.index.set({
      vaultId,
      recordId: rid,
      recordType: payload.type,
      rev: write.expected_rev,
      payload: JSON.parse(JSON.stringify(payload)) as RecordPayload,
      pending: true,
    });
    this.emit("change", { vaultId, recordIds: [rid], source: "local" });
    this.scheduleFlush();
    return rid;
  }

  /** Local-first delete (a tombstone mutation). */
  async delete(vaultId: string, recordId: string): Promise<void> {
    this.requireKeys();
    const v = (await this.storage.getVault(vaultId)) ?? syncFail("unknown_vault", vaultId);
    if (!WRITE_ROLES.includes(v.role)) syncFail("read_only", `role ${v.role}`);
    const p = await this.storage.getPending(vaultId, recordId);
    const r = await this.storage.getRecord(vaultId, recordId);
    if (p && p.expected_rev === 0 && p.attempts === 0) {
      await this.storage.deletePending(vaultId, recordId);
    } else {
      if (!p && (!r || r.deleted_at !== null)) syncFail("not_found", recordId);
      const type = p?.record_type ?? r?.record_type ?? "item";
      const write = await this.nextWrite(v, recordId, type);
      write.ciphertext = null;
      await this.storage.putPending(write);
      this.scheduleFlush();
    }
    this.index.delete(vaultId, recordId);
    this.emit("change", { vaultId, recordIds: [recordId], source: "local" });
  }

  private async nextWrite(v: StoredVault, rid: string, recordType: string): Promise<PendingWrite> {
    const now = this.now();
    const p = await this.storage.getPending(v.vault_id, rid);
    if (p) {
      const next: PendingWrite = {
        ...p,
        record_type: recordType,
        mutation_id: uuidv7(now),
        key_epoch: v.current_epoch,
        superseded:
          p.attempts > 0
            ? [...p.superseded, { mutation_id: p.mutation_id, ciphertext: p.ciphertext }]
            : p.superseded,
        attempts: 0,
        updated_at: now,
      };
      delete next.blocked;
      return next;
    }
    const r = await this.storage.getRecord(v.vault_id, rid);
    return {
      vault_id: v.vault_id,
      record_id: rid,
      record_type: recordType,
      mutation_id: uuidv7(now),
      expected_rev: r?.rev ?? 0,
      key_epoch: v.current_epoch,
      ciphertext: null,
      base: r && r.deleted_at === null && r.ciphertext ? r : null,
      superseded: [],
      attempts: 0,
      created_at: now,
      updated_at: now,
    };
  }

  // ------------------------------------------------------------------------------- sync

  private scheduleFlush(): void {
    const ms = this.opts.flushDebounceMs ?? 250;
    if (ms < 0 || !this.state) return;
    if (this.flushTimer) clearTimeout(this.flushTimer);
    this.flushTimer = setTimeout(() => {
      this.flushTimer = null;
      this.flush().catch((err) => this.emit("syncError", err));
    }, ms);
  }

  /** Number of local writes not yet confirmed. */
  async pendingCount(): Promise<number> {
    return (await this.storage.listPending()).length;
  }

  /**
   * Sends pending writes. Conflicts are merged (needs the vault unlocked; otherwise they wait),
   * stale epochs re-encrypted, permanent rejections parked. Returns how many were confirmed.
   */
  flush(): Promise<number> {
    return this.syncMutex.run(() => this.flushInner());
  }

  private async flushInner(): Promise<number> {
    if (!this.state) return 0;
    let confirmed = 0;
    for (let round = 0; round < 8; round++) {
      const all = (await this.storage.listPending()).filter((p) => !p.blocked);
      const byVault = new Map<string, PendingWrite[]>();
      for (const p of all) {
        // Writes that need re-encryption (epoch / conflict) only progress while unlocked.
        byVault.set(p.vault_id, [...(byVault.get(p.vault_id) ?? []), p]);
      }
      if (!byVault.size) break;
      let progress = false;
      for (const [vaultId, writes] of byVault) {
        for (let i = 0; i < writes.length; i += LIMITS.maxMutationsPerBatch) {
          const batch = writes.slice(i, i + LIMITS.maxMutationsPerBatch);
          for (const w of batch) {
            w.attempts++;
            await this.storage.putPending(w);
          }
          const res = await this.guard(() =>
            this.api.mutate(vaultId, {
              mutations: batch.map((w) => ({
                mutation_id: w.mutation_id,
                record_id: w.record_id,
                record_type: w.record_type,
                expected_rev: w.expected_rev,
                key_epoch: w.key_epoch,
                ...(w.ciphertext === null
                  ? { delete: true as const }
                  : { ciphertext: w.ciphertext }),
                ...(w.file_ids?.length && w.ciphertext !== null ? { file_ids: w.file_ids } : {}),
              })),
            }),
          );
          for (const result of res.results) {
            const w = batch.find((x) => x.mutation_id === result.mutation_id);
            if (!w) continue;
            const outcome = await this.handleResult(vaultId, w, result);
            if (outcome === "confirmed") confirmed++;
            if (outcome !== "stuck") progress = true;
          }
        }
      }
      if (!progress) break;
    }
    return confirmed;
  }

  private async handleResult(
    vaultId: string,
    w: PendingWrite,
    result: MutationResult,
  ): Promise<"confirmed" | "retry" | "stuck" | "parked"> {
    const cur = await this.storage.getPending(vaultId, w.record_id);
    if (result.status === "applied" && result.record) {
      const stored: StoredRecord = { ...result.record, vault_id: vaultId };
      if (cur && cur.mutation_id === w.mutation_id) {
        await this.storage.confirmPending(vaultId, w.record_id, stored);
        await this.reindex(vaultId, w.record_id);
        return "confirmed";
      }
      // Edited while in flight: keep the newer write; it rebases through `superseded`.
      await this.storeRemote(vaultId, [stored]);
      if (!cur) await this.reindex(vaultId, w.record_id);
      return cur ? "retry" : "confirmed";
    }
    if (!cur || cur.mutation_id !== w.mutation_id) return "retry";
    if (result.status === "conflict") {
      return (await this.resolveConflict(vaultId, cur, result.record)) ? "retry" : "stuck";
    }
    const code = result.error ?? "rejected";
    if (code === "stale_key_epoch") {
      const v = await this.refreshVault(vaultId);
      if (!v || !this.keys) return "stuck";
      const ok = await this.reencrypt(v, cur, cur.expected_rev, cur.base);
      await this.reindex(vaultId, cur.record_id);
      return ok ? "retry" : "stuck";
    }
    if (code === "device_revoked") {
      await this.handleRevoked();
      return "stuck";
    }
    await this.storage.putPending({ ...cur, blocked: code });
    this.emit("writeRejected", { vaultId, recordId: cur.record_id, code });
    return "parked";
  }

  /** Re-encrypts a pending write's content for a new base rev / current epoch. */
  private async reencrypt(
    v: StoredVault,
    p: PendingWrite,
    expectedRev: number,
    base: StoredRecord | null,
    payloadOverride?: RecordPayload | null,
  ): Promise<boolean> {
    const ring = this.keyring(v);
    let payload: RecordPayload | null = null;
    if (payloadOverride !== undefined) payload = payloadOverride;
    else if (p.ciphertext !== null) {
      const d = this.decryptStored(ring, {
        record_id: p.record_id,
        record_type: p.record_type,
        key_epoch: p.key_epoch,
        rev: p.expected_rev + 1,
        ciphertext: p.ciphertext,
      });
      if (!d.payload) return false;
      payload = d.payload;
    }
    if (!ring.has(v.current_epoch)) return false;
    const next: PendingWrite = {
      ...p,
      mutation_id: uuidv7(this.now()),
      expected_rev: expectedRev,
      key_epoch: v.current_epoch,
      base,
      superseded: [],
      attempts: 0,
      updated_at: this.now(),
      ciphertext: payload
        ? ring.encrypt(payload, p.record_id, v.current_epoch, expectedRev + 1)
        : null,
    };
    await this.storage.putPending(next);
    return true;
  }

  /** 3-way merge after a `rev_conflict` (RECORDS.md §4). False when it cannot run now. */
  private async resolveConflict(
    vaultId: string,
    p: PendingWrite,
    server: VaultRecord | null,
  ): Promise<boolean> {
    if (!this.keys) return false;
    const v = await this.storage.getVault(vaultId);
    if (!v) return false;
    const ring = this.keyring(v);
    const remote: StoredRecord | null = server ? { ...server, vault_id: vaultId } : null;
    if (remote) await this.storeRemote(vaultId, [remote]);
    const remoteRev = remote?.rev ?? 0;
    const remoteLive = !!remote && remote.deleted_at === null && remote.ciphertext !== null;

    // Our own earlier attempt was applied (response lost, then edited again): just rebase.
    if (
      remote &&
      remote.updated_by_device === this.state?.device_id &&
      p.superseded.some((s) => s.ciphertext === remote.ciphertext)
    ) {
      const ok = await this.reencrypt(v, p, remoteRev, remoteLive ? remote : null);
      await this.reindex(vaultId, p.record_id);
      return ok;
    }

    if (p.ciphertext === null) {
      // Local delete.
      if (!remoteLive) {
        if (remote) await this.storage.confirmPending(vaultId, p.record_id, remote);
        else await this.storage.deletePending(vaultId, p.record_id);
        await this.reindex(vaultId, p.record_id);
        return true;
      }
      // Edited elsewhere: keep the edit (never lose data), drop our delete.
      await this.storage.confirmPending(vaultId, p.record_id, remote);
      await this.reindex(vaultId, p.record_id);
      this.emit("conflict", {
        vaultId,
        recordId: p.record_id,
        kind: "delete_vs_edit",
        conflicts: [],
      });
      this.emit("change", { vaultId, recordIds: [p.record_id], source: "merge" });
      return true;
    }

    const local = this.decryptStored(ring, {
      record_id: p.record_id,
      record_type: p.record_type,
      key_epoch: p.key_epoch,
      rev: p.expected_rev + 1,
      ciphertext: p.ciphertext,
    });
    if (!local.payload) {
      await this.storage.putPending({ ...p, blocked: local.error ?? "undecryptable" });
      return false;
    }
    if (!remoteLive) {
      // Deleted (or missing) on the server, edited here: resurrect with our version.
      const ok = await this.reencrypt(v, p, remoteRev, null, local.payload);
      this.emit("conflict", { vaultId, recordId: p.record_id, kind: "resurrected", conflicts: [] });
      return ok;
    }
    const rem = this.decryptStored(ring, remote);
    if (!rem.payload) {
      await this.storage.putPending({ ...p, blocked: rem.error ?? "undecryptable" });
      this.emit("writeRejected", {
        vaultId,
        recordId: p.record_id,
        code: rem.error ?? "undecryptable",
      });
      return false;
    }
    let base: RecordPayload | null = null;
    if (p.base?.ciphertext) base = this.decryptStored(ring, p.base).payload;
    let merged: RecordPayload;
    let conflicts: RecordConflict[];
    try {
      const m = mergeRecord(base, local.payload, rem.payload);
      merged = m.record;
      conflicts = m.conflicts;
    } catch (err) {
      await this.storage.putPending({ ...p, blocked: "merge_failed" });
      this.emit("syncError", err);
      return false;
    }
    if (hasUpdatedAt(merged)) merged.updated_at = Math.max(merged.updated_at, this.now());
    const ok = await this.reencrypt(v, p, remoteRev, remote, merged);
    await this.reindex(vaultId, p.record_id);
    this.emit("conflict", { vaultId, recordId: p.record_id, kind: "merged", conflicts });
    this.emit("change", { vaultId, recordIds: [p.record_id], source: "merge" });
    return ok;
  }

  /** Stores confirmed server records without moving the vault cursor. */
  private async storeRemote(vaultId: string, records: StoredRecord[]): Promise<void> {
    const v = await this.storage.getVault(vaultId);
    if (!v) return;
    const fresh: StoredRecord[] = [];
    for (const r of records) {
      const cur = await this.storage.getRecord(vaultId, r.record_id);
      if (!cur || cur.rev < r.rev) fresh.push(r);
    }
    if (fresh.length) await this.storage.commitRemote(v, fresh);
  }

  /** Applies a page of server records; advances the cursor to `cursor`. */
  private async applyRemote(
    vaultId: string,
    records: VaultRecord[],
    cursor: number,
  ): Promise<void> {
    const v = await this.storage.getVault(vaultId);
    if (!v) return;
    const fresh: StoredRecord[] = [];
    for (const rec of records) {
      const cur = await this.storage.getRecord(vaultId, rec.record_id);
      if (cur && cur.rev > rec.rev) {
        this.emit("regression", { vaultId, recordId: rec.record_id, known: cur.rev, got: rec.rev });
        continue;
      }
      if (cur && cur.rev === rec.rev) continue;
      fresh.push({ ...rec, vault_id: vaultId });
    }
    if (cursor < v.cursor) this.emit("regression", { vaultId, known: v.cursor, got: cursor });
    await this.storage.commitRemote({ ...v, cursor: Math.max(v.cursor, cursor) }, fresh);
    if (!fresh.length) return;
    for (const r of fresh) await this.reindex(vaultId, r.record_id);
    this.emit("change", { vaultId, recordIds: fresh.map((r) => r.record_id), source: "remote" });
  }

  /** Catches one vault (or all) up with `GET /changes?since=`. */
  pull(vaultId?: string): Promise<void> {
    return this.syncMutex.run(async () => {
      const ids = vaultId ? [vaultId] : (await this.storage.listVaults()).map((v) => v.vault_id);
      for (const id of ids) await this.pullInner(id);
    });
  }

  private async pullInner(vaultId: string): Promise<void> {
    for (let page = 0; page < 10_000; page++) {
      const v = await this.storage.getVault(vaultId);
      if (!v) return;
      const res = await this.guard(() => this.api.changes(vaultId, v.cursor));
      if (res.current_epoch > v.current_epoch) await this.refreshVault(vaultId);
      await this.applyRemote(vaultId, res.records, res.next_since);
      if (!res.has_more) return;
    }
  }

  /**
   * Best-effort catch-up for alarm-driven contexts (MV3 alarms, popup open): refresh vaults,
   * pull every vault, flush pending writes. Works while locked (ciphertext only; conflicts wait).
   */
  async syncOnce(): Promise<{ pending: number }> {
    if (!this.state) return { pending: 0 };
    // The account moved: the old server is frozen or gone; nothing more to sync with it.
    if (this.moved || (await this.checkMovedPref())) return { pending: await this.pendingCount() };
    await this.guard(() => this.refreshVaults());
    await this.pull();
    await this.flush();
    await this.checkMovedPref();
    return { pending: await this.pendingCount() };
  }

  /** Opens the account socket (vault_changed, membership, revocation) with auto-reconnect. */
  startRealtime(): void {
    const st = this.requireState();
    if (this.socket || this.moved) return;
    const s = new AccountSocket({
      api: this.api,
      accountId: st.account_id,
      deviceId: st.device_id,
      ...(this.opts.webSocket ? { webSocket: this.opts.webSocket } : {}),
    });
    this.socket = s;
    s.on("open", () => {
      this.emit("realtime", { connected: true });
      this.syncOnce().catch((err) => this.emit("syncError", err));
    });
    s.on("close", () => this.emit("realtime", { connected: false }));
    s.on("event", (e) => {
      this.onAccountEvent(e).catch((err) => this.emit("syncError", err));
    });
    s.on("revoked", () => {
      void this.handleRevoked();
    });
    s.on("accountDeleted", () => {
      void this.handleAccountDeleted();
    });
    s.start();
  }

  stopRealtime(): void {
    this.socket?.stop();
    this.socket = null;
  }

  private async onAccountEvent(e: AccountEvent): Promise<void> {
    switch (e.type) {
      case "vault_changed": {
        const v = await this.storage.getVault(e.vault_id);
        if (!v) {
          await this.refreshVaults();
          await this.pull(e.vault_id);
          return;
        }
        if (e.seq <= v.cursor) return;
        const minSeq = Math.min(...e.records.map((r) => r.seq));
        if (e.pull || !e.records.length || minSeq > v.cursor + 1) {
          await this.pull(e.vault_id);
          return;
        }
        await this.syncMutex.run(() => this.applyRemote(e.vault_id, e.records, e.seq));
        return;
      }
      case "membership_changed": {
        const relevant: MembershipChange[] = [
          "created",
          "joined",
          "removed",
          "left",
          "deleted",
          "key_rotated",
          "role_changed",
        ];
        if (!relevant.includes(e.change)) return;
        await this.refreshVaults();
        if (e.change === "key_rotated") await this.refreshVault(e.vault_id).catch(() => undefined);
        if (await this.storage.getVault(e.vault_id)) await this.pull(e.vault_id);
        return;
      }
      case "account_updated":
        if (e.fields.includes("bundle") || e.fields.includes("recovery"))
          await this.refreshAccount();
        return;
      case "invite":
        this.emit("invite", e.invite);
        return;
      case "device_revoked":
        if (e.device_id === this.state?.device_id) await this.handleRevoked();
        return;
    }
  }

  /**
   * Runs an API call; a `device_revoked` answer wipes local data (unless the account moved),
   * an `account_moved` answer records the verified notice.
   */
  private async guard<T>(fn: () => Promise<T>): Promise<T> {
    try {
      return await fn();
    } catch (err) {
      if (err instanceof LisoApiError && err.code === "device_revoked") await this.handleRevoked();
      else await this.acceptMovedError(err);
      throw err;
    }
  }

  private revokedHandled = false;

  /** PLAN §6.5: a revoked device wipes its local data, unless its account moved. */
  private async handleRevoked(): Promise<void> {
    if (this.revokedHandled) return;
    if (await this.movedHolds()) return;
    this.revokedHandled = true;
    await this.signOut();
    this.emit("revoked", undefined);
  }

  /** The account was deleted on this server: wipe, unless it moved (the old copy was removed). */
  private async handleAccountDeleted(): Promise<void> {
    if (await this.movedHolds()) return;
    await this.signOut();
  }

  // ------------------------------------------------------------------------------- moved account

  /** The move this device knows about and has not followed yet. */
  get movedNotice(): Readonly<MovedNotice> | null {
    return this.moved;
  }

  /**
   * The known move: the remembered notice, else the `account.moved` pref of the synced settings
   * record (unlocked only). Null when there is none or it names the current server.
   */
  async knownMovedNotice(): Promise<MovedNotice | null> {
    if (this.moved) return this.moved;
    await this.checkMovedPref();
    return this.moved;
  }

  private async rememberMoved(n: MovedNotice): Promise<MovedNotice | null> {
    const st = this.state;
    if (!st || sameServer(n.to_server, st.server_url)) return null;
    const cur = this.moved;
    // A richer notice (vault map, dropped vaults) for the same server is kept.
    if (cur && sameServer(cur.to_server, n.to_server)) return cur;
    this.moved = n;
    await this.storage.setMeta(MOVED_NOTICE_META, n);
    this.stopRealtime();
    this.emit("moved", n);
    return n;
  }

  /** Reads `account.moved` from the personal vault's settings record. True when one is known. */
  private async checkMovedPref(): Promise<boolean> {
    if (this.moved) return true;
    if (!this.keys || !this.state) return false;
    const accountId = this.state.account_id;
    const personal = (await this.storage.listVaults()).find(
      (v) => v.kind === "personal" && (v.owner_account_id ?? accountId) === accountId,
    );
    if (!personal) return false;
    const rec = this.index.get(personal.vault_id, SINGLETON_RECORD_IDS.settings);
    const p = rec?.payload;
    if (p?.type !== "settings") return false;
    const n = parseMovedNotice((p.prefs as Record<string, unknown>)[MOVED_PREF_KEY]);
    return n ? (await this.rememberMoved(n)) !== null : false;
  }

  /**
   * Reads a server's `account_moved` refusal: the notice is remembered only when both identity
   * signatures over it verify. Returns the notice, or null.
   */
  async acceptMovedError(err: unknown): Promise<MovedNotice | null> {
    const raw = serverNoticeFromError(err);
    const st = this.state;
    if (!raw || !st) return null;
    if (!verifyServerMovedNotice(raw, st)) return null;
    return this.rememberMoved({ to_server: raw.to_server, moved_at: raw.moved_at });
  }

  /** Asks the current server for a signed moved notice (verified before it is trusted). */
  async fetchServerMovedNotice(): Promise<MovedNotice | null> {
    const st = this.state;
    if (!st) return null;
    try {
      const { moved } = await this.api.accountMovedGet();
      if (!moved || !verifyServerMovedNotice(moved, st)) return null;
      return this.rememberMoved({ to_server: moved.to_server, moved_at: moved.moved_at });
    } catch (err) {
      return this.acceptMovedError(err);
    }
  }

  /** True when a move is known or the server proves one; used before any wipe. */
  private async movedHolds(): Promise<boolean> {
    if (await this.knownMovedNotice()) return true;
    return (await this.fetchServerMovedNotice().catch(() => null)) !== null;
  }

  /** This device's signer from its saved keys (seed or `DeviceKeyStore`). */
  private async thisDeviceSigner(st: AccountState): Promise<DeviceSigner> {
    if (st.device_key !== undefined) {
      const store = this.opts.deviceKeyStore;
      if (!store || store.kind !== st.device_key) {
        syncFail("device_key_unavailable", `no device key store "${st.device_key}"`);
      }
      return store.load(this.storage, st.device_id);
    }
    const kp = deviceKeyPairFromSeed(
      unb64(st.device_seed ?? syncFail("device_key_unavailable", "no device seed")),
    );
    try {
      return seedDeviceSigner(kp);
    } finally {
      wipeDeviceKeyPair(kp);
    }
  }

  /**
   * Switches this device to the server its account moved to: enrolls it there with the same
   * device id and keys (identity keys sign `device_enroll`, device keys `device_possession`),
   * points the account at the new server, drops the local replica and cursors, pulls everything
   * again and re-applies edits the old server never acknowledged. Needs the vault unlocked.
   */
  async followMove(notice?: MovedNotice): Promise<void> {
    const n =
      notice ?? (await this.knownMovedNotice()) ?? syncFail("not_found", "no move to follow");
    const keys = this.requireKeys();
    const st = this.requireState();
    if (sameServer(n.to_server, st.server_url))
      syncFail("invalid_argument", "already on this server");
    const map = n.vault_map ?? {};
    const dropped = new Set(n.dropped ?? []);
    // Unsent local edits, decrypted in memory only.
    const late: [string, RecordPayload][] = [];
    for (const w of await this.storage.listPending()) {
      if (dropped.has(w.vault_id) || w.ciphertext === null) continue;
      const p = this.index.get(w.vault_id, w.record_id)?.payload;
      if (p && p.type !== "settings" && p.type !== "file_manifest") {
        late.push([map[w.vault_id] ?? w.vault_id, JSON.parse(JSON.stringify(p)) as RecordPayload]);
      }
    }

    const target = this.newApi(n.to_server);
    let info: AccountInfo;
    let signer: DeviceSigner | null = await this.thisDeviceSigner(st);
    try {
      target.setCredential({ accountId: st.account_id, deviceId: st.device_id, signer });
      signer = null; // owned by the client now
      try {
        await target.accessToken();
      } catch (err) {
        const status = (err as { status?: number }).status ?? 0;
        if (status !== 401 && status !== 403 && status !== 404) throw err;
        const enrollSigner = await this.thisDeviceSigner(st);
        try {
          const statement: DeviceStatement = {
            account_id: st.account_id,
            device_id: st.device_id,
            device_pubkey: st.device_public_key,
            pq_device_pubkey: st.pq_device_public_key,
            platform: st.platform,
            created_at: this.now(),
            ...(this.opts.deviceName ? { name: this.opts.deviceName } : {}),
          };
          const enrollMsg = signingBytes("device_enroll", statement);
          const possession = await enrollSigner.sign(signingBytes("device_possession", statement));
          const res = await target.enrollDevice({
            statement,
            identity_signature: b64(signDetached(enrollMsg, keys.keyset.identitySecretKey)),
            pq_identity_signature: b64(mldsa65Sign(enrollMsg, keys.keyset.pqIdentitySecretKey)),
            device_signature: b64(possession.signature),
            pq_device_signature: b64(possession.pqSignature),
          });
          target.setSession(res.session);
        } finally {
          enrollSigner.dispose();
        }
      }
      info = await target.account();
      if (
        info.account_id !== st.account_id ||
        info.identity_pubkey !== st.identity_pubkey ||
        info.pq_identity_pubkey !== st.pq_identity_pubkey ||
        info.pq_sharing_pubkey !== st.pq_sharing_pubkey
      ) {
        throw new LisoCryptoError("auth_failed", "the new server holds different identity keys");
      }
      verifyAccountKeyBinding(info);

      // Switch: forget the old replica (records, pending writes, cursors, vault keys).
      this.stopRealtime();
      if (this.flushTimer) clearTimeout(this.flushTimer);
      this.flushTimer = null;
      await this.syncMutex.run(async () => {
        for (const v of await this.storage.listVaults()) await this.storage.deleteVault(v.vault_id);
        for (const k of this.keyrings.values()) k.wipe();
        this.keyrings.clear();
        this.index.clear();
        this.moved = null;
        await this.storage.deleteMeta(MOVED_NOTICE_META);
        await this.saveState({
          ...st,
          server_url: target.serverUrl,
          liso_id: info.liso_id,
          recovery_auth_pubkey: info.recovery_auth_pubkey,
          pq_recovery_auth_pubkey: info.pq_recovery_auth_pubkey,
          key_binding_sig: info.key_binding_sig,
          pq_key_binding_sig: info.pq_key_binding_sig,
          bundle: info.bundle,
          bundle_version: info.bundle_version,
        });
      });
    } finally {
      signer?.dispose();
      target.dispose();
    }
    this.revokedHandled = false;
    this.emit("vaultsChanged", undefined);
    this.emit("accountUpdated", info);
    await this.syncOnce();
    for (const [vaultId, p] of late) {
      if (!(await this.storage.getVault(vaultId))) continue;
      const rid = recordIdOf(p);
      if (!rid) continue;
      const cur = this.index.get(vaultId, rid)?.payload;
      if (cur && JSON.stringify(cur) === JSON.stringify(p)) continue;
      await this.put(vaultId, p, rid).catch(() => undefined);
    }
  }

  /** Singleton record ids (`vault_meta`, `settings`, `generator_history`). */
  static readonly SINGLETONS = SINGLETON_RECORD_IDS;
}
