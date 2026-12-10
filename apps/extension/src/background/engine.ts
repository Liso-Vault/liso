// SPDX-License-Identifier: AGPL-3.0-only
/**
 * The background engine: owns the one `LisoVault` (encrypted cache in IndexedDB, keys in RAM and
 * `storage.session` only), realtime policy, auto-lock, clipboard and every decision about what a
 * content script may receive. Runs in the Chrome service worker or the Firefox event page, and in
 * Node for tests (with fake-browser, fake-indexeddb and a real sync server).
 */
import type { GeneratorSettings, ItemRecord, PasskeyValue, SettingsRecord } from "@liso/contracts";
import {
  createPasskeySlot,
  openPasskeySlot,
  openPasswordSlot,
  parsePasskeySlot,
  randomBytes,
  uuidToBytes,
} from "@liso/crypto-ts";
import {
  b64,
  browserDeviceDetails,
  buildItemFromTemplate,
  type FetchLike,
  findSlot,
  generateFromSettings,
  IndexedDbStorage,
  type ItemEntry,
  LisoVault,
  type NewDevicePairing,
  type PackRegistry,
  passwordSlotFromJson,
  planCredentialSave,
  publishDeviceDetails,
  sameServer,
  saveLogin,
  totp,
  unb64,
  WebCryptoDeviceKeyStore,
  type WebSocketFactory,
} from "@liso/sync-ts";
import { browser } from "wxt/browser";
import { CLIPBOARD_ALARM, ClipboardService, type ClipboardWriter } from "../lib/clipboard.ts";
import {
  checkDesktopBridgeAvailable,
  type NativeMessagingRuntime,
  requestDesktopUnlock,
} from "../lib/desktop-bridge.ts";
import { giftCodesBuildEnabled } from "../lib/features.ts";
import { decideFill, TOP_FRAME_ONLY_SLOTS } from "../lib/fill-policy.ts";
import { formatGiftCode, giftErrorCode, isGiftPlan, normalizeGiftCode } from "../lib/gift-code.ts";
import {
  cardValues,
  type FillValues,
  type ItemSummary,
  identityValues,
  kindOf,
  loginValues,
  rolesOf,
  summarize,
  totpOf,
} from "../lib/items.ts";
import { matchSite } from "../lib/matching.ts";
import type {
  ContentMatches,
  ContentRequest,
  CopyWhat,
  FillResult,
  GiftPreviewData,
  GiftRedeemData,
  ItemDetail,
  PairStatus,
  PasskeyCandidate,
  PasskeyCreateResponse,
  PasskeyGetResponse,
  PasskeyListResponse,
  PendingSaveView,
  SaveBarAction,
  StatusData,
  SubmittedFormKind,
  TabFillResult,
  TabMessage,
} from "../lib/messages.ts";
import { bundledPacks } from "../lib/packs.ts";
import {
  CLOCK_SKEW_MS,
  ENROLL_TTL_MS,
  type EnrollBeginData,
  isLisoVaultHost,
  LISOVAULT_ORIGIN_PATTERN,
  LISOVAULT_RP_ID,
  type PasskeyAttachment,
  type PasskeyListData,
  passwordFresh,
  rpIdCandidates,
  rpIdForServer,
  type UnlockBeginData,
} from "../lib/passkeys.ts";
import {
  isValidPin,
  PIN_BACKOFF_MS,
  PIN_MAX_ATTEMPTS,
  PinKeyStore,
  type PinStatusData,
  unwrapAmkWithPin,
  wrapAmkWithPin,
} from "../lib/pin.ts";
import {
  AUTOLOCK_ALARM,
  CATCHUP_ALARM,
  KeepAlive,
  shouldCatchUp,
  wantSocket,
} from "../lib/realtime.ts";
import { decideSave, effectivePassword } from "../lib/save-decision.ts";
import { isExpired, lockDeadline, SessionKeyStore } from "../lib/session.ts";
import {
  LISO_CLOUD_URL,
  loadSettings,
  normalizeServerInput,
  type Settings,
  saveSettings,
} from "../lib/settings.ts";
import { parsePage } from "../lib/url.ts";
import {
  COSE_ALG_ES256,
  createPasskeyCredential,
  isRpIdValidForPage,
  rpIdMatches,
  signPasskeyAssertion,
} from "../lib/webauthn.ts";
import { type MetaStore, PasskeyStore } from "./passkeys.ts";

export interface Sender {
  url?: string | undefined;
  frameId?: number | undefined;
  tab?: { id?: number | undefined; url?: string | undefined } | undefined;
}

export interface EngineDeps {
  clipboard: ClipboardWriter;
  /** Defaults to IndexedDB (`liso-vault`). */
  openVault?: (serverUrl: string | undefined) => Promise<LisoVault>;
  fetch?: FetchLike;
  webSocket?: WebSocketFactory;
  now?: () => number;
  /** Chrome only: keep the worker alive while realtime is wanted. */
  keepAlive?: boolean;
  /** Argon2id parameters for password slots this device writes. */
  kdf?: { memKib?: number; iterations?: number };
  clientVersion?: string;
  packs?: PackRegistry;
  /** Device-local passkey slots (SPEC §4.6). Defaults to IndexedDB (`liso-passkeys`). */
  passkeyStore?: MetaStore;
  /** `GET /cloud/v1/entitlements` (tests pass a fake). Defaults to the vault's API client. */
  cloudPlan?: (vault: LisoVault) => Promise<{ premium?: unknown }>;
  /** Other `/cloud/v1` calls (gift codes; tests pass a fake). Defaults to the vault's API client. */
  cloudRequest?: CloudRequest;
  /** Injectable native messaging runtime for Desktop biometric unlock bridge. */
  nativeMessaging?: NativeMessagingRuntime | null;
}

export interface CloudRequestOpts {
  auth: boolean;
  body?: unknown;
  query?: Record<string, string>;
}

export type CloudRequest = (
  vault: LisoVault,
  method: "GET" | "POST",
  path: string,
  opts: CloudRequestOpts,
) => Promise<unknown>;

export class EngineError extends Error {
  constructor(readonly code: string) {
    super(code);
    this.name = "EngineError";
  }
}

const PENDING_SAVE_KEY = "liso.pendingSave";
/** Last Premium state the server reported, per account (storage.local), for offline use. */
const CLOUD_PLAN_KEY = "liso.cloudPlan";
/** `GET /cloud/v1/gifts/availability?surface=extension`, cached (storage.local) for 6 hours. */
const GIFT_AVAILABILITY_KEY = "liso.giftAvailability";
const GIFT_AVAILABILITY_TTL_MS = 6 * 60 * 60_000;
const PENDING_SAVE_TTL_MS = 3 * 60_000;
/** Step one of a two-step sign-in, per tab (storage.session, memory-only). */
const STEP_USER_KEY = "liso.stepUser";
const STEP_USER_TTL_MS = 5 * 60_000;
/** A passkey enrolment started with the master password (storage.session, memory-only). */
const PASSKEY_ENROLL_KEY = "liso.passkeyEnroll";
const GEN_HISTORY_KEY = "liso.gen.history";
const GEN_HISTORY_MAX = 10;

interface PendingEnroll {
  v: 1;
  ticket: string;
  accountId: string;
  rpId: string;
  prfSalt: string;
  at: number;
}

/** base64url → bytes, or a `bad_request` error. */
function decodeB64(text: string): Uint8Array {
  try {
    return unb64(text);
  } catch {
    throw new EngineError("bad_request");
  }
}

/**
 * A login the user submitted, waiting for the save bar (storage.session only: memory, never
 * written to disk; dropped after PENDING_SAVE_TTL_MS and on lock).
 */
interface PendingSave {
  tabId: number;
  /** The page the login was typed on (the sender URL the browser reported): saved against it. */
  pageUrl: string;
  site: string;
  host: string;
  username: string;
  password: string;
  kind: SubmittedFormKind;
  /** "locked": submitted while locked; new vs update is decided after unlock. */
  mode: "save" | "update" | "locked";
  title: string;
  at: number;
  /** The user pressed Unlock on the bar: save as soon as the vault unlocks. */
  awaitingUnlock?: boolean;
  /** Locked change-password submit without a username: finds the item to update after unlock. */
  currentPassword?: string;
}

interface StepUser {
  site: string;
  username: string;
  at: number;
}

const DEFAULT_GENERATOR: GeneratorSettings = {
  mode: "password",
  length: 20,
  uppercase: true,
  lowercase: true,
  digits: true,
  symbols: true,
  avoid_ambiguous: false,
  words: 5,
  separator: "-",
};

/** The account and this device hold X-Wing sharing and ML-DSA-65 identity/device keys. */
function hasPostQuantumKeys(v: LisoVault): boolean {
  const a = v.account;
  return !!(a?.pq_sharing_pubkey && a.pq_identity_pubkey && a.pq_device_public_key);
}

/** The move the popup offers to follow (no secrets: the target server and who moved it). */
function movedView(v: LisoVault): NonNullable<StatusData["moved"]> | null {
  const n = v.isEnrolled ? v.movedNotice : null;
  if (!n) return null;
  return {
    toServer: n.to_server,
    cloud: sameServer(n.to_server, LISO_CLOUD_URL),
    ...(n.from_device ? { fromDevice: n.from_device } : {}),
  };
}

export class BackgroundEngine {
  private vault: LisoVault | null = null;
  private readonly sessions = new SessionKeyStore();
  private readonly pins = new PinKeyStore();
  private readonly passkeys: PasskeyStore;
  readonly clipboard: ClipboardService;
  readonly packs: PackRegistry;
  private readonly keepAlive: KeepAlive;
  private readonly now: () => number;
  private settings: Settings | null = null;
  private lastActivity = 0;
  /** This unlock already reported the extension's browser and OS (reset on lock). */
  private detailsPublished = false;
  private lastSyncAt = 0;
  private syncing = false;
  private pairing: NewDevicePairing | null = null;
  private pairStatus: PairStatus = { state: "idle" };
  private ready: Promise<void> | null = null;
  private desktopAvailCache: { value: boolean; at: number } | null = null;
  /**
   * Liso Cloud Premium (2FA codes). null = unknown, which allows codes: nobody gets locked out
   * of a login because the plan couldn't be checked. Servers without `/cloud/v1/entitlements`
   * (self-hosted) are never gated. A client-side gate in open-source code can be patched out;
   * the owner accepts that (as with Bitwarden's clients).
   */
  private premium: boolean | null = null;

  constructor(private readonly deps: EngineDeps) {
    this.now = deps.now ?? Date.now;
    this.clipboard = new ClipboardService(deps.clipboard, { now: this.now });
    this.packs = deps.packs ?? bundledPacks();
    this.passkeys = new PasskeyStore(
      deps.passkeyStore ?? new IndexedDbStorage({ name: "liso-passkeys" }),
    );
    this.keepAlive = new KeepAlive(
      () => browser.runtime.getPlatformInfo(),
      deps.keepAlive ?? false,
    );
  }

  // ------------------------------------------------------------------------------- lifecycle

  /** Opens the vault and resumes an unexpired session (idempotent). */
  init(): Promise<void> {
    this.ready ??= this.doInit();
    return this.ready;
  }

  private async doInit(): Promise<void> {
    await this.sessions.restrict();
    this.settings = await loadSettings();
    this.vault = await this.open(undefined);
    await browser.alarms.create(CATCHUP_ALARM, { periodInMinutes: 1 });
    if (!this.vault.isEnrolled) {
      await this.sessions.clear();
      await this.wipePasskeys();
      return;
    }
    const blob = await this.sessions.load();
    if (!blob || blob.accountId !== this.vault.accountId) {
      await this.sessions.clear();
      return;
    }
    if (isExpired(blob, this.now(), this.settings.autoLockMinutes)) {
      await this.lock();
      return;
    }
    try {
      await this.vault.unlockWithAmk(SessionKeyStore.amkOf(blob));
      this.lastActivity = blob.lastActivity;
      await this.scheduleAutoLock(blob.lastActivity);
      this.applyRealtime();
      void this.refreshPlan();
    } catch {
      await this.lock();
    }
  }

  private async open(serverUrl: string | undefined): Promise<LisoVault> {
    const v = this.deps.openVault
      ? await this.deps.openVault(serverUrl)
      : await LisoVault.open({
          storage: new IndexedDbStorage({ name: "liso-vault" }),
          // Audit E1b: non-extractable WebCrypto device keys where supported.
          deviceKeyStore: new WebCryptoDeviceKeyStore(),
          ...(serverUrl ? { serverUrl } : {}),
          ...(this.deps.fetch ? { fetch: this.deps.fetch } : {}),
          ...(this.deps.webSocket ? { webSocket: this.deps.webSocket } : {}),
          ...(this.deps.kdf ? { kdf: this.deps.kdf } : {}),
          platform: "extension",
          deviceName: "Browser extension",
          clientVersion: this.deps.clientVersion ?? "2.2.0",
        });
    this.wire(v);
    return v;
  }

  private wire(v: LisoVault): void {
    v.on("change", (e) => {
      if (e.source !== "local") this.broadcast({ type: "bg.changed" });
    });
    v.on("realtime", () => this.broadcast({ type: "bg.changed" }));
    v.on("moved", () => {
      this.keepAlive.set(this.pairing !== null);
      this.broadcast({ type: "bg.changed" });
    });
    v.on("revoked", () => {
      this.premium = null;
      void this.sessions.clear();
      void this.wipePasskeys();
      this.broadcast({ type: "bg.changed" });
    });
    v.on("locked", () => {
      this.keepAlive.set(this.pairing !== null);
      // Tell open popups so they drop revealed secrets and stop TOTP polling.
      this.broadcast({ type: "bg.changed" });
    });
  }

  private broadcast(msg: { type: "bg.changed" }): void {
    try {
      browser.runtime.sendMessage(msg)?.catch?.(() => undefined);
    } catch {}
  }

  get current(): LisoVault {
    return (
      this.vault ??
      (() => {
        throw new EngineError("not_ready");
      })()
    );
  }

  private requireUnlocked(): LisoVault {
    const v = this.current;
    if (!v.isUnlocked) throw new EngineError("locked");
    return v;
  }

  private async prefs(): Promise<Settings> {
    this.settings ??= await loadSettings();
    return this.settings;
  }

  // ------------------------------------------------------------------------------- status / activity

  private hasPasswordSlot(v: LisoVault): boolean {
    const st = v.account;
    return st ? findSlot(st.bundle, "password") !== null : false;
  }

  async status(): Promise<StatusData> {
    const v = this.current;
    return {
      enrolled: v.isEnrolled,
      unlocked: v.isUnlocked,
      lisoId: v.lisoId,
      serverUrl: v.account?.server_url ?? null,
      realtime: v.realtimeConnected,
      pending: v.isEnrolled ? await v.pendingCount() : 0,
      lastSyncAt: this.lastSyncAt,
      pairing: this.pairing !== null,
      totpCodes: this.codesAllowed(),
      postQuantum: hasPostQuantumKeys(v),
      hasPassword: v.isEnrolled ? this.hasPasswordSlot(v) : true,
      moved: movedView(v),
    };
  }

  /** Records user activity: extends auto-lock and (re)opens the socket. */
  async activity(): Promise<void> {
    const v = this.current;
    if (!v.isUnlocked) return;
    this.lastActivity = this.now();
    const blob = await this.sessions.touch(this.lastActivity);
    if (blob) await this.scheduleAutoLock(blob.lastActivity);
    this.applyRealtime();
  }

  /** Opens or closes the socket (and the Chrome keepalive) per `wantSocket`. */
  applyRealtime(): void {
    const v = this.vault;
    if (!v) return;
    const want = wantSocket({
      enrolled: v.isEnrolled,
      unlocked: v.isUnlocked,
      lastActivity: this.lastActivity,
      now: this.now(),
    });
    if (want) v.startRealtime();
    else v.stopRealtime();
    this.keepAlive.set(want || this.pairing !== null);
    if (v.isUnlocked && v.isEnrolled && !this.detailsPublished) {
      this.detailsPublished = true;
      void this.publishDetails(v);
    }
  }

  /**
   * Reports the browser, OS, extension version, language and time zone to the account's other
   * devices (end-to-end encrypted in the personal vault; written only when something changed).
   */
  private async publishDetails(v: LisoVault): Promise<void> {
    try {
      const nav = globalThis.navigator;
      let version: string | undefined;
      try {
        version = browser.runtime.getManifest().version;
      } catch {
        version = undefined;
      }
      await publishDeviceDetails(v, {
        ...browserDeviceDetails(nav?.userAgent ?? ""),
        form_factor: "browser",
        app_version: version,
        locale: nav?.language,
        time_zone: Intl.DateTimeFormat().resolvedOptions().timeZone,
      });
    } catch {
      // Best effort: only means fewer details on the Devices screen.
    }
  }

  get keepAliveRunning(): boolean {
    return this.keepAlive.running;
  }

  private async scheduleAutoLock(lastActivity: number): Promise<void> {
    const s = await this.prefs();
    const when = lockDeadline(
      { v: 1, accountId: "", amk: "", unlockedAt: 0, lastActivity },
      s.autoLockMinutes,
    );
    if (when === null) await browser.alarms.clear(AUTOLOCK_ALARM);
    else await browser.alarms.create(AUTOLOCK_ALARM, { when: Math.max(when, this.now() + 30_000) });
  }

  async handleAlarm(name: string): Promise<void> {
    await this.init();
    switch (name) {
      case AUTOLOCK_ALARM: {
        const blob = await this.sessions.load();
        const s = await this.prefs();
        if (!blob || isExpired(blob, this.now(), s.autoLockMinutes)) await this.lock();
        else await this.scheduleAutoLock(blob.lastActivity);
        return;
      }
      case CATCHUP_ALARM:
        this.applyRealtime();
        await this.catchUp("alarm");
        return;
      case CLIPBOARD_ALARM:
        await this.clipboard.clearIfDue();
        return;
    }
  }

  /** `/changes` catch-up (works while locked: ciphertext only). */
  async catchUp(trigger: "alarm" | "popup" | "startup" | "manual"): Promise<boolean> {
    const v = this.current;
    if (
      !shouldCatchUp({
        enrolled: v.isEnrolled,
        socketConnected: v.realtimeConnected,
        syncing: this.syncing,
        lastSyncAt: this.lastSyncAt,
        now: this.now(),
        trigger,
      })
    )
      return false;
    this.syncing = true;
    try {
      await v.syncOnce();
      this.lastSyncAt = this.now();
      return true;
    } catch {
      return false;
    } finally {
      this.syncing = false;
    }
  }

  // ------------------------------------------------------------------------------- unlock / lock

  async unlock(password: string): Promise<StatusData> {
    const v = this.current;
    if (!v.isEnrolled) throw new EngineError("not_enrolled");
    try {
      // Argon2id runs here, in the background context, never in the popup or a page.
      await v.unlock(password);
    } catch (err) {
      const code = (err as { code?: string }).code;
      throw new EngineError(code === "auth_failed" ? "wrong_password" : (code ?? "unlock_failed"));
    }
    await this.markPasswordUsed();
    await this.afterUnlock();
    void this.catchUp("manual");
    void this.refreshPlan();
    return this.status();
  }

  async desktopBridgeAvailable(): Promise<boolean> {
    const now = this.now();
    if (this.desktopAvailCache && now - this.desktopAvailCache.at < 15_000) {
      return this.desktopAvailCache.value;
    }
    const available = await checkDesktopBridgeAvailable(this.deps.nativeMessaging);
    this.desktopAvailCache = { value: available, at: now };
    return available;
  }

  /** Requests biometric unlock from Liso Desktop over Native Messaging. */
  async unlockWithDesktop(): Promise<StatusData> {
    const v = this.current;
    if (!v.isEnrolled) throw new EngineError("not_enrolled");
    if (v.isUnlocked) return this.status();
    const res = await requestDesktopUnlock(this.deps.nativeMessaging);
    if (!res.ok) throw new EngineError(res.error);
    if (res.amk) {
      const amk = decodeB64(res.amk);
      if (amk.length !== 32) {
        amk.fill(0);
        throw new EngineError("desktop_unlock_failed");
      }
      try {
        await v.unlockWithAmk(amk);
      } catch {
        amk.fill(0);
        throw new EngineError("desktop_unlock_failed");
      }
      await this.afterUnlock();
      void this.catchUp("manual");
      void this.refreshPlan();
      return this.status();
    }
    if (res.password) {
      return this.unlock(res.password);
    }
    throw new EngineError("desktop_unlock_failed");
  }

  /** Whether 2FA codes may be generated (false only for a known Liso Cloud Free account). */
  codesAllowed(): boolean {
    return this.premium !== false;
  }

  /**
   * Reads the Liso Cloud plan (`premium`), falling back to the last cached answer when the
   * server can't be reached. A 404 means a server without Liso Cloud billing: ungated.
   */
  async refreshPlan(): Promise<void> {
    const v = this.vault;
    const accountId = v?.accountId;
    if (!v || !accountId || !v.isUnlocked) return;
    let premium: boolean | null = null;
    try {
      const r = this.deps.cloudPlan
        ? await this.deps.cloudPlan(v)
        : await v.api.request<{ premium?: unknown }>("GET", "/cloud/v1/entitlements", {
            auth: true,
            schema: null,
          });
      premium = r.premium !== false;
    } catch (err) {
      const status = (err as { status?: number }).status;
      if (status === 404 || status === 501) premium = true;
    }
    if (premium === null) {
      const got = await browser.storage.local.get(CLOUD_PLAN_KEY).catch(() => ({}));
      const c = (got as Record<string, unknown>)[CLOUD_PLAN_KEY] as
        | { accountId?: string; premium?: boolean }
        | undefined;
      this.premium =
        c?.accountId === accountId && typeof c.premium === "boolean" ? c.premium : null;
      return;
    }
    await this.setPremium(accountId, premium);
  }

  /** Records a known Premium state in memory and in the per-account cache. */
  private async setPremium(accountId: string, premium: boolean): Promise<void> {
    this.premium = premium;
    await browser.storage.local
      .set({ [CLOUD_PLAN_KEY]: { accountId, premium } })
      .catch(() => undefined);
  }

  // ------------------------------------------------------------------------------- gift codes

  private cloudRequest<T>(
    v: LisoVault,
    method: "GET" | "POST",
    path: string,
    opts: CloudRequestOpts,
  ): Promise<T> {
    if (this.deps.cloudRequest) return this.deps.cloudRequest(v, method, path, opts) as Promise<T>;
    return v.api.request<T>(method, path, {
      auth: opts.auth,
      ...(opts.body !== undefined ? { body: opts.body } : {}),
      ...(opts.query ? { query: opts.query } : {}),
      schema: null,
    });
  }

  /** This build offers gift codes and the vault lives on Liso Cloud. */
  private giftsPossible(v: LisoVault): boolean {
    const url = v.account?.server_url;
    return giftCodesBuildEnabled() && v.isEnrolled && !!url && sameServer(url, LISO_CLOUD_URL);
  }

  /** A gift reason (or rate limit) as an engine error; anything else passes through. */
  private giftError(err: unknown): unknown {
    const code = giftErrorCode(err);
    return code ? new EngineError(code) : err;
  }

  /**
   * Whether Settings shows "Have a Code?": a gift-enabled build, a Liso Cloud vault, and the
   * server's availability answer for the extension (cached 6 hours; false on any error).
   */
  async giftAvailability(): Promise<boolean> {
    const v = this.vault;
    if (!v || !this.giftsPossible(v)) return false;
    const now = this.now();
    const got = await browser.storage.local.get(GIFT_AVAILABILITY_KEY).catch(() => ({}));
    const c = (got as Record<string, unknown>)[GIFT_AVAILABILITY_KEY] as
      | { at?: unknown; enabled?: unknown }
      | undefined;
    if (
      typeof c?.at === "number" &&
      typeof c.enabled === "boolean" &&
      now >= c.at &&
      now - c.at < GIFT_AVAILABILITY_TTL_MS
    )
      return c.enabled;
    let enabled: boolean;
    try {
      const r = await this.cloudRequest<{ enabled?: unknown }>(
        v,
        "GET",
        "/cloud/v1/gifts/availability",
        { auth: false, query: { surface: "extension" } },
      );
      enabled = r?.enabled === true;
    } catch {
      return false;
    }
    await browser.storage.local
      .set({ [GIFT_AVAILABILITY_KEY]: { at: now, enabled } })
      .catch(() => undefined);
    return enabled;
  }

  /** What a code gives (no account needed). Input that can't be a code is not valid. */
  async giftPreview(code: string): Promise<GiftPreviewData> {
    const v = this.current;
    if (!this.giftsPossible(v)) throw new EngineError("gift_unavailable");
    const n = normalizeGiftCode(code);
    if (!n) return { valid: false };
    let r: { valid?: unknown; plan?: unknown; months?: unknown };
    try {
      r = await this.cloudRequest(v, "GET", "/cloud/v1/gifts/preview", {
        auth: false,
        query: { code: formatGiftCode(n) },
      });
    } catch (err) {
      throw this.giftError(err);
    }
    if (r?.valid !== true || !isGiftPlan(r.plan)) return { valid: false };
    return { valid: true, plan: r.plan, months: typeof r.months === "number" ? r.months : null };
  }

  /**
   * Redeems a code for this account, then updates the cached Premium state from the
   * entitlements in the answer so 2FA codes unlock at once.
   */
  async giftRedeem(code: string): Promise<GiftRedeemData> {
    const v = this.requireUnlocked();
    if (!this.giftsPossible(v)) throw new EngineError("gift_unavailable");
    const n = normalizeGiftCode(code);
    if (!n) throw new EngineError("gift_invalid");
    let r: {
      plan?: unknown;
      months?: unknown;
      ends_at?: unknown;
      also_subscribed?: unknown;
      entitlements?: { premium?: unknown } | null;
    };
    try {
      r = await this.cloudRequest(v, "POST", "/cloud/v1/gifts/redeem", {
        auth: true,
        body: { code: formatGiftCode(n) },
      });
    } catch (err) {
      throw this.giftError(err);
    }
    if (!r || !isGiftPlan(r.plan)) throw new EngineError("bad_response");
    const accountId = v.accountId;
    const ent = r.entitlements;
    if (accountId && ent && typeof ent === "object" && "premium" in ent) {
      await this.setPremium(accountId, ent.premium !== false);
    } else {
      await this.refreshPlan();
    }
    this.broadcast({ type: "bg.changed" });
    return {
      plan: r.plan,
      months: typeof r.months === "number" ? r.months : null,
      endsAt: typeof r.ends_at === "number" ? r.ends_at : null,
      alsoSubscribed: typeof r.also_subscribed === "string" ? r.also_subscribed : null,
    };
  }

  private requireCodes(): void {
    if (!this.codesAllowed()) throw new EngineError("premium_required");
  }

  private async afterUnlock(): Promise<void> {
    const v = this.current;
    const accountId = v.accountId;
    if (!accountId) return;
    const amk = v.exportAmk();
    try {
      await this.sessions.save(accountId, amk, this.now());
    } finally {
      amk.fill(0);
    }
    this.lastActivity = this.now();
    await this.scheduleAutoLock(this.lastActivity);
    this.applyRealtime();
    void this.updateBadge();
    await this.completeLockedSaves().catch(() => undefined);
  }

  async lock(): Promise<void> {
    this.vault?.lock();
    this.detailsPublished = false;
    await this.sessions.clear();
    await browser.alarms.clear(AUTOLOCK_ALARM);
    await browser.storage.session.remove(PENDING_SAVE_KEY);
    await browser.storage.session.remove(STEP_USER_KEY).catch(() => undefined);
    await browser.storage.session.remove(PASSKEY_ENROLL_KEY);
    await browser.storage.session.remove(GEN_HISTORY_KEY).catch(() => undefined);
    this.keepAlive.set(this.pairing !== null);
    void this.updateBadge();
    this.broadcast({ type: "bg.changed" });
  }

  /**
   * Follows a move to another server (Liso Cloud): enrolls this browser there with the same
   * device id and key, drops the old replica and pulls everything from the new server.
   */
  async followMove(): Promise<StatusData> {
    const v = this.requireUnlocked();
    const n = await v.knownMovedNotice();
    if (!n) throw new EngineError("not_moved");
    try {
      await v.followMove(n);
    } catch (err) {
      const code = (err as { code?: string }).code;
      throw new EngineError(code === "network" ? "network" : "move_failed");
    }
    const url = v.account?.server_url;
    if (url) {
      const cloud = sameServer(url, LISO_CLOUD_URL);
      this.settings = await saveSettings({
        serverMode: cloud ? "cloud" : "self",
        ...(cloud ? {} : { selfHostedUrl: url }),
      });
    }
    await this.dropPasskeysForOtherServers();
    this.lastSyncAt = this.now();
    this.applyRealtime();
    void this.refreshPlan();
    this.broadcast({ type: "bg.changed" });
    return this.status();
  }

  /**
   * After a move, passkey unlock slots made for the old server's address can never sign in
   * again (their rp id is bound to that site), so they are deleted; the user adds a new
   * passkey for the new server from the same screen. Best effort, never throws.
   */
  private async dropPasskeysForOtherServers(): Promise<void> {
    try {
      const { accountId, candidates } = this.enrolledAccount();
      for (const s of await this.passkeys.slots(accountId)) {
        if (!candidates.includes(s.rpId)) await this.passkeys.remove(accountId, s.id);
      }
    } catch {}
  }

  async signOut(): Promise<void> {
    this.premium = null;
    await this.lock();
    await this.wipePasskeys();
    await this.pins.clear();
    await this.current.signOut();
  }

  // ------------------------------------------------------------------------------- PIN unlock

  async pinStatus(): Promise<PinStatusData> {
    const v = this.current;
    const accountId = v.accountId;
    if (!v.isEnrolled || !accountId) {
      return {
        enabled: false,
        persistAcrossRestart: false,
        attemptsLeft: PIN_MAX_ATTEMPTS,
        passwordFresh: false,
        retryAfterMs: 0,
      };
    }
    const blob = await this.pins.load(accountId);
    const fresh =
      !this.hasPasswordSlot(v) ||
      passwordFresh(await this.passkeys.lastPasswordAt(accountId), this.now());
    if (!blob) {
      return {
        enabled: false,
        persistAcrossRestart: false,
        attemptsLeft: PIN_MAX_ATTEMPTS,
        passwordFresh: fresh,
        retryAfterMs: 0,
      };
    }
    return {
      enabled: true,
      persistAcrossRestart: blob.persistAcrossRestart,
      attemptsLeft: Math.max(0, PIN_MAX_ATTEMPTS - blob.attempts),
      passwordFresh: fresh,
      retryAfterMs: Math.max(0, blob.nextAttemptAt - this.now()),
    };
  }

  async pinSet(pin: string, persistAcrossRestart: boolean): Promise<PinStatusData> {
    const v = this.requireUnlocked();
    const accountId = v.accountId;
    if (!accountId) throw new EngineError("not_enrolled");
    if (!isValidPin(pin)) throw new EngineError("bad_pin");
    const amk = v.exportAmk();
    try {
      const blob = await wrapAmkWithPin(accountId, amk, pin, {
        persistAcrossRestart,
        now: this.now(),
      });
      await this.pins.save(blob);
    } finally {
      amk.fill(0);
    }
    await this.activity();
    this.broadcast({ type: "bg.changed" });
    return this.pinStatus();
  }

  async pinRemove(): Promise<PinStatusData> {
    this.requireUnlocked();
    await this.pins.clear();
    await this.activity();
    this.broadcast({ type: "bg.changed" });
    return this.pinStatus();
  }

  async pinUnlock(pin: string): Promise<StatusData> {
    const v = this.current;
    const accountId = v.accountId;
    if (!v.isEnrolled || !accountId) throw new EngineError("not_enrolled");
    if (v.isUnlocked) return this.status();
    const blob = await this.pins.load(accountId);
    if (!blob) throw new EngineError("pin_not_set");
    const now = this.now();
    if (
      this.hasPasswordSlot(v) &&
      !passwordFresh(await this.passkeys.lastPasswordAt(accountId), now)
    ) {
      throw new EngineError("pin_expired");
    }
    if (blob.nextAttemptAt > now) throw new EngineError("rate_limited");
    let amk: Uint8Array;
    try {
      amk = await unwrapAmkWithPin(blob, pin);
    } catch {
      const attempts = blob.attempts + 1;
      if (attempts >= PIN_MAX_ATTEMPTS) {
        // Hard lockout: wipe the PIN-wrapped key immediately and force Master Password.
        await this.pins.clear();
        this.broadcast({ type: "bg.changed" });
        throw new EngineError("pin_locked_out");
      }
      const delay = PIN_BACKOFF_MS[attempts] ?? 5_000;
      await this.pins.save({ ...blob, attempts, nextAttemptAt: now + delay });
      throw new EngineError("wrong_pin");
    }
    try {
      await v.unlockWithAmk(amk);
    } catch {
      amk.fill(0);
      throw new EngineError("unlock_failed");
    }
    if (blob.attempts > 0 || blob.nextAttemptAt > 0) {
      await this.pins.save({ ...blob, attempts: 0, nextAttemptAt: 0 });
    }
    await this.afterUnlock();
    void this.catchUp("manual");
    void this.refreshPlan();
    return this.status();
  }

  // ------------------------------------------------------------------------------- Vault CRUD & badge

  listVaults(): { id: string; name: string; personal: boolean }[] {
    const v = this.requireUnlocked();
    const out: { id: string; name: string; personal: boolean }[] = [];
    for (const info of v.list()) {
      if (info.payload?.type === "vault_meta") {
        const meta = info.payload as { name?: string };
        out.push({ id: info.vaultId, name: meta.name || info.vaultId, personal: false });
      }
    }
    if (!out.length) {
      const seen = new Set<string>();
      for (const it of v.items()) {
        if (!seen.has(it.vaultId)) {
          seen.add(it.vaultId);
          out.push({ id: it.vaultId, name: "Personal", personal: out.length === 0 });
        }
      }
    }
    return out;
  }

  async createItem(req: {
    vaultId?: string;
    kind: "login" | "card" | "identity" | "note";
    title: string;
    fields: Record<string, string>;
    urls?: string[];
    notes?: string;
    favorite?: boolean;
  }): Promise<{ vaultId: string; recordId: string }> {
    const v = this.requireUnlocked();
    const vaultId =
      req.vaultId ||
      (await v.personalVaultId()) ||
      (() => {
        throw new EngineError("no_vault");
      })();
    const tplMap = {
      login: "liso.login",
      card: "liso.card",
      identity: "liso.identity",
      note: "liso.note",
    } as const;
    const tplId = tplMap[req.kind];
    const template = this.packs.template(tplId) ?? this.packs.template("liso.login");
    const ref = this.packs.templateRef(tplId) ?? this.packs.templateRef("liso.login");
    if (!template || !ref) throw new EngineError("not_found");
    const firstUrl = req.urls?.find((u) => u.trim());
    const item = buildItemFromTemplate({
      template,
      templateRef: ref,
      values: req.fields,
      ...(firstUrl ? { url: firstUrl } : {}),
      title: req.title.trim() || "Untitled",
    });
    if (req.urls && req.urls.length > 1) {
      item.urls = req.urls
        .map((u) => u.trim())
        .filter(Boolean)
        .map((url) => ({ url, match: "domain" as const }));
    }
    if (req.notes !== undefined) item.notes = req.notes;
    if (req.favorite !== undefined) item.favorite = req.favorite;
    const recordId = await v.put(vaultId, item);
    await this.activity();
    void this.updateBadge();
    this.broadcast({ type: "bg.changed" });
    return { vaultId, recordId };
  }

  async updateItem(req: {
    vaultId: string;
    recordId: string;
    title: string;
    fields: Record<string, string>;
    urls?: string[];
    notes?: string;
    favorite?: boolean;
  }): Promise<{ vaultId: string; recordId: string }> {
    const v = this.requireUnlocked();
    const existing = this.entry(req.vaultId, req.recordId);
    const next: ItemRecord = structuredClone(existing.payload);
    next.title = req.title.trim() || next.title;
    if (req.notes !== undefined) next.notes = req.notes;
    if (req.favorite !== undefined) next.favorite = req.favorite;
    if (req.urls !== undefined) {
      next.urls = req.urls
        .map((u) => u.trim())
        .filter(Boolean)
        .map((url) => ({ url, match: "domain" as const }));
    }
    for (const f of next.fields) {
      if (f.id in req.fields && "value" in f && f.type !== "passkey") {
        const val = req.fields[f.id] ?? "";
        if (f.type === "totp") {
          if (val.trim()) (f as { value: unknown }).value = { secret: val.trim() };
        } else {
          (f as { value: string }).value = val;
        }
      }
    }
    const recordId = await v.put(req.vaultId, next);
    await this.activity();
    void this.updateBadge();
    this.broadcast({ type: "bg.changed" });
    return { vaultId: req.vaultId, recordId };
  }

  async deleteItem(vaultId: string, recordId: string): Promise<void> {
    const v = this.requireUnlocked();
    this.entry(vaultId, recordId);
    await v.delete(vaultId, recordId);
    await this.activity();
    void this.updateBadge();
    this.broadcast({ type: "bg.changed" });
  }

  async toggleFavorite(vaultId: string, recordId: string): Promise<boolean> {
    const v = this.requireUnlocked();
    const existing = this.entry(vaultId, recordId);
    const next: ItemRecord = structuredClone(existing.payload);
    next.favorite = !next.favorite;
    await v.put(vaultId, next);
    await this.activity();
    this.broadcast({ type: "bg.changed" });
    return next.favorite;
  }

  async updateBadge(tabId?: number, tabUrl?: string): Promise<void> {
    const action = browser.action as unknown as {
      setBadgeText?: (o: { text: string; tabId?: number }) => Promise<void>;
      setBadgeBackgroundColor?: (o: { color: string; tabId?: number }) => Promise<void>;
    };
    if (!action?.setBadgeText) return;
    try {
      if (!this.vault?.isUnlocked) {
        await action.setBadgeText({ text: "", ...(tabId !== undefined ? { tabId } : {}) });
        return;
      }
      const url = tabUrl ?? (await this.activeTabUrl());
      const m = url ? this.siteMatches(url) : null;
      const count = m?.matches.length ?? 0;
      await action.setBadgeBackgroundColor?.({
        color: "#00A465",
        ...(tabId !== undefined ? { tabId } : {}),
      });
      await action.setBadgeText({
        text: count > 0 ? String(Math.min(count, 99)) : "",
        ...(tabId !== undefined ? { tabId } : {}),
      });
    } catch {}
  }

  // ------------------------------------------------------------------------------- passkeys

  /** Deletes every passkey slot and the last-password time (best effort, never throws). */
  private async wipePasskeys(): Promise<void> {
    try {
      await this.passkeys.wipe();
    } catch {}
  }

  /** SPEC §4.5: records a master-password (or recovery-phrase) use on this device. */
  private async markPasswordUsed(): Promise<void> {
    const accountId = this.vault?.accountId;
    if (!accountId) return;
    try {
      await this.passkeys.markPasswordUsed(accountId, this.now());
    } catch {}
  }

  private enrolledAccount(): {
    v: LisoVault;
    accountId: string;
    host: string | null;
    candidates: string[];
  } {
    const v = this.current;
    const accountId = v.accountId;
    if (!v.isEnrolled || !accountId) throw new EngineError("not_enrolled");
    const url = v.account?.server_url;
    return { v, accountId, host: rpIdForServer(url), candidates: rpIdCandidates(url) };
  }

  /**
   * The rp id new passkeys get: the server host, or `lisovault.com` for a server under it when
   * the extension already holds `https://lisovault.com/*` (never requested for this).
   */
  private async enrolRpId(host: string | null): Promise<string | null> {
    if (!host || host === LISOVAULT_RP_ID || !isLisoVaultHost(host)) return host;
    try {
      if (await browser.permissions.contains({ origins: [LISOVAULT_ORIGIN_PATTERN] }))
        return LISOVAULT_RP_ID;
    } catch {}
    return host;
  }

  async passkeyList(): Promise<PasskeyListData> {
    const { v, accountId, host, candidates } = this.enrolledAccount();
    return {
      rpId: await this.enrolRpId(host),
      passwordFresh:
        !this.hasPasswordSlot(v) ||
        passwordFresh(await this.passkeys.lastPasswordAt(accountId), this.now()),
      passkeys: await this.passkeys.info(accountId, candidates),
    };
  }

  /** Checks the master password against the cached password slot (Argon2id, here). */
  private verifyPassword(v: LisoVault, password: string): void {
    const st = v.account;
    const slot = st ? findSlot(st.bundle, "password") : null;
    if (!st || !slot) throw new EngineError("no_password_slot");
    let amk: Uint8Array;
    try {
      amk = openPasswordSlot({
        password,
        slot: passwordSlotFromJson(slot),
        accountId: uuidToBytes(st.account_id),
      });
    } catch (err) {
      const code = (err as { code?: string }).code;
      throw new EngineError(code === "auth_failed" ? "wrong_password" : (code ?? "unlock_failed"));
    }
    amk.fill(0);
  }

  /** Step 1 of adding a passkey: re-check the master password (when one exists) and hand out a fresh PRF salt. */
  async passkeyEnrollBegin(password: string): Promise<EnrollBeginData> {
    const { v, accountId, host } = this.enrolledAccount();
    if (!v.isUnlocked) throw new EngineError("locked");
    const rpId = await this.enrolRpId(host);
    if (!rpId) throw new EngineError("passkey_unsupported");
    if (this.hasPasswordSlot(v)) {
      this.verifyPassword(v, password);
      await this.markPasswordUsed();
    }
    const pending: PendingEnroll = {
      v: 1,
      ticket: b64(randomBytes(16)),
      accountId,
      rpId,
      prfSalt: b64(randomBytes(32)),
      at: this.now(),
    };
    await browser.storage.session.set({ [PASSKEY_ENROLL_KEY]: pending });
    return {
      ticket: pending.ticket,
      rpId,
      prfSalt: pending.prfSalt,
      userId: b64(randomBytes(32)),
      userName: v.lisoId ?? "Liso",
      excludeCredentials: (await this.passkeys.slots(accountId))
        .filter((s) => s.rpId === rpId)
        .map((s) => s.id),
    };
  }

  /** Step 2: wrap the AMK under the PRF output of the new credential and store the slot. */
  async passkeyEnrollFinish(
    ticket: string,
    credentialId: string,
    prfOutput: string,
    attachment: PasskeyAttachment,
  ): Promise<PasskeyListData> {
    const { v, accountId } = this.enrolledAccount();
    if (!v.isUnlocked) throw new EngineError("locked");
    const got = (await browser.storage.session.get(PASSKEY_ENROLL_KEY))[PASSKEY_ENROLL_KEY] as
      | PendingEnroll
      | undefined;
    await browser.storage.session.remove(PASSKEY_ENROLL_KEY);
    const now = this.now();
    if (
      got?.v !== 1 ||
      got.ticket !== ticket ||
      got.accountId !== accountId ||
      now - got.at > ENROLL_TTL_MS ||
      got.at > now + CLOCK_SKEW_MS
    )
      throw new EngineError("passkey_ticket");
    const cid = decodeB64(credentialId);
    const prf = decodeB64(prfOutput);
    const salt = decodeB64(got.prfSalt);
    if (prf.length !== 32) {
      prf.fill(0);
      throw new EngineError("passkey_no_prf");
    }
    if (cid.length < 1 || cid.length > 1023) throw new EngineError("bad_request");
    const amk = v.exportAmk();
    let slot: Uint8Array;
    try {
      slot = createPasskeySlot({
        prfOutput: prf,
        prfSalt: salt,
        rpId: got.rpId,
        credentialId: cid,
        amk,
        accountId: uuidToBytes(accountId),
      });
    } finally {
      amk.fill(0);
      prf.fill(0);
    }
    await this.passkeys.add(accountId, {
      id: b64(cid),
      slot: b64(slot),
      rpId: got.rpId,
      createdAt: now,
      attachment,
    });
    return this.passkeyList();
  }

  async passkeyEnrollCancel(): Promise<void> {
    await browser.storage.session.remove(PASSKEY_ENROLL_KEY);
  }

  async passkeyRemove(id: string): Promise<PasskeyListData> {
    const { v, accountId } = this.enrolledAccount();
    if (!v.isUnlocked) throw new EngineError("locked");
    await this.passkeys.remove(accountId, id);
    return this.passkeyList();
  }

  /** The slots usable now, or why passkey unlock is refused. */
  private async usableSlots(): Promise<{
    v: LisoVault;
    accountId: string;
    rpId: string;
    slots: { id: string; slot: Uint8Array }[];
  }> {
    const { v, accountId, candidates } = this.enrolledAccount();
    if (candidates.length === 0) throw new EngineError("passkey_unsupported");
    const allowed = (await this.passkeys.slots(accountId)).filter((s) =>
      candidates.includes(s.rpId),
    );
    if (allowed.length === 0) throw new EngineError("passkey_none");
    // One get() has one rp id: use the rp id of the newest slot (normally all slots share one).
    const newest = allowed.reduce((a, b) => (b.createdAt > a.createdAt ? b : a));
    const rpId = newest.rpId;
    const stored = allowed.filter((s) => s.rpId === rpId);
    if (
      this.hasPasswordSlot(v) &&
      !passwordFresh(await this.passkeys.lastPasswordAt(accountId), this.now())
    )
      throw new EngineError("passkey_expired");
    const slots: { id: string; slot: Uint8Array }[] = [];
    for (const s of stored) {
      try {
        const bytes = unb64(s.slot);
        if (parsePasskeySlot(bytes).rpId === rpId) slots.push({ id: s.id, slot: bytes });
      } catch {}
    }
    if (slots.length === 0) throw new EngineError("passkey_none");
    return { v, accountId, rpId, slots };
  }

  async passkeyUnlockBegin(): Promise<UnlockBeginData> {
    const { rpId, slots } = await this.usableSlots();
    return {
      rpId,
      credentials: slots.map((s) => ({
        id: s.id,
        prfSalt: b64(parsePasskeySlot(s.slot).prfSalt),
      })),
    };
  }

  /** Opens the passkey slot of `credentialId` and unlocks through the AMK path. */
  async passkeyUnlock(credentialId: string, prfOutput: string): Promise<StatusData> {
    if (this.current.isUnlocked) return this.status();
    const { v, accountId, slots } = await this.usableSlots();
    const prf = decodeB64(prfOutput);
    let amk: Uint8Array;
    try {
      if (prf.length !== 32) throw new EngineError("passkey_no_prf");
      const id = b64(decodeB64(credentialId));
      const hit = slots.find((s) => s.id === id);
      if (!hit) throw new EngineError("passkey_failed");
      try {
        amk = openPasskeySlot({
          prfOutput: prf,
          slot: hit.slot,
          accountId: uuidToBytes(accountId),
        });
      } catch {
        throw new EngineError("passkey_failed");
      }
    } finally {
      prf.fill(0);
    }
    try {
      // Takes ownership of `amk` (wiped by lock()).
      await v.unlockWithAmk(amk);
    } catch {
      amk.fill(0);
      throw new EngineError("passkey_failed");
    }
    await this.afterUnlock();
    void this.catchUp("manual");
    void this.refreshPlan();
    return this.status();
  }

  // ------------------------------------------------------------------------------- account setup

  private async freshVault(serverUrl: string): Promise<LisoVault> {
    const url = normalizeServerInput(serverUrl);
    if (!url) throw new EngineError("bad_server_url");
    const cur = this.current;
    if (cur.isEnrolled) throw new EngineError("already_enrolled");
    cur.lock();
    // A new account on this device starts with no passkey slots (SPEC §4.6).
    await this.wipePasskeys();
    const v = await this.open(url);
    return v;
  }

  async recover(serverUrl: string, phrase: string, password?: string): Promise<StatusData> {
    const v = await this.freshVault(serverUrl);
    try {
      await v.recoverAccount({
        phrase: phrase.trim().toLowerCase().split(/\s+/).join(" "),
        ...(password ? { password } : {}),
      });
    } catch (err) {
      const code = (err as { code?: string }).code;
      throw new EngineError(code ?? "recover_failed");
    }
    this.vault = v;
    await this.markPasswordUsed();
    await this.afterUnlock();
    this.lastSyncAt = this.now();
    void this.refreshPlan();
    return this.status();
  }

  async startPairing(serverUrl: string): Promise<PairStatus> {
    this.cancelPairing();
    const v = await this.freshVault(serverUrl);
    const p = await v.startPairing();
    this.pairing = p;
    this.pairStatus = { state: "waiting", qrText: p.qrText, expiresAt: p.expiresAt };
    this.keepAlive.set(true);
    // Every handler checks it still belongs to the current pairing: a cancelled one settles
    // later (when its socket closes) and must not overwrite a newer pairing's state.
    const current = () => this.pairing === p;
    p.on("approverJoined", () => {
      if (!current()) return;
      this.pairStatus = { ...this.pairStatus, state: "approver_joined" };
      this.broadcast({ type: "bg.changed" });
    });
    p.on("verdict", (e) => {
      if (!current()) return;
      this.pairStatus = {
        ...this.pairStatus,
        state: e.ok ? "granted" : "code_rejected",
        attemptsLeft: e.attemptsLeft,
      };
      this.broadcast({ type: "bg.changed" });
    });
    p.grant
      .then(async () => {
        if (!current()) return;
        await v.finishPairing(p);
        this.vault = v;
        await this.markPasswordUsed();
        await this.afterUnlock();
        this.lastSyncAt = this.now();
        void this.refreshPlan();
        this.pairStatus = { state: "done" };
      })
      .catch((err: unknown) => {
        if (!current()) return;
        this.pairStatus = {
          state: "failed",
          error: (err as { code?: string }).code ?? "pairing_failed",
        };
      })
      .finally(() => {
        if (!current()) return;
        this.pairing = null;
        this.applyRealtime();
        this.broadcast({ type: "bg.changed" });
      });
    return this.pairStatus;
  }

  pairingStatus(): PairStatus {
    return this.pairStatus;
  }

  submitPairingCode(code: string): void {
    if (!this.pairing) throw new EngineError("no_pairing");
    if (!/^\d{6}$/.test(code.trim())) throw new EngineError("bad_code");
    this.pairing.submitCode(code.trim());
  }

  cancelPairing(): void {
    this.pairing?.cancel();
    this.pairing = null;
    this.pairStatus = { state: "idle" };
  }

  // ------------------------------------------------------------------------------- reading items

  private templates = (id: string) => this.packs.template(id);

  private entry(vaultId: string, recordId: string): ItemEntry {
    const r = this.requireUnlocked().get(vaultId, recordId);
    if (r?.payload?.type !== "item" || r.payload.trashed_at !== null)
      throw new EngineError("not_found");
    return r as ItemEntry;
  }

  search(query: string): ItemSummary[] {
    const v = this.requireUnlocked();
    const q = query.trim();
    if (!q) {
      return v
        .items()
        .map((e) => summarize(e, this.templates))
        .sort((a, b) => Number(b.favorite) - Number(a.favorite) || a.title.localeCompare(b.title))
        .slice(0, 300);
    }
    return v.search(q, { limit: 50 }).map((h) => summarize(h.record, this.templates));
  }

  /** Matches for a page URL (the popup passes the active tab's URL). */
  siteMatches(pageUrl: string | undefined) {
    const v = this.requireUnlocked();
    const res = matchSite(v.items(), pageUrl, this.packs.domains, { templates: this.templates });
    return {
      host: res.page?.host ?? null,
      unicodeHost: res.assessment?.unicodeHost ?? null,
      risk: res.assessment?.risk ?? "none",
      lookalikeOf: res.assessment?.lookalikeOf ?? null,
      insecure: res.page?.scheme === "http",
      matches: res.matches,
      suggestions: res.suggestions,
    };
  }

  /** The user confirmed an unreviewed equivalence for this item: add the page's site to it. */
  async confirmSuggestion(
    vaultId: string,
    recordId: string,
    pageUrl: string | undefined,
  ): Promise<void> {
    const v = this.requireUnlocked();
    const e = this.entry(vaultId, recordId);
    const res = matchSite([e], pageUrl, this.packs.domains, { templates: this.templates });
    if (!res.page || !res.suggestions.some((s) => s.recordId === recordId))
      throw new EngineError("not_a_suggestion");
    const next: ItemRecord = structuredClone(e.payload);
    next.urls = [...next.urls, { url: res.page.origin, match: "domain" }];
    next.updated_at = Math.max(this.now(), e.payload.updated_at);
    await v.put(vaultId, next);
  }

  /** Adds the page's origin to a card or identity item after the user confirmed the site. */
  private async associateSite(e: ItemEntry, pageUrl: string | undefined): Promise<void> {
    const page = parsePage(pageUrl);
    if (!page) return;
    const v = this.requireUnlocked();
    const next: ItemRecord = structuredClone(e.payload);
    if (next.urls.some((u) => parsePage(u.url)?.origin === page.origin)) return;
    next.urls = [...next.urls, { url: page.origin, match: "domain" }];
    next.updated_at = Math.max(this.now(), e.payload.updated_at);
    await v.put(e.vaultId, next);
  }

  itemDetail(vaultId: string, recordId: string): ItemDetail {
    const e = this.entry(vaultId, recordId);
    const item = e.payload;
    const tpl = this.templates(item.template.template_id);
    const labels = new Map<string, string>();
    for (const f of tpl?.fields ?? []) if (f.key && f.label) labels.set(f.key, f.label);
    const fields = item.fields
      .filter((f) => "value" in f && f.value !== null && f.value !== "")
      .map((f) => {
        const raw = (f as { value: unknown }).value;
        const plain =
          typeof raw === "string"
            ? raw
            : f.type === "address"
              ? addressText(raw)
              : f.type === "passkey"
                ? passkeySummaryText(raw)
                : f.type === "totp"
                  ? ""
                  : null;
        const isPasskey = f.type === "passkey";
        return {
          id: f.id,
          label: f.label ?? labels.get(f.id) ?? f.id,
          type: f.type,
          sensitive: !isPasskey && (f.sensitive || f.type === "totp"),
          value: !isPasskey && (f.sensitive || f.type === "totp") ? null : plain,
        };
      });
    return {
      ...summarize(e, this.templates),
      kindLabel: kindOf(item, tpl),
      urls: item.urls.map((u) => u.url),
      notes: item.notes,
      fields,
    };
  }

  reveal(vaultId: string, recordId: string, fieldId: string): string {
    const e = this.entry(vaultId, recordId);
    const f = e.payload.fields.find((x) => x.id === fieldId);
    if (!f || !("value" in f)) throw new EngineError("not_found");
    if (f.type === "totp" && f.value) {
      this.requireCodes();
      return totp(f.value, this.now()).code;
    }
    if (typeof f.value === "string") return f.value;
    throw new EngineError("not_text");
  }

  totpCode(vaultId: string, recordId: string): { code: string; remaining: number; period: number } {
    const e = this.entry(vaultId, recordId);
    const t = totpOf(e.payload, this.templates(e.payload.template.template_id));
    if (!t) throw new EngineError("no_totp");
    this.requireCodes();
    return totp(t, this.now());
  }

  async copy(vaultId: string, recordId: string, what: CopyWhat): Promise<void> {
    const e = this.entry(vaultId, recordId);
    const tpl = this.templates(e.payload.template.template_id);
    let value: string | undefined;
    if (what === "username") value = loginValues(e.payload, tpl).username;
    else if (what === "password") value = loginValues(e.payload, tpl).password;
    else if (what === "totp") value = this.totpCode(vaultId, recordId).code;
    else value = this.reveal(vaultId, recordId, what.fieldId);
    if (!value) throw new EngineError("empty");
    await this.copyText(value);
    await this.activity();
  }

  async copyText(text: string): Promise<void> {
    const s = await this.prefs();
    await this.clipboard.copy(text, s.clipboardClearSeconds);
  }

  generate(): string {
    const v = this.current;
    let gen = DEFAULT_GENERATOR;
    if (v.isUnlocked) {
      for (const info of v.list()) {
        if (info.payload?.type === "settings") {
          gen = (info.payload as SettingsRecord).generator;
          break;
        }
      }
    }
    return generateFromSettings(gen, this.packs.wordlist("eff-large"));
  }

  generatePassphrase(req: {
    words?: number;
    separator?: string;
    capitalize?: boolean;
    includeNumber?: boolean;
  }): string {
    const gen: GeneratorSettings = {
      ...DEFAULT_GENERATOR,
      mode: "passphrase",
      words: req.words ?? 5,
      separator: req.separator ?? "-",
      uppercase: req.capitalize ?? true,
      digits: req.includeNumber ?? true,
    };
    return generateFromSettings(gen, this.packs.wordlist("eff-large"));
  }

  async getGenHistory(): Promise<{ value: string; createdAt: number }[]> {
    if (!this.vault?.isUnlocked) return [];
    const raw = (await browser.storage.session.get(GEN_HISTORY_KEY))[GEN_HISTORY_KEY];
    return Array.isArray(raw) ? (raw as { value: string; createdAt: number }[]) : [];
  }

  async pushGenHistory(value: string): Promise<void> {
    if (!this.vault?.isUnlocked || !value) return;
    const prev = await this.getGenHistory();
    const next = [{ value, createdAt: this.now() }, ...prev.filter((x) => x.value !== value)].slice(
      0,
      GEN_HISTORY_MAX,
    );
    await browser.storage.session.set({ [GEN_HISTORY_KEY]: next });
  }

  // ------------------------------------------------------------------------------- settings

  async getSettings(): Promise<Settings> {
    return this.prefs();
  }

  async setSettings(patch: Partial<Settings>): Promise<Settings> {
    this.settings = await saveSettings(patch);
    if (this.current.isUnlocked) await this.scheduleAutoLock(this.lastActivity || this.now());
    return this.settings;
  }

  // ------------------------------------------------------------------------------- content scripts

  private frameAllowed(sender: Sender): boolean {
    const frame = parsePage(sender.url);
    if (!frame) return false;
    if ((sender.frameId ?? 0) === 0) return true;
    const top = parsePage(sender.tab?.url);
    return !!top && top.host === frame.host;
  }

  async contentMatches(sender: Sender): Promise<ContentMatches> {
    const s = await this.prefs();
    const v = this.current;
    const base: ContentMatches = {
      unlocked: v.isUnlocked,
      allowed: this.frameAllowed(sender),
      inlineMenu: s.inlineMenu,
      risk: "none",
      unicodeHost: null,
      lookalikeOf: null,
      insecure: parsePage(sender.url)?.scheme === "http",
      logins: [],
      suggestions: [],
      cards: [],
      identities: [],
    };
    if (!base.allowed || !v.isUnlocked) return base;
    const res = matchSite(v.items(), sender.url, this.packs.domains, { templates: this.templates });
    base.risk = res.assessment?.risk ?? "none";
    base.unicodeHost = res.assessment?.unicodeHost ?? null;
    base.lookalikeOf = res.assessment?.lookalikeOf ?? null;
    base.logins = res.matches.map((m) => ({
      vaultId: m.vaultId,
      recordId: m.recordId,
      title: m.title,
      username: m.username,
      kind: m.kind,
      autofill: m.autofill,
      insecure: m.insecure,
      hasTotp: m.hasTotp,
    }));
    base.suggestions = res.suggestions.map((m) => ({
      vaultId: m.vaultId,
      recordId: m.recordId,
      title: m.title,
      username: m.username,
    }));
    for (const e of v.items()) {
      const sum = summarize(e, this.templates);
      const view = {
        vaultId: sum.vaultId,
        recordId: sum.recordId,
        title: sum.title,
        subtitle: sum.subtitle,
      };
      if (sum.kind === "card" && base.cards.length < 25) base.cards.push(view);
      if (sum.kind === "identity" && base.identities.length < 25) base.identities.push(view);
    }
    return base;
  }

  async contentFill(
    req: Extract<ContentRequest, { type: "cs.fill" }>,
    sender: Sender,
  ): Promise<FillResult> {
    const v = this.current;
    const frameId = sender.frameId ?? 0;
    let entry: ItemEntry | null = null;
    if (v.isUnlocked) {
      const r = v.get(req.vaultId, req.recordId);
      if (r?.payload?.type === "item" && r.payload.trashed_at === null) entry = r as ItemEntry;
    }
    const res = entry
      ? matchSite([entry], sender.url, this.packs.domains, { templates: this.templates })
      : null;
    const m = res?.matches[0] ?? res?.suggestions[0] ?? null;
    // Cards and identities: associated when one of the item's URLs matches the page for autofill.
    const siteAssociated = !!res?.matches.some((x) => x.autofill);
    const decision = decideFill({
      kind: req.kind,
      unlocked: v.isUnlocked && entry !== null,
      frameUrl: sender.url,
      topUrl: sender.tab?.url,
      frameId,
      match: m,
      assessment: res?.assessment ?? null,
      fieldsVisible: req.fieldsVisible,
      siteAssociated,
      ...(req.confirmInsecure !== undefined ? { confirmInsecure: req.confirmInsecure } : {}),
      ...(req.confirmHomograph !== undefined ? { confirmHomograph: req.confirmHomograph } : {}),
      ...(req.confirmSite !== undefined ? { confirmSite: req.confirmSite } : {}),
    });
    if (!decision.ok || !entry) {
      const page = parsePage(sender.url);
      return {
        filled: false,
        reason: decision.ok ? "locked" : decision.reason,
        overridable: decision.ok ? false : decision.overridable,
        ...(!decision.ok && decision.reason === "site_unconfirmed" && entry && page
          ? { title: entry.payload.title, site: page.site ?? page.host }
          : {}),
      };
    }
    const tpl = this.templates(entry.payload.template.template_id);
    const actual = kindOf(entry.payload, tpl);
    let values: FillValues;
    if (req.kind === "card" && actual === "card") values = cardValues(entry.payload, tpl);
    else if (req.kind === "identity" && actual === "identity")
      values = identityValues(entry.payload, tpl);
    else if (req.kind === "login") values = loginValues(entry.payload, tpl);
    else return { filled: false, reason: "site_mismatch", overridable: false };
    // The security code never goes into a subframe, even a same-origin one.
    if (frameId !== 0) for (const slot of TOP_FRAME_ONLY_SLOTS) delete values[slot];
    if (req.kind !== "login" && !siteAssociated && req.confirmSite) {
      // The user confirmed this site: remember it on the item (as for login suggestions).
      await this.associateSite(entry, sender.url);
    }
    if (req.kind === "login") {
      const t = totpOf(entry.payload, tpl);
      const s = await this.prefs();
      if (t && s.totpAutoCopy && this.codesAllowed()) {
        try {
          await this.copyText(totp(t, this.now()).code);
        } catch {
          // Clipboard failure must not block filling the login form.
        }
      }
    }
    await this.activity();
    return { filled: true, values, kind: req.kind };
  }

  async contentSubmitted(
    req: Extract<ContentRequest, { type: "cs.submitted" }>,
    sender: Sender,
  ): Promise<{ show: boolean }> {
    const v = this.current;
    const s = await this.prefs();
    const tabId = sender.tab?.id;
    const page = parsePage(sender.url);
    const kind: SubmittedFormKind =
      req.kind ?? (req.newPassword ? (req.password ? "change" : "signup") : "login");
    // A password-only step: the username typed on step one (same tab and site).
    let username = req.username.trim();
    if (!username && tabId !== undefined && page)
      username = (await this.stepUsernameFor(tabId, page.site ?? page.host)) ?? "";
    if (!username && kind === "change" && page && v.isUnlocked)
      username = this.changeFormUsername(page.url, req.password) ?? "";
    const submitted = {
      username,
      password: req.password,
      ...(req.newPassword ? { newPassword: req.newPassword } : {}),
    };
    const pw = effectivePassword(submitted);
    const plan =
      v.isUnlocked && sender.url
        ? planCredentialSave(
            v.items(),
            { pageUrl: sender.url, username, password: pw },
            this.packs.domains,
            { templates: this.templates },
          )
        : null;
    const d = decideSave({
      unlocked: v.isUnlocked,
      offerSave: s.offerSave,
      neverSave: s.neverSave,
      frameUrl: sender.url,
      topUrl: sender.tab?.url,
      frameId: sender.frameId ?? 0,
      submitted,
      plan,
    });
    if (!d.show || tabId === undefined || !page) return { show: false };
    const pending: PendingSave = {
      tabId,
      pageUrl: page.url,
      site: page.site ?? page.host,
      host: page.host,
      username,
      password: pw,
      kind,
      mode: d.mode,
      title: d.mode === "update" ? d.title : (page.site ?? page.host),
      at: this.now(),
      ...(d.mode === "locked" && kind === "change" && !username && req.password
        ? { currentPassword: req.password }
        : {}),
    };
    const all = await this.pendingSaves();
    all[String(tabId)] = pending;
    await browser.storage.session.set({ [PENDING_SAVE_KEY]: all });
    return { show: true };
  }

  /** Remembers the username of a two-step sign-in's first step for this tab and site. */
  async contentStepUsername(username: string, sender: Sender): Promise<boolean> {
    const tabId = sender.tab?.id;
    const page = parsePage(sender.url);
    if (tabId === undefined || !page || !this.frameAllowed(sender)) return false;
    const s = await this.prefs();
    const site = page.site ?? page.host;
    if (!s.offerSave || s.neverSave.some((n) => n === site || n === page.host)) return false;
    const all = await this.stepUsers();
    all[String(tabId)] = { site, username: username.trim(), at: this.now() };
    await browser.storage.session.set({ [STEP_USER_KEY]: all });
    return true;
  }

  private async stepUsers(): Promise<Record<string, StepUser>> {
    const got = (await browser.storage.session.get(STEP_USER_KEY))[STEP_USER_KEY];
    const all = (got ?? {}) as Record<string, StepUser>;
    for (const [k, u] of Object.entries(all))
      if (this.now() - u.at > STEP_USER_TTL_MS) delete all[k];
    return all;
  }

  private async stepUsernameFor(tabId: number, site: string): Promise<string | null> {
    const u = (await this.stepUsers())[String(tabId)];
    return u && u.site === site ? u.username : null;
  }

  /**
   * A change-password form shows no username: the login for this site whose password is the
   * one being replaced, else the site's only login. Null when that is ambiguous.
   */
  private changeFormUsername(pageUrl: string, currentPassword: string): string | null {
    const v = this.current;
    if (!v.isUnlocked) return null;
    const res = matchSite(v.items(), pageUrl, this.packs.domains, { templates: this.templates });
    const logins = res.matches
      .filter((m) => m.autofill)
      .map((m) => {
        const e = this.entry(m.vaultId, m.recordId);
        return loginValues(e.payload, this.templates(e.payload.template.template_id));
      })
      .filter((c) => !!(c.username ?? c.email));
    const same = currentPassword ? logins.filter((c) => c.password === currentPassword) : [];
    const pick = same.length === 1 ? same[0] : logins.length === 1 ? logins[0] : null;
    return pick ? (pick.username ?? pick.email ?? null) : null;
  }

  private async pendingSaves(): Promise<Record<string, PendingSave>> {
    const got = (await browser.storage.session.get(PENDING_SAVE_KEY))[PENDING_SAVE_KEY];
    const all = (got ?? {}) as Record<string, PendingSave>;
    for (const [k, p] of Object.entries(all))
      if (this.now() - p.at > PENDING_SAVE_TTL_MS) delete all[k];
    return all;
  }

  private async storePending(tabId: number, p: PendingSave | null): Promise<void> {
    const all = await this.pendingSaves();
    if (p) all[String(tabId)] = p;
    else delete all[String(tabId)];
    await browser.storage.session.set({ [PENDING_SAVE_KEY]: all });
  }

  /**
   * The pending login for the sender's tab, top frame only. It also shows on another site in
   * the same tab (a sign-in that redirects, e.g. login.microsoftonline.com to office.com):
   * the bar then names the site it was typed on, and it is saved against that page's URL.
   */
  private async pendingFor(sender: Sender): Promise<{ p: PendingSave; crossSite: boolean } | null> {
    const tabId = sender.tab?.id;
    if (tabId === undefined || (sender.frameId ?? 0) !== 0) return null;
    const p = (await this.pendingSaves())[String(tabId)];
    const page = parsePage(sender.url);
    if (!p || !page) return null;
    return { p, crossSite: (page.site ?? page.host) !== p.site };
  }

  /**
   * Plans a login kept while the vault was locked, now that it is unlocked: null when it no
   * longer needs saving (same password as the vault, or the site is now "never save").
   */
  private async planPending(p: PendingSave): Promise<PendingSave | null> {
    const v = this.current;
    if (!v.isUnlocked) return p;
    const s = await this.prefs();
    if (s.neverSave.some((n) => n === p.site || n === p.host)) return null;
    const username =
      p.username ||
      (p.kind === "change" && p.currentPassword
        ? (this.changeFormUsername(p.pageUrl, p.currentPassword) ?? "")
        : "");
    const plan = planCredentialSave(
      v.items(),
      { pageUrl: p.pageUrl, username, password: p.password },
      this.packs.domains,
      { templates: this.templates },
    );
    if (plan.kind === "unchanged") return null;
    const { currentPassword: _cur, awaitingUnlock: _wait, ...rest } = p;
    return {
      ...rest,
      username,
      mode: plan.kind === "update" ? "update" : "save",
      title: plan.kind === "update" ? plan.record.payload.title : p.site,
    };
  }

  /** After an unlock: saves the logins the user asked to save while locked, plans the rest. */
  private async completeLockedSaves(): Promise<void> {
    const all = await this.pendingSaves();
    const locked = Object.entries(all).filter(([, p]) => p.mode === "locked");
    if (!locked.length) return;
    const save: PendingSave[] = [];
    for (const [k, p] of locked) {
      const next = await this.planPending(p);
      if (!next || p.awaitingUnlock) delete all[k];
      else all[k] = next;
      if (next && p.awaitingUnlock) save.push(next);
    }
    await browser.storage.session.set({ [PENDING_SAVE_KEY]: all });
    for (const p of save) await this.savePending(p).catch(() => undefined);
  }

  private async savePending(p: PendingSave): Promise<string | null> {
    const v = this.requireUnlocked();
    const vaultId =
      (await v.personalVaultId()) ??
      (() => {
        throw new EngineError("no_vault");
      })();
    const { recordId } = await saveLogin(v, this.packs, {
      vaultId,
      pageUrl: p.pageUrl,
      username: p.username,
      password: p.password,
    });
    await this.activity();
    return recordId;
  }

  async contentPendingSave(sender: Sender): Promise<PendingSaveView | null> {
    const hit = await this.pendingFor(sender);
    if (!hit) return null;
    let p: PendingSave | null = hit.p;
    const unlocked = this.current.isUnlocked;
    if (unlocked && p.mode === "locked") {
      p = await this.planPending(p);
      await this.storePending(hit.p.tabId, p);
      if (!p) return null;
    }
    return {
      mode: unlocked ? p.mode : "locked",
      title: p.title,
      username: p.username,
      host: p.host,
      kind: p.kind,
      crossSite: hit.crossSite,
    };
  }

  async contentSaveAction(
    action: SaveBarAction,
    sender: Sender,
  ): Promise<{ recordId: string | null; unlock?: boolean }> {
    const hit = await this.pendingFor(sender);
    if (!hit) return { recordId: null };
    const p = hit.p;
    if (action === "dismiss") {
      await this.storePending(p.tabId, null);
      return { recordId: null };
    }
    if (action === "never") {
      await this.storePending(p.tabId, null);
      const s = await this.prefs();
      await this.setSettings({ neverSave: [...new Set([...s.neverSave, p.site])] });
      return { recordId: null };
    }
    if (!this.current.isUnlocked) {
      // Keep it (memory only) until the user unlocks in the popup, then save it.
      await this.storePending(p.tabId, {
        ...p,
        mode: "locked",
        awaitingUnlock: true,
        at: this.now(),
      });
      return { recordId: null, unlock: true };
    }
    await this.storePending(p.tabId, null);
    const next = p.mode === "locked" ? await this.planPending(p) : p;
    if (!next) return { recordId: null };
    return { recordId: await this.savePending(next) };
  }

  contentGenerate(sender: Sender): string {
    if (!this.frameAllowed(sender)) throw new EngineError("cross_origin_iframe");
    return this.generate();
  }

  contentTotp(vaultId: string, recordId: string, sender: Sender): { code: string } {
    if (!this.frameAllowed(sender)) throw new EngineError("cross_origin_iframe");
    const pageUrl = sender.url;
    if (!pageUrl) throw new EngineError("not_http");
    const m = this.siteMatches(pageUrl);
    if (!m.matches.some((x) => x.vaultId === vaultId && x.recordId === recordId)) {
      throw new EngineError("site_mismatch");
    }
    return { code: this.totpCode(vaultId, recordId).code };
  }

  // ------------------------------------------------------------------------------- WebAuthn passkey provider

  private passkeyOriginAllowed(
    sender: Sender,
    rpId: string,
  ): { origin: string; host: string } | null {
    if (!this.frameAllowed(sender)) return null;
    const page = parsePage(sender.url);
    if (!page) return null;
    if (!isRpIdValidForPage(page, rpId)) return null;
    return { origin: page.origin, host: page.host };
  }

  private findMatchingPasskeys(
    rpId: string,
    allowCredentialIds?: string[],
  ): { entry: ItemEntry; fieldId: string; passkey: PasskeyValue }[] {
    const v = this.current;
    if (!v.isUnlocked) return [];
    const allow = allowCredentialIds?.length ? new Set(allowCredentialIds) : null;
    const matches: { entry: ItemEntry; fieldId: string; passkey: PasskeyValue }[] = [];
    for (const entry of v.items()) {
      for (const f of entry.payload.fields) {
        if (f.type !== "passkey" || !f.value) continue;
        // WebAuthn §6.3.3: exact rpId equality required.
        if (!rpIdMatches(rpId, f.value.rp_id)) continue;
        if (allow && !allow.has(f.value.credential_id)) continue;
        matches.push({ entry, fieldId: f.id, passkey: f.value });
      }
    }
    matches.sort(
      (a, b) =>
        Number(b.entry.payload.favorite) - Number(a.entry.payload.favorite) ||
        b.passkey.created_at - a.passkey.created_at,
    );
    return matches;
  }

  /** Lists non-sensitive passkey candidates for the isolated-world user confirmation prompt. */
  async passkeyProviderList(
    req: Extract<ContentRequest, { type: "PASSKEY_LIST" }>,
    sender: Sender,
  ): Promise<PasskeyListResponse> {
    const s = await this.prefs();
    if (!s.passkeyProvider) return { available: false, reason: "disabled", matches: [] };
    if (!this.current.isUnlocked) return { available: false, reason: "locked", matches: [] };
    const ctx = this.passkeyOriginAllowed(sender, req.rpId);
    if (!ctx) return { available: false, reason: "origin_disallowed", matches: [] };

    if (
      req.pubKeyCredParams &&
      req.pubKeyCredParams.length > 0 &&
      !req.pubKeyCredParams.includes(COSE_ALG_ES256)
    ) {
      return { available: false, reason: "unsupported_algorithm", matches: [] };
    }

    if (req.excludeCredentialIds && req.excludeCredentialIds.length > 0) {
      const existing = this.findMatchingPasskeys(req.rpId, req.excludeCredentialIds);
      if (existing.length > 0) {
        return { available: false, reason: "excluded", excluded: true, matches: [] };
      }
    }

    const matches: PasskeyCandidate[] = this.findMatchingPasskeys(
      req.rpId,
      req.allowCredentialIds,
    ).map((m) => ({
      credentialId: m.passkey.credential_id,
      rpId: m.passkey.rp_id,
      userName: m.passkey.user_name,
      ...(m.passkey.user_display_name ? { userDisplayName: m.passkey.user_display_name } : {}),
    }));
    return { available: true, matches };
  }

  /** Creates a WebAuthn ES256 passkey and stores it in the unlocked vault. */
  async passkeyProviderCreate(
    req: Extract<ContentRequest, { type: "PASSKEY_CREATE" }>,
    sender: Sender,
  ): Promise<PasskeyCreateResponse> {
    const s = await this.prefs();
    if (!s.passkeyProvider) return { handled: false, reason: "disabled" };
    const v = this.current;
    if (!v.isUnlocked) return { handled: false, reason: "locked" };
    const ctx = this.passkeyOriginAllowed(sender, req.rpId);
    if (!ctx) return { handled: false, reason: "origin_disallowed" };

    if (
      req.pubKeyCredParams &&
      req.pubKeyCredParams.length > 0 &&
      !req.pubKeyCredParams.includes(COSE_ALG_ES256)
    ) {
      return { handled: false, reason: "unsupported_algorithm" };
    }

    if (req.excludeCredentialIds && req.excludeCredentialIds.length > 0) {
      const excluded = this.findMatchingPasskeys(req.rpId, req.excludeCredentialIds);
      if (excluded.length > 0) {
        return { handled: false, reason: "excluded", error: "InvalidStateError" };
      }
    }

    const vaultId = await v.personalVaultId();
    if (!vaultId) return { handled: false, reason: "no_vault" };

    const { credential, passkey } = await createPasskeyCredential({
      rpId: req.rpId,
      ...(req.rpName ? { rpName: req.rpName } : {}),
      userId: req.userId,
      userName: req.userName,
      ...(req.userDisplayName ? { userDisplayName: req.userDisplayName } : {}),
      challenge: req.challenge,
      origin: ctx.origin,
      ...(req.discoverable !== undefined ? { discoverable: req.discoverable } : {}),
      now: this.now(),
    });

    const template = this.packs.template("liso.login");
    const templateRef = this.packs.templateRef("liso.login");
    if (!template || !templateRef) return { handled: false, reason: "no_template" };

    // Attach to an existing login item for this rpId + username if one exists; else create one.
    const existing = v.items().find((entry) => {
      const item = entry.payload;
      const tpl = this.templates(item.template.template_id);
      const creds = loginValues(item, tpl);
      const userMatch =
        (creds.username && creds.username.toLowerCase() === req.userName.toLowerCase()) ||
        (creds.email && creds.email.toLowerCase() === req.userName.toLowerCase());
      if (!userMatch) return false;
      return item.urls.some((u) => {
        const parsed = parsePage(u.url);
        return parsed ? isRpIdValidForPage(parsed, req.rpId) : false;
      });
    });

    if (existing) {
      const next: ItemRecord = structuredClone(existing.payload);
      const hasPasskeyId = next.fields.some((f) => f.id === "passkey");
      const fieldId = hasPasskeyId ? `pk_${passkey.credential_id.slice(0, 12)}` : "passkey";
      next.fields.push({
        id: fieldId,
        type: "passkey",
        label: "Passkey",
        sensitive: true,
        value: passkey,
      });
      next.updated_at = Math.max(this.now(), existing.payload.updated_at);
      await v.put(existing.vaultId, next);
    } else {
      const item = buildItemFromTemplate({
        template,
        templateRef,
        values: { username: req.userName, url: ctx.origin },
        title: req.rpName || req.rpId,
        url: ctx.origin,
        now: this.now(),
      });
      item.fields.push({
        id: "passkey",
        type: "passkey",
        label: "Passkey",
        sensitive: true,
        value: passkey,
      });
      await v.put(vaultId, item);
    }

    await this.activity();
    return { handled: true, credential };
  }

  /** Signs a WebAuthn assertion using a matching passkey in the unlocked vault. */
  async passkeyProviderGet(
    req: Extract<ContentRequest, { type: "PASSKEY_GET" }>,
    sender: Sender,
  ): Promise<PasskeyGetResponse> {
    const s = await this.prefs();
    if (!s.passkeyProvider) return { handled: false, reason: "disabled" };
    const v = this.current;
    if (!v.isUnlocked) return { handled: false, reason: "locked" };
    const ctx = this.passkeyOriginAllowed(sender, req.rpId);
    if (!ctx) return { handled: false, reason: "origin_disallowed" };

    const matches = this.findMatchingPasskeys(req.rpId, req.allowCredentialIds);
    if (matches.length === 0) return { handled: false, reason: "no_match" };

    const chosen = req.selectedCredentialId
      ? matches.find((m) => m.passkey.credential_id === req.selectedCredentialId)
      : matches[0];
    if (!chosen) return { handled: false, reason: "no_match" };

    const { credential } = await signPasskeyAssertion({
      passkey: chosen.passkey,
      challenge: req.challenge,
      origin: ctx.origin,
      rpId: req.rpId,
    });

    // Synced passkeys keep signCount = 0; no vault write-back needed (supports read-only vaults).
    await this.activity();
    return { handled: true, credential };
  }

  // ------------------------------------------------------------------------------- tabs

  private async activeTab(): Promise<
    { id?: number | undefined; url?: string | undefined } | undefined
  > {
    const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
    return tab;
  }

  async activeTabUrl(): Promise<string | undefined> {
    return (await this.activeTab())?.url;
  }

  /**
   * Popup "fill" button: asks the active tab's top frame to fill this item; when the top frame
   * has no login form, same-site subframes with one get a second round (the background still
   * refuses cross-origin frames per fill request).
   */
  async fillActiveTab(vaultId: string, recordId: string, confirmInsecure?: boolean): Promise<void> {
    const tab = await this.activeTab();
    if (tab?.id === undefined) throw new EngineError("no_tab");
    const msg: TabMessage = {
      type: "tab.fill",
      vaultId,
      recordId,
      ...(confirmInsecure ? { confirmInsecure } : {}),
    };
    const r = (await browser.tabs.sendMessage(tab.id, msg, { frameId: 0 })) as
      | TabFillResult
      | undefined;
    if (!r?.handled)
      await browser.tabs.sendMessage(tab.id, { ...msg, frames: "sub" }).catch(() => undefined);
  }

  /**
   * Keyboard command / context menu: the top frame fills its best match, or hands over to the
   * focused subframe (or, with nothing focused, a same-site subframe with a login form).
   */
  async commandFill(tabId: number, frameId?: number): Promise<void> {
    const msg: TabMessage = { type: "tab.fill" };
    if (frameId !== undefined) {
      await browser.tabs.sendMessage(tabId, msg, { frameId }).catch(() => undefined);
      return;
    }
    const r = (await browser.tabs.sendMessage(tabId, msg, { frameId: 0 }).catch(() => undefined)) as
      | TabFillResult
      | undefined;
    if (r?.handled) return;
    const frames = r?.delegate ?? "sub";
    await browser.tabs.sendMessage(tabId, { ...msg, frames }).catch(() => undefined);
  }

  async commandGenerate(tabId: number, frameId?: number): Promise<void> {
    const msg: TabMessage = { type: "tab.generateAndFill" };
    await browser.tabs
      .sendMessage(tabId, msg, frameId !== undefined ? { frameId } : {})
      .catch(() => undefined);
  }

  /** Values for fields of a given role in an item (used by tests and the detail view). */
  roles(vaultId: string, recordId: string): Map<string, string> {
    const e = this.entry(vaultId, recordId);
    return rolesOf(this.templates(e.payload.template.template_id));
  }
}

function addressText(v: unknown): string | null {
  if (!v || typeof v !== "object") return null;
  const a = v as Record<string, string | undefined>;
  return [a.street1, a.street2, a.city, a.state, a.zip, a.country].filter(Boolean).join(", ");
}

function passkeySummaryText(v: unknown): string | null {
  if (!v || typeof v !== "object") return null;
  const pk = v as Partial<PasskeyValue>;
  const parts = [pk.rp_id, pk.user_name].filter((s): s is string => typeof s === "string" && !!s);
  return parts.length > 0 ? parts.join(" · ") : null;
}
