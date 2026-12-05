// SPDX-License-Identifier: AGPL-3.0-only
/**
 * MAIN-world WebAuthn interceptor for Liso Passkey Provider.
 *
 * Wraps `navigator.credentials.create` and `navigator.credentials.get` when `publicKey` is
 * present and user activation is active, forwards the request to the isolated content script via
 * `window.postMessage` with a per-request nonce, and transparently falls back to the browser's
 * native WebAuthn implementation if Liso is locked, disabled, conditional UI is requested, or no
 * matching passkey exists.
 */

export const PASSKEY_REQ_CHANNEL = "liso-passkey-req";
export const PASSKEY_RES_CHANNEL = "liso-passkey-res";
export const REQUEST_TIMEOUT_MS = 60_000;
const COSE_ALG_ES256 = -7;

interface BridgeResponse {
  channel?: unknown;
  nonce?: unknown;
  handled?: unknown;
  credential?: unknown;
  error?: unknown;
}

/** Cross-realm safe BufferSource -> base64url (checks ArrayBuffer.isView first). */
export function bufferToBase64Url(src: BufferSource): string {
  const bytes = ArrayBuffer.isView(src)
    ? new Uint8Array(src.buffer, src.byteOffset, src.byteLength)
    : new Uint8Array(src);
  let bin = "";
  for (let i = 0; i < bytes.length; i++) {
    bin += String.fromCharCode(bytes[i] as number);
  }
  return btoa(bin).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

function base64UrlToBuffer(text: string): ArrayBuffer {
  const padded = text + "=".repeat((4 - (text.length % 4)) % 4);
  const bin = atob(padded.replaceAll("-", "+").replaceAll("_", "/"));
  const out = new Uint8Array(new ArrayBuffer(bin.length));
  for (let i = 0; i < bin.length; i++) {
    out[i] = bin.charCodeAt(i);
  }
  return out.buffer;
}

function randomNonce(): string {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  let hex = "";
  for (let i = 0; i < bytes.length; i++) {
    hex += (bytes[i] as number).toString(16).padStart(2, "0");
  }
  return hex;
}

function withPrototype<T extends object>(
  ctor: { prototype: object } | undefined,
  props: Record<string, unknown>,
): T {
  const obj = ctor?.prototype ? Object.create(ctor.prototype) : {};
  const descriptors: PropertyDescriptorMap = {};
  for (const [k, v] of Object.entries(props)) {
    descriptors[k] = { value: v, enumerable: true, configurable: true, writable: false };
  }
  Object.defineProperties(obj, descriptors);
  return obj as T;
}

export function buildRegistrationCredential(
  raw: Record<string, unknown>,
  win: Window = window,
): PublicKeyCredential {
  const res = raw.response as Record<string, unknown>;
  const id = String(raw.id);
  const rawId = base64UrlToBuffer(String(raw.rawId ?? id));
  const clientDataJSON = base64UrlToBuffer(String(res.clientDataJSON));
  const attestationObject = base64UrlToBuffer(String(res.attestationObject));
  const authenticatorData =
    typeof res.authenticatorData === "string" ? base64UrlToBuffer(res.authenticatorData) : null;
  const publicKey = typeof res.publicKey === "string" ? base64UrlToBuffer(res.publicKey) : null;
  const publicKeyAlgorithm =
    typeof res.publicKeyAlgorithm === "number" ? res.publicKeyAlgorithm : COSE_ALG_ES256;
  const transports = Array.isArray(res.transports)
    ? (res.transports as string[])
    : ["internal", "hybrid"];

  const g = win as unknown as {
    PublicKeyCredential?: { prototype: object };
    AuthenticatorAttestationResponse?: { prototype: object };
  };

  const responseObj = withPrototype<AuthenticatorAttestationResponse>(
    g.AuthenticatorAttestationResponse,
    {
      clientDataJSON,
      attestationObject,
      getTransports: () => [...transports],
      getAuthenticatorData: () => authenticatorData,
      getPublicKey: () => publicKey,
      getPublicKeyAlgorithm: () => publicKeyAlgorithm,
    },
  );

  return withPrototype<PublicKeyCredential>(g.PublicKeyCredential, {
    id,
    rawId,
    type: "public-key",
    authenticatorAttachment: "platform",
    response: responseObj,
    getClientExtensionResults: () => ({}),
    toJSON: () => raw,
  });
}

export function buildAssertionCredential(
  raw: Record<string, unknown>,
  win: Window = window,
): PublicKeyCredential {
  const res = raw.response as Record<string, unknown>;
  const id = String(raw.id);
  const rawId = base64UrlToBuffer(String(raw.rawId ?? id));
  const clientDataJSON = base64UrlToBuffer(String(res.clientDataJSON));
  const authenticatorData = base64UrlToBuffer(String(res.authenticatorData));
  const signature = base64UrlToBuffer(String(res.signature));
  const userHandle =
    typeof res.userHandle === "string" && res.userHandle.length > 0
      ? base64UrlToBuffer(res.userHandle)
      : null;

  const g = win as unknown as {
    PublicKeyCredential?: { prototype: object };
    AuthenticatorAssertionResponse?: { prototype: object };
  };

  const responseObj = withPrototype<AuthenticatorAssertionResponse>(
    g.AuthenticatorAssertionResponse,
    {
      clientDataJSON,
      authenticatorData,
      signature,
      userHandle,
    },
  );

  return withPrototype<PublicKeyCredential>(g.PublicKeyCredential, {
    id,
    rawId,
    type: "public-key",
    authenticatorAttachment: "platform",
    response: responseObj,
    getClientExtensionResults: () => ({}),
    toJSON: () => raw,
  });
}

function hasActiveUserGesture(win: Window): boolean {
  const ua = (win.navigator as { userActivation?: { isActive?: boolean } } | undefined)
    ?.userActivation;
  return ua?.isActive === true;
}

/**
 * Installs the WebAuthn interceptor on `win.navigator.credentials`.
 * Safe to call multiple times (idempotent via a non-enumerable marker).
 */
export function installPasskeyInterceptor(win: Window = window): void {
  const creds = win.navigator?.credentials;
  if (!creds || typeof creds.create !== "function" || typeof creds.get !== "function") return;
  const marker = "__lisoPasskeyInstalled";
  if ((creds as unknown as Record<string, unknown>)[marker]) return;
  try {
    Object.defineProperty(creds, marker, { value: true, configurable: false });
  } catch {
    return;
  }

  const origCreate = creds.create.bind(creds);
  const origGet = creds.get.bind(creds);

  const askIsolated = (
    op: "create" | "get",
    payload: Record<string, unknown>,
  ): Promise<{ handled: boolean; credential?: Record<string, unknown>; error?: string }> => {
    return new Promise((resolve) => {
      const nonce = randomNonce();
      let settled = false;
      const done = (result: {
        handled: boolean;
        credential?: Record<string, unknown>;
        error?: string;
      }) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        win.removeEventListener("message", onMessage);
        resolve(result);
      };
      const onMessage = (event: MessageEvent) => {
        if (event.source !== win || event.origin !== win.location.origin) return;
        const data = event.data as BridgeResponse | null;
        if (!data || data.channel !== PASSKEY_RES_CHANNEL || data.nonce !== nonce) return;
        if (data.handled === true && data.credential && typeof data.credential === "object") {
          done({ handled: true, credential: data.credential as Record<string, unknown> });
        } else if (typeof data.error === "string" && data.error) {
          done({ handled: false, error: data.error });
        } else {
          done({ handled: false });
        }
      };
      const timer = setTimeout(() => done({ handled: false }), REQUEST_TIMEOUT_MS);
      win.addEventListener("message", onMessage);
      win.postMessage({ channel: PASSKEY_REQ_CHANNEL, nonce, op, payload }, win.location.origin);
    });
  };

  creds.create = async function create(
    options?: CredentialCreationOptions,
  ): Promise<Credential | null> {
    const pk = options?.publicKey;
    if (!pk || !hasActiveUserGesture(win)) return origCreate(options);

    // Only intercept if pubKeyCredParams is empty or includes ES256 (-7).
    const algs = pk.pubKeyCredParams?.map((p) => p.alg) ?? [];
    if (algs.length > 0 && !algs.includes(COSE_ALG_ES256)) {
      return origCreate(options);
    }

    try {
      const rpId = pk.rp?.id || win.location.hostname;
      const excludeCredentialIds = pk.excludeCredentials?.map((c) => bufferToBase64Url(c.id));
      const payload: Record<string, unknown> = {
        rpId,
        ...(pk.rp?.name ? { rpName: pk.rp.name } : {}),
        userId: bufferToBase64Url(pk.user.id),
        userName: pk.user.name,
        ...(pk.user.displayName ? { userDisplayName: pk.user.displayName } : {}),
        challenge: bufferToBase64Url(pk.challenge),
        discoverable: pk.authenticatorSelection?.residentKey !== "discouraged",
        ...(algs.length > 0 ? { pubKeyCredParams: algs } : {}),
        ...(excludeCredentialIds && excludeCredentialIds.length > 0
          ? { excludeCredentialIds }
          : {}),
      };
      const res = await askIsolated("create", payload);
      if (res.error === "InvalidStateError") {
        throw new DOMException("The authenticator was previously registered.", "InvalidStateError");
      }
      if (res.handled && res.credential) {
        return buildRegistrationCredential(res.credential, win);
      }
    } catch (err) {
      if (err instanceof DOMException && err.name === "InvalidStateError") throw err;
      // Fall back to native WebAuthn on any serialization/bridge error.
    }
    return origCreate(options);
  };

  creds.get = async function get(options?: CredentialRequestOptions): Promise<Credential | null> {
    const pk = options?.publicKey;
    // Never intercept conditional UI (auto-resolve loop) or non-user-activated background calls.
    if (!pk || options?.mediation === "conditional" || !hasActiveUserGesture(win)) {
      return origGet(options);
    }
    try {
      const rpId = pk.rpId || win.location.hostname;
      const allowCredentialIds = pk.allowCredentials?.map((c) => bufferToBase64Url(c.id));
      const payload: Record<string, unknown> = {
        rpId,
        challenge: bufferToBase64Url(pk.challenge),
        ...(allowCredentialIds && allowCredentialIds.length > 0 ? { allowCredentialIds } : {}),
      };
      const res = await askIsolated("get", payload);
      if (res.handled && res.credential) {
        return buildAssertionCredential(res.credential, win);
      }
    } catch {
      // Fall back to native WebAuthn on any serialization/bridge error.
    }
    return origGet(options);
  };
}
