// SPDX-License-Identifier: AGPL-3.0-only
import type { Hono } from "hono";
import type { AppEnv, Ctx } from "../lib/http.ts";
import { SEND_ID_RE } from "./sends.ts";

function randomNonce(): string {
  const bytes = new Uint8Array(16);
  crypto.getRandomValues(bytes);
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
}

function setViewerSecurityHeaders(c: Ctx, nonce: string): void {
  c.header("Cache-Control", "no-store");
  c.header("Referrer-Policy", "no-referrer");
  c.header("X-Content-Type-Options", "nosniff");
  c.header("X-Frame-Options", "DENY");
  c.header(
    "Content-Security-Policy",
    `default-src 'none'; script-src 'nonce-${nonce}'; style-src 'nonce-${nonce}'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`,
  );
}

const VIEWER_CSS = `
:root {
  color-scheme: light dark;
  --bg: #f6f7f9;
  --card: #ffffff;
  --border: #e2e6ec;
  --text: #111827;
  --muted: #6b7280;
  --accent: #2563eb;
  --accent-hover: #1d4ed8;
  --danger-bg: #fef2f2;
  --danger-border: #fecaca;
  --danger-text: #991b1b;
  --warn-bg: #fffbeb;
  --warn-border: #fde68a;
  --warn-text: #92400e;
  --ok-bg: #ecfdf5;
  --ok-border: #a7f3d0;
  --ok-text: #065f46;
  --code-bg: #f3f4f6;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #0b0e14;
    --card: #131822;
    --border: #242c3c;
    --text: #f3f4f6;
    --muted: #9ca3af;
    --accent: #3b82f6;
    --accent-hover: #60a5fa;
    --danger-bg: #2a1215;
    --danger-border: #5c1d24;
    --danger-text: #fca5a5;
    --warn-bg: #291e09;
    --warn-border: #5c4312;
    --warn-text: #fcd34d;
    --ok-bg: #0b261d;
    --ok-border: #14533e;
    --ok-text: #6ee7b7;
    --code-bg: #1b2230;
  }
}
* { box-sizing: border-box; }
body {
  margin: 0;
  min-height: 100vh;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 24px 16px;
  background: var(--bg);
  color: var(--text);
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
  line-height: 1.5;
}
.card {
  width: 100%;
  max-width: 540px;
  background: var(--card);
  border: 1px solid var(--border);
  border-radius: 14px;
  padding: 28px;
  box-shadow: 0 8px 30px rgba(0, 0, 0, 0.08);
}
.brand {
  display: flex;
  align-items: center;
  gap: 10px;
  margin-bottom: 16px;
}
.brand-badge {
  width: 32px;
  height: 32px;
  border-radius: 8px;
  background: var(--accent);
  color: #fff;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  font-weight: 700;
  font-size: 16px;
}
h1 {
  margin: 0;
  font-size: 20px;
  font-weight: 650;
  letter-spacing: -0.01em;
}
.subtitle {
  margin: 2px 0 0;
  font-size: 13px;
  color: var(--muted);
}
.meta-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(140px, 1fr));
  gap: 10px;
  margin: 18px 0;
}
.meta-item {
  border: 1px solid var(--border);
  border-radius: 10px;
  padding: 10px 12px;
  background: var(--bg);
}
.meta-label {
  font-size: 11px;
  text-transform: uppercase;
  letter-spacing: 0.04em;
  color: var(--muted);
}
.meta-value {
  font-size: 14px;
  font-weight: 600;
  margin-top: 2px;
}
.banner {
  border-radius: 10px;
  padding: 12px 14px;
  font-size: 13px;
  margin: 14px 0;
  border: 1px solid transparent;
}
.banner-warn { background: var(--warn-bg); border-color: var(--warn-border); color: var(--warn-text); }
.banner-danger { background: var(--danger-bg); border-color: var(--danger-border); color: var(--danger-text); }
.banner-ok { background: var(--ok-bg); border-color: var(--ok-border); color: var(--ok-text); }
.field { margin: 14px 0; }
label { display: block; font-size: 13px; font-weight: 550; margin-bottom: 6px; }
input[type="password"] {
  width: 100%;
  padding: 10px 12px;
  border-radius: 8px;
  border: 1px solid var(--border);
  background: var(--bg);
  color: var(--text);
  font-size: 14px;
}
.actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 16px;
}
button {
  appearance: none;
  border: 1px solid transparent;
  border-radius: 8px;
  padding: 10px 16px;
  font-size: 14px;
  font-weight: 600;
  cursor: pointer;
  transition: background 0.15s ease, border-color 0.15s ease, opacity 0.15s ease;
}
button:disabled { opacity: 0.55; cursor: not-allowed; }
.btn-primary { background: var(--accent); color: #fff; }
.btn-primary:hover:not(:disabled) { background: var(--accent-hover); }
.btn-secondary { background: transparent; border-color: var(--border); color: var(--text); }
.btn-secondary:hover:not(:disabled) { background: var(--code-bg); }
.divider {
  border: 0;
  border-top: 1px solid var(--border);
  margin: 22px 0 16px;
}
.cli-box {
  background: var(--code-bg);
  border: 1px solid var(--border);
  border-radius: 8px;
  padding: 10px 12px;
  font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
  font-size: 12px;
  overflow-x: auto;
  word-break: break-all;
}
.secret-box {
  background: var(--code-bg);
  border: 1px solid var(--border);
  border-radius: 10px;
  padding: 14px;
  margin-top: 12px;
  white-space: pre-wrap;
  word-break: break-word;
  font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
  font-size: 13px;
}
.result-title {
  margin: 0 0 8px;
  font-size: 16px;
}
.footer {
  margin-top: 20px;
  font-size: 12px;
  color: var(--muted);
}
.hidden { display: none !important; }
`;

// NOTE: Never interpolate server-side request data into this script or HTML.
// All dynamic values (send ID, #k= fragment) are parsed strictly client-side.
const VIEWER_SCRIPT = `
(() => {
  const SEND_ID_RE = /^[A-Za-z0-9_-]{8,64}$/;
  const AAD_STR = "liso.send.v1";
  const MAX_ARGON2_MEM_KIB = 262144;
  const MAX_ARGON2_ITERS = 10;

  const $ = (id) => document.getElementById(id);
  const elStatus = $("status-banner");
  const elKeyWarn = $("key-warning");
  const elMeta = $("meta-section");
  const elExpires = $("meta-expires");
  const elViews = $("meta-views");
  const elLock = $("meta-lock");
  const elPwWrap = $("pw-wrap");
  const elPwInput = $("pw-input");
  const elRevealBtn = $("reveal-btn");
  const elClaimRawBtn = $("claim-raw-btn");
  const elResult = $("result-section");
  const elResultTitle = $("result-title");
  const elResultText = $("result-text");
  const elResultNotes = $("result-notes");
  const elCopySecretBtn = $("copy-secret-btn");
  const elCliCmd = $("cli-cmd");
  const elCopyCliBtn = $("copy-cli-btn");

  const pathSegments = window.location.pathname.split("/").filter(Boolean);
  const sendId = pathSegments.length ? pathSegments[pathSegments.length - 1] : "";
  const fullUrl = window.location.href;
  const hashParams = new URLSearchParams(window.location.hash.replace(/^#/, ""));
  const linkKeyB64 = (hashParams.get("k") || "").trim();

  let currentMeta = null;
  let decryptedText = "";

  function showBanner(el, kind, msg) {
    el.className = "banner banner-" + kind;
    el.textContent = msg;
    el.classList.remove("hidden");
  }

  function hideEl(el) {
    el.classList.add("hidden");
  }

  function fromBase64Url(str) {
    const pad = "=".repeat((4 - (str.length % 4)) % 4);
    const b64 = (str + pad).replace(/-/g, "+").replace(/_/g, "/");
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }

  function wipe(buf) {
    if (buf && typeof buf.fill === "function") buf.fill(0);
  }

  function formatExpiry(ms) {
    const diff = ms - Date.now();
    if (diff <= 0) return "Expired";
    const mins = Math.floor(diff / 60000);
    const hrs = Math.floor(mins / 60);
    const days = Math.floor(hrs / 24);
    if (days >= 1) return "In " + days + "d " + (hrs % 24) + "h";
    if (hrs >= 1) return "In " + hrs + "h " + (mins % 60) + "m";
    return "In " + Math.max(1, mins) + "m";
  }

  function formatViews(meta) {
    if (meta.max_views === null || meta.max_views === undefined) return "Unlimited";
    if (meta.remaining_views === 1) return "1 left (burns on open)";
    return meta.remaining_views + " of " + meta.max_views + " left";
  }

  function shellQuote(s) {
    return "'" + s.replace(/'/g, "'\\''") + "'";
  }

  async function hkdfSha256(ikm, infoStr) {
    const te = new TextEncoder();
    const baseKey = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
    const bits = await crypto.subtle.deriveBits(
      { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(0), info: te.encode(infoStr) },
      baseKey,
      256,
    );
    return new Uint8Array(bits);
  }

  async function decryptWithSodium(sodium, ciphertextB64, keyB64, password) {
    if (sodium.ready) await sodium.ready;
    const linkKey = fromBase64Url(keyB64);
    if (linkKey.length !== 32) {
      wipe(linkKey);
      throw new Error("Invalid send key length.");
    }
    let pwKey = null;
    let ikm = null;
    let encKey = null;
    try {
      const envJson = new TextDecoder().decode(fromBase64Url(ciphertextB64.trim()));
      const env = JSON.parse(envJson);
      if (!env || env.v !== 1 || typeof env.n !== "string" || typeof env.ct !== "string") {
        throw new Error("Malformed send envelope.");
      }
      const nonce = fromBase64Url(env.n);
      const ct = fromBase64Url(env.ct);
      let keyToUse = linkKey;
      if (env.pw === true) {
        if (!password) throw new Error("Passphrase required to decrypt this Send.");
        const memKib = Math.trunc(Number(env.m));
        const iterations = Math.trunc(Number(env.t));
        const parallelism = env.p !== undefined ? Math.trunc(Number(env.p)) : 1;
        if (
          typeof env.salt !== "string" ||
          !Number.isFinite(memKib) ||
          !Number.isFinite(iterations) ||
          memKib < 8 ||
          memKib > MAX_ARGON2_MEM_KIB ||
          iterations < 1 ||
          iterations > MAX_ARGON2_ITERS ||
          parallelism < 1
        ) {
          throw new Error("Unsupported send KDF parameters.");
        }
        const salt = fromBase64Url(env.salt);
        pwKey = sodium.crypto_pwhash(
          32,
          password,
          salt,
          iterations,
          memKib * 1024,
          sodium.crypto_pwhash_ALG_ARGON2ID13,
        );
        ikm = new Uint8Array(linkKey.length + pwKey.length);
        ikm.set(linkKey, 0);
        ikm.set(pwKey, linkKey.length);
        encKey = await hkdfSha256(ikm, AAD_STR);
        keyToUse = encKey;
      }
      const aad = new TextEncoder().encode(AAD_STR);
      const pt = sodium.crypto_aead_xchacha20poly1305_ietf_decrypt(null, ct, aad, nonce, keyToUse);
      return JSON.parse(new TextDecoder().decode(pt));
    } finally {
      wipe(linkKey);
      wipe(pwKey);
      wipe(ikm);
      wipe(encKey);
    }
  }

  async function copyText(text, btn, label) {
    try {
      await navigator.clipboard.writeText(text);
      const prev = btn.textContent;
      btn.textContent = label || "Copied";
      setTimeout(() => { btn.textContent = prev; }, 1800);
    } catch {
      showBanner(elStatus, "warn", "Clipboard access denied; copy manually.");
    }
  }

  function setupCliBox() {
    const cli = "liso send open " + shellQuote(fullUrl);
    elCliCmd.textContent = cli;
    elCopyCliBtn.addEventListener("click", () => copyText(cli, elCopyCliBtn, "Copied CLI command"));
  }

  async function loadMeta() {
    if (!SEND_ID_RE.test(sendId)) {
      showBanner(elStatus, "danger", "Invalid Send link.");
      return;
    }
    if (!linkKeyB64) {
      showBanner(
        elKeyWarn,
        "warn",
        "Decryption key (#k=...) is missing from the URL fragment. Ask the sender for the complete link.",
      );
    }
    try {
      const res = await fetch("/v1/sends/" + encodeURIComponent(sendId) + "/meta", {
        method: "GET",
        cache: "no-store",
        credentials: "omit",
      });
      if (res.status === 404) {
        showBanner(elStatus, "danger", "This Send has expired, reached its view limit, or does not exist.");
        return;
      }
      if (!res.ok) {
        showBanner(elStatus, "danger", "Could not load Send metadata (HTTP " + res.status + ").");
        return;
      }
      currentMeta = await res.json();
      elExpires.textContent = formatExpiry(currentMeta.expires_at);
      elViews.textContent = formatViews(currentMeta);
      elLock.textContent = currentMeta.has_password ? "Passphrase + Key" : "Link Key Only";
      elMeta.classList.remove("hidden");
      if (currentMeta.has_password) {
        elPwWrap.classList.remove("hidden");
      }
      elRevealBtn.disabled = false;
      hideEl(elStatus);
    } catch {
      showBanner(elStatus, "danger", "Network error while checking Send status.");
    }
  }

  async function claimAndReveal(rawOnly) {
    if (!currentMeta) return;
    const sodium = window.__LISO_SODIUM__;
    if (!rawOnly && !sodium) {
      showBanner(
        elStatus,
        "warn",
        "In-browser libsodium decryption is not bundled on this server. No view was consumed. Use the Liso App or CLI command below to open safely, or claim the encrypted envelope for offline decryption.",
      );
      elClaimRawBtn.classList.remove("hidden");
      return;
    }
    if (!rawOnly && !linkKeyB64) {
      showBanner(elStatus, "danger", "Cannot decrypt without the #k= key in the URL fragment.");
      return;
    }
    const password = currentMeta.has_password ? elPwInput.value : "";
    if (!rawOnly && currentMeta.has_password && !password) {
      showBanner(elStatus, "warn", "Enter the passphrase before revealing this Send.");
      elPwInput.focus();
      return;
    }
    elRevealBtn.disabled = true;
    elClaimRawBtn.disabled = true;
    try {
      const res = await fetch("/v1/sends/" + encodeURIComponent(sendId) + "/claim", {
        method: "POST",
        cache: "no-store",
        credentials: "omit",
      });
      if (res.status === 404) {
        showBanner(elStatus, "danger", "This Send has already been burned or expired.");
        return;
      }
      if (!res.ok) {
        showBanner(elStatus, "danger", "Failed to claim Send (HTTP " + res.status + ").");
        elRevealBtn.disabled = false;
        elClaimRawBtn.disabled = false;
        return;
      }
      const claimed = await res.json();
      // Scrub #k= from browser history once claimed.
      if (window.location.hash) {
        try { window.history.replaceState(null, "", window.location.pathname); } catch {}
      }
      if (rawOnly) {
        decryptedText = claimed.ciphertext;
        elResultTitle.textContent = "Encrypted Send Envelope (liso.send.v1)";
        elResultText.textContent = claimed.ciphertext;
        hideEl(elResultNotes);
        elResult.classList.remove("hidden");
        showBanner(elStatus, "ok", "Encrypted envelope claimed. Decrypt offline with Liso.");
        return;
      }
      const payload = await decryptWithSodium(sodium, claimed.ciphertext, linkKeyB64, password);
      decryptedText = payload.text || "";
      elResultTitle.textContent = payload.title || "Decrypted Secret";
      elResultText.textContent = decryptedText;
      if (payload.notes) {
        elResultNotes.textContent = payload.notes;
        elResultNotes.classList.remove("hidden");
      } else {
        hideEl(elResultNotes);
      }
      elResult.classList.remove("hidden");
      showBanner(elStatus, "ok", "Secret decrypted locally in your browser.");
    } catch (err) {
      showBanner(elStatus, "danger", err instanceof Error ? err.message : "Decryption failed.");
    }
  }

  elRevealBtn.addEventListener("click", () => claimAndReveal(false));
  elClaimRawBtn.addEventListener("click", () => claimAndReveal(true));
  elCopySecretBtn.addEventListener("click", () => copyText(decryptedText, elCopySecretBtn, "Copied"));

  setupCliBox();
  loadMeta();
})();
`;

function renderViewerHtml(nonce: string): string {
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="referrer" content="no-referrer">
  <meta name="robots" content="noindex, nofollow, noarchive">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="Liso Send">
  <meta property="og:title" content="Liso Send — End-to-End Encrypted Secret">
  <meta property="og:description" content="Open this zero-knowledge link to decrypt and view the shared secret locally in your browser. The decryption key never leaves your device.">
  <meta name="twitter:card" content="summary">
  <meta name="twitter:title" content="Liso Send — End-to-End Encrypted Secret">
  <meta name="twitter:description" content="Open this zero-knowledge link to decrypt and view the shared secret locally in your browser.">
  <title>Liso Send — End-to-End Encrypted Secret</title>
  <style nonce="${nonce}">${VIEWER_CSS}</style>
</head>
<body>
  <main class="card">
    <div class="brand">
      <div class="brand-badge" aria-hidden="true">L</div>
      <div>
        <h1>Liso Send</h1>
        <p class="subtitle">Zero-knowledge encrypted secret</p>
      </div>
    </div>

    <div id="key-warning" class="banner banner-warn hidden" role="alert"></div>
    <div id="status-banner" class="banner banner-warn" role="status">Checking Send status…</div>

    <section id="meta-section" class="hidden" aria-label="Send metadata">
      <div class="meta-grid">
        <div class="meta-item">
          <div class="meta-label">Expires</div>
          <div id="meta-expires" class="meta-value">—</div>
        </div>
        <div class="meta-item">
          <div class="meta-label">Views</div>
          <div id="meta-views" class="meta-value">—</div>
        </div>
        <div class="meta-item">
          <div class="meta-label">Protection</div>
          <div id="meta-lock" class="meta-value">—</div>
        </div>
      </div>

      <div id="pw-wrap" class="field hidden">
        <label for="pw-input">Passphrase</label>
        <input id="pw-input" type="password" autocomplete="off" placeholder="Enter passphrase from sender">
      </div>

      <div class="actions">
        <button id="reveal-btn" class="btn-primary" type="button" disabled>Reveal Secret</button>
        <button id="claim-raw-btn" class="btn-secondary hidden" type="button">Claim Encrypted Envelope</button>
      </div>
    </section>

    <section id="result-section" class="hidden" aria-label="Decrypted content">
      <hr class="divider">
      <h2 id="result-title" class="result-title"></h2>
      <div id="result-text" class="secret-box"></div>
      <div id="result-notes" class="secret-box hidden"></div>
      <div class="actions">
        <button id="copy-secret-btn" class="btn-secondary" type="button">Copy Secret</button>
      </div>
    </section>

    <hr class="divider">
    <section aria-label="Open in Liso App or CLI">
      <label for="cli-cmd">Open in Liso App / CLI</label>
      <div id="cli-cmd" class="cli-box"></div>
      <div class="actions">
        <button id="copy-cli-btn" class="btn-secondary" type="button">Copy CLI Command</button>
      </div>
    </section>

    <p class="footer">
      End-to-end encrypted. The decryption key in <code>#k=</code> never leaves your device.
    </p>
  </main>
  <script nonce="${nonce}">${VIEWER_SCRIPT}</script>
</body>
</html>`;
}

function renderNotFoundHtml(nonce: string): string {
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="referrer" content="no-referrer">
  <meta name="robots" content="noindex, nofollow, noarchive">
  <title>Liso Send — Not Found</title>
  <style nonce="${nonce}">${VIEWER_CSS}</style>
</head>
<body>
  <main class="card">
    <div class="brand">
      <div class="brand-badge" aria-hidden="true">L</div>
      <div>
        <h1>Liso Send</h1>
        <p class="subtitle">Zero-knowledge encrypted secret</p>
      </div>
    </div>
    <div class="banner banner-danger" role="alert">
      This Send link is invalid, expired, or has already been burned.
    </div>
  </main>
</body>
</html>`;
}

/**
 * Zero-knowledge browser viewer for Liso Send (`GET /send/:id`).
 *
 * Serves a static HTML shell that never queries D1, never increments views, and never reflects
 * path parameters into HTML. The browser fetches `/v1/sends/:id/meta` first and only claims
 * via `POST /v1/sends/:id/claim` upon explicit user interaction.
 */
export function registerSendViewerRoutes(app: Hono<AppEnv>): void {
  app.get("/send/:id", (c) => {
    const id = c.req.param("id") ?? "";
    const nonce = randomNonce();
    setViewerSecurityHeaders(c, nonce);
    if (!SEND_ID_RE.test(id)) {
      return c.html(renderNotFoundHtml(nonce), 404);
    }
    return c.html(renderViewerHtml(nonce), 200);
  });
}
