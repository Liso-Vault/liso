// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Isolated-world WebAuthn passkey bridge running at `document_start`.
 *
 * Receives `liso-passkey-req` messages from the MAIN-world interceptor, verifies availability
 * with the background via `PASSKEY_LIST`, presents a closed-ShadowRoot user confirmation prompt
 * (requiring a trusted click so a malicious page calling `window.postMessage` directly can NEVER
 * silently sign assertions or create passkeys), and only then dispatches `PASSKEY_CREATE` or
 * `PASSKEY_GET`.
 */
import { t } from "../lib/i18n.ts";
import type {
  ContentRequest,
  PasskeyCandidate,
  PasskeyCreateResponse,
  PasskeyGetResponse,
  PasskeyListResponse,
  Response,
} from "../lib/messages.ts";
import { clear, h } from "../ui/dom.ts";
import { PASSKEY_REQ_CHANNEL, PASSKEY_RES_CHANNEL, REQUEST_TIMEOUT_MS } from "./passkey-inject.ts";

/**
 * The prompt closes (as a cancel) a little before the page-side wrapper gives up and falls back
 * to the browser: an approval after that would create a passkey the site never receives.
 */
export const PROMPT_TIMEOUT_MS = REQUEST_TIMEOUT_MS - 5_000;

import { ClickGuard, createIsolatedHost, mountHost } from "./ui.ts";

export interface PasskeyBridgeTransport {
  send<T>(req: ContentRequest): Promise<Response<T>>;
}

export type PasskeyPromptResult = { approved: true; credentialId?: string } | { approved: false };

export type PasskeyPromptFn = (opts: {
  mode: "create" | "get";
  rpId: string;
  userName?: string;
  candidates?: PasskeyCandidate[];
}) => Promise<PasskeyPromptResult>;

/**
 * Displays a fixed top-right confirmation card in a CLOSED ShadowRoot.
 * Only `e.isTrusted` clicks on the Approve/Cancel/account buttons resolve the prompt.
 */
export function showPasskeyPrompt(
  opts: {
    mode: "create" | "get";
    rpId: string;
    userName?: string;
    candidates?: PasskeyCandidate[];
  },
  doc: Document = document,
): Promise<PasskeyPromptResult> {
  return new Promise((resolve) => {
    if (!doc.documentElement) {
      resolve({ approved: false });
      return;
    }
    const { host, root } = createIsolatedHost(doc);
    host.style.setProperty("position", "fixed", "important");
    host.style.setProperty("top", "16px", "important");
    host.style.setProperty("right", "16px", "important");
    host.style.setProperty("left", "auto", "important");
    host.style.setProperty("width", "320px", "important");
    host.style.setProperty("max-width", "calc(100vw - 32px)", "important");

    let settled = false;
    // Same clickjacking defence as the inline menu: an approving click only counts once the
    // prompt has been visible and unobstructed for ARM_DELAY_MS, so a click aimed at the page
    // (or an overlay) cannot approve a prompt that just appeared under the pointer.
    let guard: ClickGuard | null = null;
    const expiry = setTimeout(() => finish({ approved: false }), PROMPT_TIMEOUT_MS);
    const finish = (result: PasskeyPromptResult) => {
      clearTimeout(expiry);
      guard?.detach();
      guard = null;
      if (settled) return;
      settled = true;
      doc.removeEventListener("keydown", onKey, true);
      clear(root);
      host.remove();
      resolve(result);
    };

    const onKey = (e: KeyboardEvent) => {
      if (e.isTrusted && e.key === "Escape") finish({ approved: false });
    };
    doc.addEventListener("keydown", onKey, true);

    const head = h(
      "div",
      { class: "head" },
      h("span", { class: "dot" }),
      h("span", { text: t("extName") }),
    );
    const titleText =
      opts.mode === "create"
        ? t("passkeyPromptCreate", [opts.rpId])
        : t("passkeyPromptGet", [opts.rpId]);
    const body = h("div", { class: "msg" }, h("div", { class: "title", text: titleText }));

    const panel = h(
      "div",
      { class: "panel", attrs: { role: "dialog", "aria-label": titleText } },
      head,
      body,
    );

    if (opts.mode === "get" && opts.candidates && opts.candidates.length > 1) {
      for (const c of opts.candidates) {
        const btn = h(
          "button",
          {
            class: "item",
            type: "button",
            on: {
              click: (e) => {
                if (!e.isTrusted || !guard?.allows(e)) return;
                finish({ approved: true, credentialId: c.credentialId });
              },
            },
          },
          h("span", { class: "title", text: c.userDisplayName || c.userName }),
          ...(c.userDisplayName && c.userDisplayName !== c.userName
            ? [h("span", { class: "sub", text: c.userName })]
            : []),
        );
        panel.append(btn);
      }
      panel.append(
        h(
          "div",
          { class: "row" },
          h("button", {
            class: "btn",
            type: "button",
            text: t("actionCancel"),
            on: {
              click: (e) => {
                if (!e.isTrusted) return;
                finish({ approved: false });
              },
            },
          }),
        ),
      );
    } else {
      const subText =
        opts.mode === "create"
          ? opts.userName
          : (opts.candidates?.[0]?.userName ?? opts.candidates?.[0]?.userDisplayName);
      if (subText) body.append(h("div", { class: "sub", text: subText }));
      const selectedId = opts.candidates?.[0]?.credentialId;
      panel.append(
        h(
          "div",
          { class: "row" },
          h("button", {
            class: "btn",
            type: "button",
            text: t("actionCancel"),
            on: {
              click: (e) => {
                if (!e.isTrusted) return;
                finish({ approved: false });
              },
            },
          }),
          h("button", {
            class: "btn primary",
            type: "button",
            text: t("actionApprove"),
            on: {
              click: (e) => {
                if (!e.isTrusted || !guard?.allows(e)) return;
                finish({ approved: true, ...(selectedId ? { credentialId: selectedId } : {}) });
              },
            },
          }),
        ),
      );
    }

    root.append(panel);
    mountHost(host, doc);
    guard = new ClickGuard(host, doc.defaultView ?? window);
    guard.attach();
  });
}

export class PasskeyBridge {
  private listener: ((e: MessageEvent) => void) | null = null;
  private busy = false;

  constructor(
    private readonly transport: PasskeyBridgeTransport,
    private readonly win: Window = window,
    private readonly prompt: PasskeyPromptFn = (opts) => showPasskeyPrompt(opts, win.document),
  ) {}

  start(): void {
    if (this.listener) return;
    this.listener = (e: MessageEvent) => void this.onMessage(e);
    this.win.addEventListener("message", this.listener);
  }

  stop(): void {
    if (!this.listener) return;
    this.win.removeEventListener("message", this.listener);
    this.listener = null;
  }

  private reply(nonce: string, handled: boolean, extra?: { credential?: unknown; error?: string }) {
    this.win.postMessage(
      {
        channel: PASSKEY_RES_CHANNEL,
        nonce,
        handled,
        ...(extra?.credential !== undefined ? { credential: extra.credential } : {}),
        ...(extra?.error ? { error: extra.error } : {}),
      },
      this.win.location.origin,
    );
  }

  private async onMessage(event: MessageEvent): Promise<void> {
    if (event.source !== this.win || event.origin !== this.win.location.origin) return;
    const data = event.data as {
      channel?: unknown;
      nonce?: unknown;
      op?: unknown;
      payload?: Record<string, unknown>;
    } | null;
    if (
      !data ||
      data.channel !== PASSKEY_REQ_CHANNEL ||
      typeof data.nonce !== "string" ||
      !data.nonce ||
      !data.payload ||
      typeof data.payload !== "object"
    ) {
      return;
    }
    const { nonce, op, payload } = data;
    if (this.busy) {
      this.reply(nonce, false);
      return;
    }
    this.busy = true;
    try {
      const rpId = String(payload.rpId ?? "");
      if (op === "create") {
        const pubKeyCredParams = Array.isArray(payload.pubKeyCredParams)
          ? (payload.pubKeyCredParams as number[])
          : undefined;
        const excludeCredentialIds = Array.isArray(payload.excludeCredentialIds)
          ? (payload.excludeCredentialIds as string[])
          : undefined;

        const listRes = await this.transport.send<PasskeyListResponse>({
          type: "PASSKEY_LIST",
          rpId,
          ...(pubKeyCredParams ? { pubKeyCredParams } : {}),
          ...(excludeCredentialIds ? { excludeCredentialIds } : {}),
        });
        if (!listRes.ok) {
          this.reply(nonce, false);
          return;
        }
        if (listRes.data.excluded) {
          this.reply(nonce, false, { error: "InvalidStateError" });
          return;
        }
        if (!listRes.data.available) {
          this.reply(nonce, false);
          return;
        }

        const userName = String(payload.userName ?? "");
        const decision = await this.prompt({ mode: "create", rpId, userName });
        if (!decision.approved) {
          this.reply(nonce, false);
          return;
        }

        const res = await this.transport.send<PasskeyCreateResponse>({
          type: "PASSKEY_CREATE",
          rpId,
          ...(typeof payload.rpName === "string" ? { rpName: payload.rpName } : {}),
          userId: String(payload.userId ?? ""),
          userName,
          ...(typeof payload.userDisplayName === "string"
            ? { userDisplayName: payload.userDisplayName }
            : {}),
          challenge: String(payload.challenge ?? ""),
          ...(typeof payload.discoverable === "boolean"
            ? { discoverable: payload.discoverable }
            : {}),
          ...(pubKeyCredParams ? { pubKeyCredParams } : {}),
          ...(excludeCredentialIds ? { excludeCredentialIds } : {}),
        });
        if (res.ok && res.data.handled) {
          this.reply(nonce, true, { credential: res.data.credential });
        } else if (res.ok && !res.data.handled && res.data.error) {
          this.reply(nonce, false, { error: res.data.error });
        } else {
          this.reply(nonce, false);
        }
        return;
      }

      if (op === "get") {
        const allowCredentialIds = Array.isArray(payload.allowCredentialIds)
          ? (payload.allowCredentialIds as string[])
          : undefined;
        const listRes = await this.transport.send<PasskeyListResponse>({
          type: "PASSKEY_LIST",
          rpId,
          ...(allowCredentialIds ? { allowCredentialIds } : {}),
        });
        if (!listRes.ok || !listRes.data.available || listRes.data.matches.length === 0) {
          this.reply(nonce, false);
          return;
        }

        const decision = await this.prompt({
          mode: "get",
          rpId,
          candidates: listRes.data.matches,
        });
        if (!decision.approved) {
          this.reply(nonce, false);
          return;
        }

        const res = await this.transport.send<PasskeyGetResponse>({
          type: "PASSKEY_GET",
          rpId,
          challenge: String(payload.challenge ?? ""),
          ...(allowCredentialIds ? { allowCredentialIds } : {}),
          ...(decision.credentialId ? { selectedCredentialId: decision.credentialId } : {}),
        });
        if (res.ok && res.data.handled) {
          this.reply(nonce, true, { credential: res.data.credential });
        } else {
          this.reply(nonce, false);
        }
        return;
      }

      this.reply(nonce, false);
    } catch {
      this.reply(nonce, false);
    } finally {
      this.busy = false;
    }
  }
}
