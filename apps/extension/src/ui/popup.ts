// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Popup: account setup (recovery phrase or QR pairing, server selector), unlock (PIN, Passkey,
 * Desktop, Master Password), current-site matches with suggestions, search & category filters,
 * full item CRUD (create/edit/delete/favorite), copy with countdown toast, password/passphrase
 * generator with session history, manual sync, and lock. Holds no key material.
 */
import qrcode from "qrcode-generator";
import { browser } from "wxt/browser";
import { nativeMessagingGranted, requestNativeMessaging } from "../lib/desktop-bridge.ts";
import { t } from "../lib/i18n.ts";
import type { ItemKind, ItemSummary } from "../lib/items.ts";
import type { SiteMatch } from "../lib/matching.ts";
import type { CopyWhat, ItemDetail, PairStatus, StatusData } from "../lib/messages.ts";
import type { PasskeyListData } from "../lib/passkeys.ts";
import type { PinStatusData } from "../lib/pin.ts";
import { LISO_CLOUD_URL, normalizeServerInput, type Settings } from "../lib/settings.ts";
import { applyTheme, call, errorText } from "./api.ts";
import { clear, h } from "./dom.ts";
import { type IconName, icon, itemAvatar, passwordField, totpRing } from "./icons.ts";
import { passkeySupported } from "./webauthn.ts";

interface SiteView {
  host: string | null;
  unicodeHost: string | null;
  risk: "none" | "idn" | "homograph";
  lookalikeOf: string | null;
  insecure: boolean;
  matches: SiteMatch[];
  suggestions: SiteMatch[];
}

type Tab = "site" | "all" | "generator";
type FilterKind = "all" | "favorite" | ItemKind;
type EditorState =
  | {
      mode: "create";
      kind: "login" | "card" | "identity" | "note";
      prefillUrl?: string;
      prefillTitle?: string;
    }
  | { mode: "edit"; item: ItemDetail };

interface GenOpts {
  mode: "password" | "passphrase";
  length: number;
  upper: boolean;
  digits: boolean;
  symbols: boolean;
  words: number;
  separator: string;
  capitalize: boolean;
  includeNumber: boolean;
  customized: boolean;
}

/** Algorithm names in the post-quantum status line (not translated). */
export const PQ_ALGORITHMS = "X-Wing + ML-DSA-65";

export function qrDataUrl(text: string): string {
  const qr = qrcode(0, "M");
  qr.addData(text);
  qr.make();
  const svg = qr.createSvgTag({ cellSize: 4, margin: 2, scalable: true });
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
}

/** Unbiased random integer in [0, max) using Web Crypto. */
function randomIndex(max: number): number {
  const buf = new Uint32Array(1);
  const limit = Math.floor(0x100000000 / max) * max;
  let v = 0;
  do {
    crypto.getRandomValues(buf);
    v = buf[0] ?? 0;
  } while (v >= limit);
  return v % max;
}

function generateLocalPassword(opts: GenOpts): string {
  const lower = "abcdefghijkmnopqrstuvwxyz";
  const upper = "ABCDEFGHJKLMNPQRSTUVWXYZ";
  const digits = "23456789";
  const symbols = "!@#$%^&*-_=+?";
  const pools = [lower];
  if (opts.upper) pools.push(upper);
  if (opts.digits) pools.push(digits);
  if (opts.symbols) pools.push(symbols);
  const all = pools.join("");
  const chars: string[] = [];
  for (const p of pools) chars.push(p[randomIndex(p.length)] ?? "a");
  while (chars.length < opts.length) chars.push(all[randomIndex(all.length)] ?? "a");
  for (let i = chars.length - 1; i > 0; i--) {
    const j = randomIndex(i + 1);
    const tmp = chars[i] ?? "";
    chars[i] = chars[j] ?? "";
    chars[j] = tmp;
  }
  return chars.join("");
}

function passwordStrengthLevel(pw: string): number {
  if (!pw) return 0;
  let pool = 0;
  if (/[a-z]/.test(pw)) pool += 26;
  if (/[A-Z]/.test(pw)) pool += 26;
  if (/[0-9]/.test(pw)) pool += 10;
  if (/[^a-zA-Z0-9]/.test(pw)) pool += 32;
  const bits = pw.length * Math.log2(Math.max(pool, 2));
  if (bits >= 85) return 4;
  if (bits >= 60) return 3;
  if (bits >= 40) return 2;
  return 1;
}

export async function startPopup(app: HTMLElement): Promise<void> {
  const ui = new Popup(app);
  browser.runtime.onMessage.addListener((msg) => {
    if ((msg as { type?: string })?.type === "bg.changed") ui.onBackgroundChange();
  });
  await ui.boot();
}

class Popup {
  private status: StatusData | null = null;
  private settings: Settings | null = null;
  private tab: Tab = "site";
  private filter: FilterKind = "all";
  private vaultFilter = "";
  private query = "";
  private detail: ItemDetail | null = null;
  private editor: EditorState | null = null;
  private pairTimer: ReturnType<typeof setInterval> | null = null;
  private totpTimers: ReturnType<typeof setInterval>[] = [];
  private refreshQueued = false;
  private toastEl: HTMLElement | null = null;
  private toastTimer: ReturnType<typeof setTimeout> | null = null;
  private genOpts: GenOpts = {
    mode: "password",
    length: 20,
    upper: true,
    digits: true,
    symbols: true,
    words: 5,
    separator: "-",
    capitalize: true,
    includeNumber: true,
    customized: false,
  };
  private keyHandler: ((e: KeyboardEvent) => void) | null = null;

  constructor(private readonly app: HTMLElement) {}

  async boot(): Promise<void> {
    this.settings = await call<Settings>({ type: "settings.get" });
    applyTheme(this.settings.theme);
    this.status = await call<StatusData>({ type: "popup.opened" });
    await this.render();
  }

  onBackgroundChange(): void {
    if (this.refreshQueued) return;
    this.refreshQueued = true;
    setTimeout(async () => {
      this.refreshQueued = false;
      const prev = this.status;
      this.status = await call<StatusData>({ type: "status" });
      if (this.pairTimer) return;
      if (!!prev?.moved !== !!this.status.moved) {
        this.detail = null;
        this.editor = null;
        await this.render();
        return;
      }
      if (!this.status.enrolled || !this.status.unlocked) {
        if (prev?.unlocked || prev?.enrolled !== this.status.enrolled) {
          this.detail = null;
          this.editor = null;
          await this.render();
        }
        return;
      }
      if (!this.detail && !this.editor && !this.query.trim()) await this.render();
    }, 150);
  }

  private stopTimers(): void {
    if (this.pairTimer) clearInterval(this.pairTimer);
    for (const id of this.totpTimers) clearInterval(id);
    this.pairTimer = null;
    this.totpTimers = [];
    if (this.keyHandler) {
      document.removeEventListener("keydown", this.keyHandler);
      this.keyHandler = null;
    }
  }

  private mount(...nodes: (Node | null)[]): void {
    clear(this.app);
    for (const n of nodes) if (n) this.app.append(n);
    if (!this.toastEl) {
      this.toastEl = h("div", { class: "toast", attrs: { role: "status", "aria-live": "polite" } });
    }
    this.app.append(this.toastEl);
  }

  private showToast(message: string): void {
    if (!this.toastEl) return;
    clear(this.toastEl);
    this.toastEl.append(icon("check", 14), h("span", { text: message }));
    this.toastEl.classList.add("show");
    if (this.toastTimer) clearTimeout(this.toastTimer);
    this.toastTimer = setTimeout(() => {
      this.toastEl?.classList.remove("show");
    }, 1800);
  }

  private copiedToastText(): string {
    const secs = this.settings?.clipboardClearSeconds ?? 0;
    return secs > 0 ? `${t("statusCopied")} · ${secs}s` : t("statusCopied");
  }

  async render(): Promise<void> {
    this.stopTimers();
    const s = this.status;
    if (!s) return;
    if (!s.enrolled) return this.renderSetup();
    if (!s.unlocked) return this.renderUnlock();
    if (s.moved) return this.renderMoved(s.moved);
    if (this.editor) return this.renderEditor(this.editor);
    if (this.detail) return this.renderDetail(this.detail);
    return this.renderMain();
  }

  private header(extra: Node[] = [], left?: Node): HTMLElement {
    const s = this.status;
    return h(
      "header",
      { class: "topbar" },
      left ??
        h(
          "div",
          { class: "brand" },
          h("img", { src: "/icon/32.png", alt: "" }),
          h("span", { text: t("extName") }),
        ),
      !left && s?.enrolled
        ? h("span", {
            class: `sync${s.realtime ? " on" : ""}`,
            title: s.realtime ? t("syncLive") : t("syncPeriodic"),
            attrs: { "aria-label": s.realtime ? t("syncLive") : t("syncPeriodic") },
          })
        : null,
      h("span", { class: "spacer" }),
      ...extra,
      h(
        "button",
        {
          class: "icon-btn",
          type: "button",
          title: t("actionSettings"),
          attrs: { "aria-label": t("actionSettings") },
          on: { click: () => void browser.runtime.openOptionsPage() },
        },
        icon("settings", 16),
      ),
    );
  }

  // ------------------------------------------------------------------ setup

  private serverPicker(): { node: HTMLElement; value: () => string | null } {
    let mode: "cloud" | "self" = this.settings?.serverMode ?? "cloud";
    const url = h("input", {
      class: "input",
      type: "url",
      value: this.settings?.selfHostedUrl ?? "",
      placeholder: "https://sync.example.com",
      attrs: { "aria-label": t("labelServerUrl") },
    });
    const cloudBtn = h("button", { text: t("serverCloud"), type: "button" });
    const selfBtn = h("button", { text: t("serverSelf"), type: "button" });
    const sync = () => {
      cloudBtn.setAttribute("aria-pressed", String(mode === "cloud"));
      selfBtn.setAttribute("aria-pressed", String(mode === "self"));
      url.hidden = mode !== "self";
    };
    cloudBtn.addEventListener("click", () => {
      mode = "cloud";
      sync();
    });
    selfBtn.addEventListener("click", () => {
      mode = "self";
      sync();
    });
    sync();
    const node = h(
      "div",
      { class: "field" },
      h("label", { text: t("labelServer") }),
      h("div", { class: "seg" }, cloudBtn, selfBtn),
      url,
    );
    return {
      node,
      value: () => (mode === "cloud" ? LISO_CLOUD_URL : normalizeServerInput(url.value)),
    };
  }

  private async ensureServerPermission(serverUrl: string): Promise<boolean> {
    if (serverUrl === LISO_CLOUD_URL) return true;
    const origin = `${new URL(serverUrl).origin}/*`;
    try {
      if (await browser.permissions.contains({ origins: [origin] })) return true;
      return await browser.permissions.request({ origins: [origin] });
    } catch {
      return false;
    }
  }

  private async saveServer(serverUrl: string): Promise<void> {
    const self = serverUrl !== LISO_CLOUD_URL;
    this.settings = await call<Settings>({
      type: "settings.set",
      patch: { serverMode: self ? "self" : "cloud", ...(self ? { selfHostedUrl: serverUrl } : {}) },
    });
  }

  private renderSetup(): void {
    const picker = this.serverPicker();
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    const go = async (next: (url: string) => Promise<void>) => {
      err.textContent = "";
      const url = picker.value();
      if (!url) {
        err.textContent = t("error_bad_server_url");
        return;
      }
      if (!(await this.ensureServerPermission(url))) {
        err.textContent = t("error_permission_denied");
        return;
      }
      await this.saveServer(url);
      await next(url);
    };
    const body = h(
      "div",
      { class: "scroll-body centered" },
      h(
        "div",
        { class: "hero" },
        h("div", { class: "hero-icon" }, h("img", { src: "/icon/48.png", alt: "" })),
        h("h2", { text: t("extName") }),
        h("p", { text: t("setupIntro") }),
      ),
      h(
        "div",
        { class: "card stack" },
        picker.node,
        err,
        h(
          "button",
          {
            class: "btn primary block",
            on: { click: () => void go((url) => Promise.resolve(this.renderRecover(url))) },
          },
          icon("key", 15),
          h("span", { text: t("actionRecover") }),
        ),
        h(
          "button",
          {
            class: "btn block",
            on: { click: () => void go((url) => this.renderPair(url)) },
          },
          icon("qr", 15),
          h("span", { text: t("actionPair") }),
        ),
      ),
      h("p", { class: "muted text-center", text: t("setupNoAccount") }),
    );
    this.mount(this.header(), body);
  }

  private renderRecover(serverUrl: string): void {
    const phrase = h("textarea", {
      class: "input",
      rows: 3,
      autocomplete: "off",
      spellcheck: false,
      attrs: { "aria-label": t("labelRecoveryPhrase") },
    });
    const pw = h("input", { class: "input", type: "password", autocomplete: "new-password" });
    const pw2 = h("input", { class: "input", type: "password", autocomplete: "new-password" });
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    const submit = h("button", {
      class: "btn primary block",
      text: t("actionSignIn"),
      type: "submit",
    });
    const form = h(
      "form",
      { class: "card" },
      h("div", { class: "field" }, h("label", { text: t("labelRecoveryPhrase") }), phrase),
      h("p", { class: "muted", text: t("recoverPasswordHint") }),
      h(
        "div",
        { class: "field" },
        h("label", { text: t("labelNewMasterPassword") }),
        passwordField(pw),
      ),
      h(
        "div",
        { class: "field" },
        h("label", { text: t("labelConfirmPassword") }),
        passwordField(pw2),
      ),
      err,
      submit,
    );
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      err.textContent = "";
      const words = phrase.value.trim().split(/\s+/).filter(Boolean);
      if (words.length !== 12 && words.length !== 24) {
        err.textContent = t("error_bad_phrase");
        return;
      }
      if (pw.value !== pw2.value) {
        err.textContent = t("error_password_mismatch");
        return;
      }
      submit.disabled = true;
      submit.textContent = t("statusWorking");
      try {
        this.status = await call<StatusData>({
          type: "setup.recover",
          serverUrl,
          phrase: words.join(" "),
          ...(pw.value ? { password: pw.value } : {}),
        });
        phrase.value = "";
        pw.value = "";
        pw2.value = "";
        await this.render();
      } catch (ex) {
        err.textContent = errorText(ex);
        submit.disabled = false;
        submit.textContent = t("actionSignIn");
      }
    });
    const left = h(
      "div",
      { class: "row" },
      h(
        "button",
        {
          class: "icon-btn",
          type: "button",
          title: t("actionBack"),
          attrs: { "aria-label": t("actionBack") },
          on: { click: () => void this.render() },
        },
        icon("arrowLeft", 16),
      ),
      h("span", { class: "brand", text: t("titleRecover") }),
    );
    const body = h(
      "div",
      { class: "scroll-body" },
      h("div", { class: "pill", text: serverUrl }),
      form,
    );
    this.mount(this.header([], left), body);
    phrase.focus();
  }

  private async renderPair(serverUrl: string): Promise<void> {
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    const left = h(
      "div",
      { class: "row" },
      h(
        "button",
        {
          class: "icon-btn",
          type: "button",
          title: t("actionBack"),
          attrs: { "aria-label": t("actionBack") },
          on: {
            click: async () => {
              await call({ type: "pair.cancel" }).catch(() => undefined);
              await this.render();
            },
          },
        },
        icon("arrowLeft", 16),
      ),
      h("span", { class: "brand", text: t("titlePair") }),
    );
    this.mount(
      this.header([], left),
      h(
        "div",
        { class: "scroll-body centered" },
        h("p", { class: "muted", text: t("statusWorking") }),
      ),
    );
    let st: PairStatus;
    try {
      st = await call<PairStatus>({ type: "pair.start", serverUrl });
    } catch (ex) {
      this.mount(
        this.header([], left),
        h("div", { class: "scroll-body" }, h("div", { class: "error", text: errorText(ex) })),
      );
      return;
    }
    const img = h("img", { class: "qr", src: qrDataUrl(st.qrText ?? ""), alt: t("pairQrAlt") });
    const info = h("p", { class: "muted m-0 text-center", text: t("pairStepScan") });
    const progressBar = h("progress", { class: "pair-progress", max: 100, value: 100 });
    const expires = h("span", { class: "muted text-xs" });
    const startedAt = Date.now();
    const totalSec = st.expiresAt
      ? Math.max(1, Math.round((st.expiresAt - startedAt) / 1000))
      : 300;

    const code = h("input", {
      class: "input code-input",
      inputMode: "numeric",
      maxLength: 6,
      placeholder: "000000",
      autocomplete: "one-time-code",
      attrs: { "aria-label": t("labelPairCode"), pattern: "[0-9]{6}" },
    });
    const submit = h("button", {
      class: "btn primary block",
      type: "submit",
      text: t("actionConfirmCode"),
    });
    const form = h(
      "form",
      { class: "card" },
      h("div", { class: "field mt-0" }, h("label", { text: t("labelPairCode") }), code),
      err,
      submit,
    );
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      if (submit.disabled) return;
      submit.disabled = true;
      err.textContent = "";
      try {
        await call<PairStatus>({ type: "pair.code", code: code.value.trim() });
        info.textContent = t("pairStepChecking");
      } catch (ex) {
        err.textContent = errorText(ex);
      } finally {
        submit.disabled = false;
      }
    });
    const body = h(
      "div",
      { class: "scroll-body" },
      h("div", { class: "qr-card" }, img, info, progressBar, expires),
      form,
    );
    this.mount(this.header([], left), body);
    const tick = async () => {
      const s = await call<PairStatus>({ type: "pair.status" }).catch(() => null);
      if (!s) return;
      if (s.expiresAt) {
        const leftSec = Math.max(0, Math.round((s.expiresAt - Date.now()) / 1000));
        expires.textContent = t("pairExpires", [String(leftSec)]);
        progressBar.value = Math.max(0, Math.min(100, (leftSec / totalSec) * 100));
      }
      if (s.state === "approver_joined") info.textContent = t("pairStepCode");
      if (s.state === "code_rejected") {
        err.textContent = t("pairCodeRejected", [String(s.attemptsLeft ?? 0)]);
        code.value = "";
      }
      if (s.state === "done") {
        this.stopTimers();
        this.status = await call<StatusData>({ type: "status" });
        await this.render();
      }
      if (s.state === "failed" || s.state === "idle") {
        this.stopTimers();
        err.textContent = t("error_pairing_failed");
        img.hidden = true;
      }
    };
    this.pairTimer = setInterval(() => void tick(), 1000);
    void tick();
  }

  // ------------------------------------------------------------------ unlock (PIN + Passkey + Desktop + Master Password)

  private async passkeyState(): Promise<"ready" | "expired" | "none"> {
    try {
      const list = await call<PasskeyListData>({ type: "passkey.list" });
      if (list.passkeys.length === 0 || !(await passkeySupported())) return "none";
      return list.passwordFresh ? "ready" : "expired";
    } catch {
      return "none";
    }
  }

  private async renderUnlock(): Promise<void> {
    const [passkey, pinStatus, desktopReady, nativeGranted] = await Promise.all([
      this.passkeyState(),
      call<PinStatusData>({ type: "pin.status" }).catch(() => null),
      call<boolean>({ type: "desktop.available" }).catch(() => false),
      nativeMessagingGranted(),
    ]);
    const pinReady = !!pinStatus?.enabled && pinStatus.passwordFresh;
    const desktopAvailable = desktopReady || nativeGranted === false;
    const hasPassword = this.status?.hasPassword !== false;

    // PIN unlock form
    const pinInput = h("input", {
      class: "input code-input",
      type: "password",
      inputMode: "numeric",
      maxLength: 32,
      placeholder: "••••",
      autocomplete: "off",
      attrs: { "aria-label": "PIN" },
    });
    const pinErr = h("div", { class: "error", attrs: { role: "alert" } });
    const pinSubmit = h(
      "button",
      { class: "btn primary block", type: "submit" },
      icon("pin", 15),
      h("span", { text: t("actionUnlock") }),
    );
    const pinForm = h(
      "form",
      { class: "stack" },
      h("div", { class: "field m-0" }, h("label", { text: "PIN" }), passwordField(pinInput)),
      pinErr,
      pinSubmit,
    );
    pinForm.addEventListener("submit", async (e) => {
      e.preventDefault();
      if (!pinInput.value) return;
      pinSubmit.disabled = true;
      pinSubmit.textContent = t("statusUnlocking");
      pinErr.textContent = "";
      try {
        this.status = await call<StatusData>({ type: "pin.unlock", pin: pinInput.value });
        pinInput.value = "";
        await this.render();
      } catch (ex) {
        const code = (ex as { code?: string })?.code;
        if (code === "pin_locked_out") {
          pinInput.value = "";
          await this.render();
          return;
        }
        const latest = await call<PinStatusData>({ type: "pin.status" }).catch(() => null);
        pinErr.textContent =
          code === "wrong_pin" && latest
            ? `${t("error_wrong_password")} (${latest.attemptsLeft}/5)`
            : errorText(ex);
        pinSubmit.disabled = false;
        pinSubmit.replaceChildren(icon("pin", 15), h("span", { text: t("actionUnlock") }));
        pinInput.select();
      }
    });

    // Master password form
    const pw = h("input", {
      class: "input",
      type: "password",
      autocomplete: "current-password",
      placeholder: "••••••••••••",
      attrs: { "aria-label": t("labelMasterPassword") },
    });
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    const submit = h(
      "button",
      { class: "btn primary block", type: "submit" },
      icon("unlock", 15),
      h("span", { text: t("actionUnlock") }),
    );
    const form = h(
      "form",
      { class: "stack" },
      h(
        "div",
        { class: "field m-0" },
        h("label", { text: t("labelMasterPassword") }),
        passwordField(pw),
      ),
      err,
      submit,
    );
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      if (!pw.value) return;
      submit.disabled = true;
      submit.textContent = t("statusUnlocking");
      err.textContent = "";
      try {
        this.status = await call<StatusData>({ type: "unlock", password: pw.value });
        pw.value = "";
        await this.render();
      } catch (ex) {
        err.textContent = errorText(ex);
        submit.disabled = false;
        submit.replaceChildren(icon("unlock", 15), h("span", { text: t("actionUnlock") }));
        pw.select();
      }
    });

    const passkeyBtn =
      passkey === "ready"
        ? h(
            "button",
            {
              class: pinReady ? "btn block" : "btn primary block",
              type: "button",
              on: {
                click: async () => {
                  await browser.tabs.create({ url: browser.runtime.getURL("/passkey.html") });
                  window.close();
                },
              },
            },
            icon("passkey", 16),
            h("span", { text: t("actionUnlockPasskey") }),
          )
        : null;
    const desktopErr = h("div", { class: "error", attrs: { role: "alert" } });
    const desktopBtn = desktopAvailable
      ? h(
          "button",
          {
            class: "btn block",
            type: "button",
            on: {
              click: async (e) => {
                const btn = e.currentTarget as HTMLButtonElement;
                const granted = requestNativeMessaging();
                btn.disabled = true;
                btn.textContent = t("statusUnlocking");
                desktopErr.textContent = "";
                try {
                  if (!(await granted)) {
                    desktopErr.textContent = t("error_desktop_unavailable");
                    btn.disabled = false;
                    btn.replaceChildren(
                      icon("desktop", 15),
                      h("span", { text: t("actionUnlockDesktop") }),
                    );
                    return;
                  }
                  this.status = await call<StatusData>({ type: "UNLOCK_WITH_DESKTOP" });
                  await this.render();
                } catch (ex) {
                  desktopErr.textContent = errorText(ex);
                  btn.disabled = false;
                  btn.replaceChildren(
                    icon("desktop", 15),
                    h("span", { text: t("actionUnlockDesktop") }),
                  );
                }
              },
            },
          },
          icon("desktop", 15),
          h("span", { text: t("actionUnlockDesktop") }),
        )
      : null;

    const usePassword = h("button", {
      class: "btn link block",
      type: "button",
      text: t("actionUsePassword"),
      on: {
        click: () => {
          pinForm.hidden = true;
          form.hidden = false;
          usePassword.hidden = true;
          pw.focus();
        },
      },
    });
    const noPasswordlessMethod = !hasPassword && !pinReady && passkey !== "ready" && !desktopBtn;
    pinForm.hidden = !pinReady;
    form.hidden = !hasPassword || pinReady || passkey === "ready";
    usePassword.hidden = !hasPassword || (!pinReady && passkey !== "ready");

    const signOutBtn = noPasswordlessMethod
      ? h("button", {
          class: "btn danger block",
          type: "button",
          text: t("actionSignOut"),
          on: {
            click: async () => {
              this.status = await call<StatusData>({ type: "signout" });
              await this.render();
            },
          },
        })
      : null;

    const body = h(
      "div",
      { class: "scroll-body centered" },
      h(
        "div",
        { class: "hero" },
        h("div", { class: "hero-icon" }, icon("lock", 24)),
        h("h2", { text: t("extName") }),
        h("p", { text: hasPassword ? t("unlockIntro") : t("unlockIntroPasswordless") }),
        this.status?.lisoId
          ? h("span", { class: "pill", text: t("labelLisoId", [this.status.lisoId]) })
          : null,
      ),
      this.status?.moved
        ? h("div", { class: "warn" }, icon("alert", 15), h("span", { text: t("movedUnlockFirst") }))
        : null,
      passkey === "expired" && hasPassword
        ? h(
            "div",
            { class: "warn" },
            icon("alert", 15),
            h("span", { text: t("error_passkey_expired") }),
          )
        : null,
      noPasswordlessMethod
        ? h(
            "div",
            { class: "warn" },
            icon("alert", 15),
            h("span", { text: t("unlockPasswordlessNoMethod") }),
          )
        : null,
      h(
        "div",
        { class: "card stack" },
        pinReady ? pinForm : null,
        passkeyBtn,
        usePassword,
        form,
        desktopBtn,
        desktopBtn ? desktopErr : null,
        signOutBtn,
      ),
    );
    this.mount(this.header(), body, this.pqFooter());
    if (pinReady) pinInput.focus();
    else if (passkey === "ready") passkeyBtn?.focus();
    else if (hasPassword) pw.focus();
    else if (desktopBtn) desktopBtn.focus();
    else signOutBtn?.focus();
  }

  private pqFooter(): HTMLElement | null {
    if (!this.status?.enrolled || !this.status.postQuantum) return null;
    return h(
      "div",
      { class: "pq-footer" },
      icon("shield", 12),
      h("p", { class: "pq-status", text: t("statusPostQuantum", [PQ_ALGORITHMS]) }),
    );
  }

  // ------------------------------------------------------------------ moved account

  private renderMoved(moved: NonNullable<StatusData["moved"]>): void {
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    let host = moved.toServer;
    try {
      host = new URL(moved.toServer).host;
    } catch {}
    const setupAgain = h("button", {
      class: "btn block",
      text: t("actionSetupAgain"),
      on: {
        click: async () => {
          this.status = await call<StatusData>({ type: "signout" });
          this.detail = null;
          await this.render();
        },
      },
    });
    setupAgain.hidden = true;
    const sw = h("button", {
      class: "btn primary block",
      text: t("actionSwitchBrowser"),
      on: {
        click: async (e) => {
          const btn = e.currentTarget as HTMLButtonElement;
          err.textContent = "";
          if (!(await this.ensureServerPermission(moved.toServer))) {
            err.textContent = t("error_permission_denied");
            return;
          }
          btn.disabled = true;
          btn.textContent = t("movedSwitching");
          try {
            this.status = await call<StatusData>({ type: "move.follow" });
            await this.render();
          } catch (ex) {
            err.textContent = errorText(ex);
            setupAgain.hidden = false;
            btn.disabled = false;
            btn.textContent = t("actionSwitchBrowser");
          }
        },
      },
    });
    const body = h(
      "div",
      { class: "scroll-body centered" },
      h(
        "div",
        { class: "hero" },
        h("div", { class: "hero-icon" }, icon("globe", 24)),
        h("h2", { text: moved.cloud ? t("movedTitle") : t("movedTitleServer", [host]) }),
        h("p", { text: t("movedBody") }),
        moved.fromDevice
          ? h("span", { class: "pill", text: t("movedByDevice", [moved.fromDevice]) })
          : null,
      ),
      h("div", { class: "card stack" }, sw, setupAgain, err),
    );
    this.mount(this.header(), body);
    sw.focus();
  }

  // ------------------------------------------------------------------ main

  private async openCreate(prefillUrl?: string, prefillTitle?: string): Promise<void> {
    this.editor = {
      mode: "create",
      kind: "login",
      ...(prefillUrl ? { prefillUrl } : {}),
      ...(prefillTitle ? { prefillTitle } : {}),
    };
    await this.render();
  }

  private async renderMain(): Promise<void> {
    const search = h("input", {
      class: "input",
      type: "search",
      value: this.query,
      placeholder: t("searchPlaceholder"),
      attrs: { "aria-label": t("searchPlaceholder") },
    });
    const clearBtn = h(
      "button",
      {
        class: "icon-btn search-clear",
        type: "button",
        attrs: { "aria-label": t("actionCancel") },
        on: {
          click: () => {
            search.value = "";
            this.query = "";
            clearBtn.hidden = true;
            void this.fillBody(body);
            search.focus();
          },
        },
      },
      icon("x", 14),
    );
    clearBtn.hidden = !this.query;

    const searchWrap = h(
      "div",
      { class: "search-bar" },
      icon("search", 15, "search-icon"),
      search,
      clearBtn,
    );

    const body = h("div", { class: "scroll-body" });

    const nav = h("nav", { class: "bottom-nav", attrs: { role: "tablist" } });
    const navItems: [Tab, string, IconName][] = [
      ["site", t("tabSite"), "globe"],
      ["all", t("tabAll"), "vault"],
      ["generator", t("tabGenerator"), "sparkles"],
    ];
    for (const [id, label, ic] of navItems) {
      nav.append(
        h(
          "button",
          {
            class: "nav-tab",
            type: "button",
            attrs: { role: "tab", "aria-pressed": String(this.tab === id) },
            on: {
              click: () => {
                if (this.tab === id && !this.query) return;
                this.tab = id;
                this.query = "";
                void this.renderMain();
              },
            },
          },
          icon(ic, 17),
          h("span", { text: label }),
        ),
      );
    }

    let debounce: ReturnType<typeof setTimeout> | null = null;
    search.addEventListener("input", () => {
      clearBtn.hidden = !search.value;
      if (debounce) clearTimeout(debounce);
      debounce = setTimeout(() => {
        this.query = search.value;
        void this.fillBody(body);
      }, 100);
    });

    let activeIdx = -1;
    this.keyHandler = (e: KeyboardEvent) => {
      const rows = [...body.querySelectorAll<HTMLElement>(".item")];
      if (e.key === "Escape") {
        if (this.query) {
          e.preventDefault();
          search.value = "";
          this.query = "";
          clearBtn.hidden = true;
          void this.fillBody(body);
          search.focus();
        }
        return;
      }
      if (!rows.length) return;
      if (e.key === "ArrowDown" || e.key === "ArrowUp") {
        e.preventDefault();
        activeIdx =
          e.key === "ArrowDown"
            ? (activeIdx + 1) % rows.length
            : (activeIdx - 1 + rows.length) % rows.length;
        for (let i = 0; i < rows.length; i++) rows[i]?.classList.toggle("active", i === activeIdx);
        rows[activeIdx]?.scrollIntoView({ block: "nearest" });
      } else if (e.key === "Enter" && activeIdx >= 0 && rows[activeIdx]) {
        const active = rows[activeIdx];
        if (!active) return;
        e.preventDefault();
        const fillBtn = active.querySelector<HTMLButtonElement>(".btn.primary");
        if (fillBtn) fillBtn.click();
        else active.querySelector<HTMLButtonElement>(".main")?.click();
      }
    };
    document.addEventListener("keydown", this.keyHandler);

    const addBtn = h(
      "button",
      {
        class: "icon-btn",
        type: "button",
        title: t("actionSave"),
        attrs: { "aria-label": t("actionSave") },
        on: { click: () => void this.openCreate() },
      },
      icon("plus", 16),
    );

    const syncBtn = h(
      "button",
      {
        class: "icon-btn",
        type: "button",
        title: this.status?.lastSyncAt
          ? `${t("syncLive")} · ${new Date(this.status.lastSyncAt).toLocaleTimeString()}`
          : t("syncLive"),
        attrs: { "aria-label": t("syncLive") },
        on: {
          click: async (e) => {
            const b = e.currentTarget as HTMLButtonElement;
            b.classList.add("spinning");
            try {
              this.status = await call<StatusData>({ type: "sync.now" });
              this.showToast(t("statusSaved"));
              await this.fillBody(body);
            } catch (ex) {
              this.showToast(errorText(ex));
            } finally {
              b.classList.remove("spinning");
            }
          },
        },
      },
      icon("refresh", 15),
    );

    const lock = h(
      "button",
      {
        class: "icon-btn",
        type: "button",
        title: t("actionLock"),
        attrs: { "aria-label": t("actionLock") },
        on: {
          click: async () => {
            this.status = await call<StatusData>({ type: "lock" });
            await this.render();
          },
        },
      },
      icon("lock", 16),
    );

    this.mount(
      this.header([addBtn, syncBtn, lock]),
      this.tab !== "generator" || this.query ? searchWrap : null,
      body,
      nav,
      this.pqFooter(),
    );
    await this.fillBody(body);
    if (this.tab !== "generator") search.focus();
  }

  private async fillBody(body: HTMLElement): Promise<void> {
    clear(body);
    try {
      if (this.query.trim()) {
        const items = await call<ItemSummary[]>({ type: "search", query: this.query });
        body.append(
          h(
            "div",
            { class: "section-head" },
            h("div", { class: "section-title" }, h("span", { text: t("sectionResults") })),
            h("span", { class: "pill", text: String(items.length) }),
          ),
          this.itemList(items),
        );
        return;
      }
      if (this.tab === "generator") return this.renderGenerator(body);
      if (this.tab === "all") {
        await this.renderAll(body);
        return;
      }
      await this.renderSite(body);
    } catch (ex) {
      body.append(h("div", { class: "error", text: errorText(ex) }));
    }
  }

  private async renderAll(body: HTMLElement): Promise<void> {
    const [items, vaults] = await Promise.all([
      call<ItemSummary[]>({ type: "search", query: "" }),
      call<{ id: string; name: string; personal: boolean }[]>({ type: "vaults.list" }).catch(
        () => [],
      ),
    ]);

    const filters: [FilterKind, string][] = [
      ["all", t("tabAll")],
      ["favorite", "★"],
      ["login", t("inlineSectionLogins")],
      ["card", t("inlineSectionCards")],
      ["identity", t("inlineSectionIdentities")],
      ["other", t("labelNotes")],
    ];
    const bar = h(
      "div",
      { class: "filter-bar" },
      ...filters.map(([k, label]) =>
        h("button", {
          class: "filter-pill",
          type: "button",
          text: label,
          attrs: { "aria-pressed": String(this.filter === k) },
          on: {
            click: () => {
              this.filter = k;
              void this.fillBody(body);
            },
          },
        }),
      ),
    );
    body.append(bar);

    if (vaults.length > 1) {
      const sel = h("select", { class: "input", attrs: { "aria-label": t("tabAll") } });
      sel.append(h("option", { value: "", text: `${t("tabAll")} (${vaults.length})` }));
      for (const v of vaults) {
        const o = h("option", { value: v.id, text: v.name });
        if (v.id === this.vaultFilter) o.selected = true;
        sel.append(o);
      }
      sel.addEventListener("change", () => {
        this.vaultFilter = sel.value;
        void this.fillBody(body);
      });
      body.append(sel);
    }

    const filtered = items.filter((it) => {
      if (this.vaultFilter && it.vaultId !== this.vaultFilter) return false;
      if (this.filter === "favorite") return it.favorite;
      if (this.filter !== "all") return it.kind === this.filter;
      return true;
    });
    body.append(this.itemList(filtered));
  }

  private showInlineConfirm(
    container: HTMLElement,
    message: string,
    confirmLabel: string,
    onConfirm: () => Promise<void>,
    danger = false,
  ): void {
    container.querySelector(".confirm-card")?.remove();
    const card = h(
      "div",
      { class: "confirm-card", attrs: { role: "alertdialog" } },
      h("p", { text: message }),
      h(
        "div",
        { class: "row" },
        h("span", { class: "spacer" }),
        h("button", {
          class: "btn small",
          type: "button",
          text: t("actionCancel"),
          on: { click: () => card.remove() },
        }),
        h("button", {
          class: danger ? "btn small danger" : "btn small primary",
          type: "button",
          text: confirmLabel,
          on: {
            click: async () => {
              card.remove();
              await onConfirm();
            },
          },
        }),
      ),
    );
    container.prepend(card);
    card.scrollIntoView({ block: "nearest" });
  }

  private async renderSite(body: HTMLElement): Promise<void> {
    const site = await call<SiteView>({ type: "site.matches" });
    if (!site.host) {
      body.append(
        h(
          "div",
          { class: "empty-state" },
          h("div", { class: "empty-icon" }, icon("globe", 20)),
          h("p", { text: t("siteNone") }),
        ),
      );
      return;
    }
    const displayHost = site.unicodeHost ?? site.host;
    body.append(
      h(
        "div",
        { class: "section-head" },
        h("div", { class: "section-title" }, icon("globe", 13), h("span", { text: displayHost })),
        site.matches.length
          ? h("span", { class: "pill accent", text: String(site.matches.length) })
          : null,
      ),
    );
    if (site.risk === "homograph")
      body.append(
        h(
          "div",
          { class: "warn" },
          icon("alert", 15),
          h("span", {
            text: site.lookalikeOf
              ? t("warnLookalike", [displayHost, site.lookalikeOf])
              : t("warnHomograph", [displayHost]),
          }),
        ),
      );
    else if (site.risk === "idn")
      body.append(
        h(
          "div",
          { class: "warn" },
          icon("alert", 15),
          h("span", { text: t("warnIdn", [displayHost, site.host]) }),
        ),
      );
    if (site.insecure)
      body.append(
        h("div", { class: "warn" }, icon("alert", 15), h("span", { text: t("warnInsecurePage") })),
      );
    const list = h("div", { class: "list" });
    for (const m of site.matches) list.append(this.matchRow(m, site.insecure, body));
    if (!site.matches.length) {
      list.append(
        h(
          "div",
          { class: "empty-state" },
          h("div", { class: "empty-icon" }, icon("key", 18)),
          h("p", { text: t("siteNoMatches") }),
          h(
            "button",
            {
              class: "btn small primary mt-2",
              type: "button",
              on: {
                click: () => void this.openCreate(`https://${site.host}`, displayHost),
              },
            },
            icon("plus", 14),
            h("span", { text: t("actionSave") }),
          ),
        ),
      );
    }
    body.append(list);
    if (site.suggestions.length) {
      body.append(
        h(
          "div",
          { class: "section-head" },
          h("div", { class: "section-title" }, h("span", { text: t("sectionSuggestions") })),
        ),
        h("p", { class: "muted m-0", text: t("suggestionExplain") }),
      );
      const sl = h("div", { class: "list" });
      for (const s of site.suggestions) sl.append(this.suggestionRow(s, site.host, body));
      body.append(sl);
    }
  }

  private matchRow(m: SiteMatch, insecurePage: boolean, container: HTMLElement): HTMLElement {
    const doFill = async (confirmInsecure: boolean) => {
      await call({
        type: "fill.tab",
        vaultId: m.vaultId,
        recordId: m.recordId,
        confirmInsecure,
      }).catch(() => undefined);
      window.close();
    };
    const fill = h(
      "button",
      {
        class: "btn small primary",
        type: "button",
        on: {
          click: async () => {
            if (insecurePage || m.insecure) {
              this.showInlineConfirm(
                container,
                t("confirmInsecureFill"),
                t("actionFillAnyway"),
                () => doFill(true),
              );
              return;
            }
            await doFill(false);
          },
        },
      },
      icon("zap", 13),
      h("span", { text: t("actionFill") }),
    );
    return this.row(
      {
        vaultId: m.vaultId,
        recordId: m.recordId,
        title: m.title,
        subtitle: m.username ?? "",
        kind: "login",
        favorite: false,
      },
      [
        fill,
        ...this.copyIconButtons(m.vaultId, m.recordId, m.hasPassword, m.hasTotp, !!m.username),
      ],
    );
  }

  private suggestionRow(s: SiteMatch, host: string, container: HTMLElement): HTMLElement {
    const confirmBtn = h("button", {
      class: "btn small",
      type: "button",
      text: t("actionUseOnSite"),
      on: {
        click: () => {
          this.showInlineConfirm(
            container,
            t("confirmSuggestion", [s.title, host]),
            t("actionUseOnSite"),
            async () => {
              await call({ type: "site.confirm", vaultId: s.vaultId, recordId: s.recordId });
              await this.renderMain();
            },
          );
        },
      },
    });
    return this.row(
      {
        vaultId: s.vaultId,
        recordId: s.recordId,
        title: s.title,
        subtitle: s.username ?? "",
        kind: "login",
        favorite: false,
      },
      [confirmBtn],
    );
  }

  private copyIconButtons(
    vaultId: string,
    recordId: string,
    pw: boolean,
    totp: boolean,
    user: boolean,
  ): HTMLElement[] {
    const btn = (label: string, ic: IconName, what: CopyWhat) =>
      h(
        "button",
        {
          class: "icon-btn",
          type: "button",
          title: label,
          attrs: { "aria-label": label },
          on: {
            click: async (e) => {
              const b = e.currentTarget as HTMLButtonElement;
              try {
                await call({ type: "copy", vaultId, recordId, what });
                b.classList.add("copied");
                b.replaceChildren(icon("check", 15));
                this.showToast(this.copiedToastText());
                setTimeout(() => {
                  b.classList.remove("copied");
                  b.replaceChildren(icon(ic, 15));
                }, 1400);
              } catch (ex) {
                b.title = errorText(ex);
              }
            },
          },
        },
        icon(ic, 15),
      );
    const out: HTMLElement[] = [];
    if (user) out.push(btn(t("actionCopyUser"), "user", "username"));
    if (pw) out.push(btn(t("actionCopyPassword"), "key", "password"));
    if (totp) out.push(btn(t("actionCopyTotp"), "clock", "totp"));
    return out;
  }

  private row(
    it: {
      vaultId: string;
      recordId: string;
      title: string;
      subtitle: string;
      kind: ItemSummary["kind"];
      favorite: boolean;
    },
    actions: HTMLElement[],
  ): HTMLElement {
    return h(
      "div",
      { class: "item" },
      h(
        "button",
        {
          class: "main",
          type: "button",
          title: t("actionOpenDetails"),
          on: { click: () => void this.openDetail(it.vaultId, it.recordId) },
        },
        itemAvatar(it.title, it.kind),
        h(
          "span",
          { class: "meta" },
          h(
            "span",
            { class: "title-row" },
            h("span", { class: "title", text: it.title }),
            it.favorite ? icon("star", 12, "fav-star") : null,
          ),
          it.subtitle ? h("span", { class: "sub", text: it.subtitle }) : null,
        ),
      ),
      actions.length ? h("div", { class: "actions" }, ...actions) : null,
    );
  }

  private itemList(items: ItemSummary[]): HTMLElement {
    const list = h("div", { class: "list" });
    if (!items.length) {
      list.append(
        h(
          "div",
          { class: "empty-state" },
          h("div", { class: "empty-icon" }, icon("vault", 18)),
          h("p", { text: t("listEmpty") }),
        ),
      );
      return list;
    }
    for (const it of items) {
      list.append(
        this.row(
          it,
          it.kind === "login"
            ? this.copyIconButtons(
                it.vaultId,
                it.recordId,
                it.hasPassword,
                it.hasTotp,
                !!it.subtitle,
              )
            : [],
        ),
      );
    }
    return list;
  }

  // ------------------------------------------------------------------ generator (Password + Passphrase + Session History)

  private async renderGenerator(body: HTMLElement): Promise<void> {
    let currentPw = "";
    const out = h("div", {
      class: "gen-display",
      attrs: { "aria-live": "polite", role: "button", tabindex: "0", title: t("actionCopy") },
    });
    const segs = [1, 2, 3, 4].map(() => h("div", { class: "strength-seg" }));
    const strengthBars = h("div", { class: "strength-bars" }, ...segs);
    const historySlot = h("div", {});

    const renderHistory = async () => {
      const hist = await call<{ value: string; createdAt: number }[]>({
        type: "gen.history",
      }).catch(() => []);
      clear(historySlot);
      if (!hist.length) return;
      historySlot.append(
        h(
          "div",
          { class: "history-card" },
          ...hist.slice(0, 5).map((entry) =>
            h(
              "div",
              { class: "history-row" },
              h("span", { class: "history-val", text: entry.value }),
              h(
                "button",
                {
                  class: "icon-btn",
                  type: "button",
                  title: t("actionCopy"),
                  attrs: { "aria-label": t("actionCopy") },
                  on: {
                    click: async () => {
                      await call({ type: "copy.text", text: entry.value }).catch(() => undefined);
                      this.showToast(this.copiedToastText());
                    },
                  },
                },
                icon("copy", 14),
              ),
            ),
          ),
        ),
      );
    };

    const renderValue = (pw: string) => {
      currentPw = pw;
      clear(out);
      for (const ch of pw) {
        if (/[0-9]/.test(ch)) out.append(h("span", { class: "gen-ch-num", text: ch }));
        else if (/[^a-zA-Z0-9]/.test(ch)) out.append(h("span", { class: "gen-ch-sym", text: ch }));
        else out.append(document.createTextNode(ch));
      }
      const lvl = passwordStrengthLevel(pw);
      for (let i = 0; i < segs.length; i++) {
        const s = segs[i];
        if (!s) continue;
        s.className = i < lvl ? `strength-seg on lvl-${lvl}` : "strength-seg";
      }
    };

    const regen = async () => {
      if (this.genOpts.mode === "passphrase") {
        const pp = await call<string>({
          type: "generate.passphrase",
          words: this.genOpts.words,
          separator: this.genOpts.separator,
          capitalize: this.genOpts.capitalize,
          includeNumber: this.genOpts.includeNumber,
        });
        renderValue(pp);
      } else if (this.genOpts.customized) {
        renderValue(generateLocalPassword(this.genOpts));
      } else {
        const pw = await call<string>({ type: "generate" });
        this.genOpts.length = Math.max(8, Math.min(64, pw.length));
        renderValue(pw);
      }
    };

    const doCopy = async () => {
      if (!currentPw) return;
      try {
        await call({ type: "copy.text", text: currentPw });
        await call({ type: "gen.historyPush", value: currentPw }).catch(() => undefined);
        this.showToast(this.copiedToastText());
        void renderHistory();
      } catch {}
    };

    out.addEventListener("click", () => void doCopy());
    out.addEventListener("keydown", (e) => {
      if (e.key === "Enter" || e.key === " ") {
        e.preventDefault();
        void doCopy();
      }
    });

    const modeSeg = h(
      "div",
      { class: "seg" },
      h("button", {
        type: "button",
        text: t("actionCopyPassword"),
        attrs: { "aria-pressed": String(this.genOpts.mode === "password") },
        on: {
          click: () => {
            this.genOpts.mode = "password";
            void this.fillBody(body);
          },
        },
      }),
      h("button", {
        type: "button",
        text: "A-B-C",
        attrs: { "aria-pressed": String(this.genOpts.mode === "passphrase") },
        on: {
          click: () => {
            this.genOpts.mode = "passphrase";
            void this.fillBody(body);
          },
        },
      }),
    );

    const controls = h("div", { class: "gen-controls" });
    if (this.genOpts.mode === "password") {
      const lenBadge = h("span", { class: "pill accent", text: String(this.genOpts.length) });
      const lenInput = h("input", {
        type: "range",
        min: "8",
        max: "64",
        value: String(this.genOpts.length),
        attrs: { "aria-label": "Length" },
        on: {
          input: () => {
            this.genOpts.length = Number(lenInput.value);
            this.genOpts.customized = true;
            lenBadge.textContent = String(this.genOpts.length);
            renderValue(generateLocalPassword(this.genOpts));
          },
        },
      });
      const toggleChip = (label: string, key: "upper" | "digits" | "symbols") => {
        const btn = h("button", {
          class: "chip",
          type: "button",
          text: label,
          attrs: { "aria-pressed": String(this.genOpts[key]) },
          on: {
            click: () => {
              this.genOpts[key] = !this.genOpts[key];
              this.genOpts.customized = true;
              btn.setAttribute("aria-pressed", String(this.genOpts[key]));
              renderValue(generateLocalPassword(this.genOpts));
            },
          },
        });
        return btn;
      };
      controls.append(
        h("div", { class: "range-row" }, lenInput, lenBadge),
        h(
          "div",
          { class: "chip-group" },
          toggleChip("A–Z", "upper"),
          toggleChip("0–9", "digits"),
          toggleChip("!@#", "symbols"),
        ),
      );
    } else {
      const wordBadge = h("span", { class: "pill accent", text: String(this.genOpts.words) });
      const wordInput = h("input", {
        type: "range",
        min: "3",
        max: "8",
        value: String(this.genOpts.words),
        attrs: { "aria-label": "Words" },
        on: {
          input: () => {
            this.genOpts.words = Number(wordInput.value);
            wordBadge.textContent = String(this.genOpts.words);
            void regen();
          },
        },
      });
      const sepBtns = ["-", ".", "_", " "].map((sep) =>
        h("button", {
          class: "chip",
          type: "button",
          text: sep === " " ? "␣" : sep,
          attrs: { "aria-pressed": String(this.genOpts.separator === sep) },
          on: {
            click: () => {
              this.genOpts.separator = sep;
              void this.fillBody(body);
            },
          },
        }),
      );
      const capBtn = h("button", {
        class: "chip",
        type: "button",
        text: "Aa",
        attrs: { "aria-pressed": String(this.genOpts.capitalize) },
        on: {
          click: () => {
            this.genOpts.capitalize = !this.genOpts.capitalize;
            capBtn.setAttribute("aria-pressed", String(this.genOpts.capitalize));
            void regen();
          },
        },
      });
      const numBtn = h("button", {
        class: "chip",
        type: "button",
        text: "0–9",
        attrs: { "aria-pressed": String(this.genOpts.includeNumber) },
        on: {
          click: () => {
            this.genOpts.includeNumber = !this.genOpts.includeNumber;
            numBtn.setAttribute("aria-pressed", String(this.genOpts.includeNumber));
            void regen();
          },
        },
      });
      controls.append(
        h("div", { class: "range-row" }, wordInput, wordBadge),
        h("div", { class: "chip-group" }, ...sepBtns, capBtn, numBtn),
      );
    }

    body.append(
      modeSeg,
      h(
        "div",
        { class: "gen-card" },
        out,
        strengthBars,
        h(
          "div",
          { class: "row" },
          h(
            "button",
            {
              class: "btn",
              type: "button",
              on: { click: () => void regen() },
            },
            icon("refresh", 15),
            h("span", { text: t("actionRegenerate") }),
          ),
          h(
            "button",
            {
              class: "btn primary spacer",
              type: "button",
              on: { click: () => void doCopy() },
            },
            icon("copy", 15),
            h("span", { text: t("actionCopy") }),
          ),
        ),
      ),
      controls,
      historySlot,
      h("p", { class: "muted m-0 text-center", text: t("generatorHint") }),
    );
    await regen();
    void renderHistory();
  }

  // ------------------------------------------------------------------ create / edit item

  private async renderEditor(state: EditorState): Promise<void> {
    const goBack = () => {
      this.editor = null;
      void this.render();
    };
    this.keyHandler = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.preventDefault();
        goBack();
      }
    };
    document.addEventListener("keydown", this.keyHandler);

    const isEdit = state.mode === "edit";
    let kind: "login" | "card" | "identity" | "note" = isEdit
      ? state.item.kind === "card" || state.item.kind === "identity"
        ? state.item.kind
        : state.item.kind === "login"
          ? "login"
          : "note"
      : state.kind;

    const existingValues: Record<string, string> = {};
    if (isEdit) {
      for (const f of state.item.fields) {
        if (f.type === "passkey") continue;
        if (f.sensitive) {
          existingValues[f.id] = await call<string>({
            type: "item.reveal",
            vaultId: state.item.vaultId,
            recordId: state.item.recordId,
            fieldId: f.id,
          }).catch(() => "");
        } else {
          existingValues[f.id] = f.value ?? "";
        }
      }
    }

    const titleInput = h("input", {
      class: "input",
      type: "text",
      value: isEdit ? state.item.title : (state.prefillTitle ?? ""),
      placeholder: "GitHub",
      attrs: { "aria-label": "Title", required: "true" },
    });
    const urlInput = h("input", {
      class: "input",
      type: "url",
      value: isEdit ? (state.item.urls[0] ?? "") : (state.prefillUrl ?? ""),
      placeholder: "https://example.com",
      attrs: { "aria-label": "URL" },
    });
    const notesInput = h("textarea", {
      class: "input",
      rows: 2,
      value: isEdit ? state.item.notes : "",
      attrs: { "aria-label": t("labelNotes") },
    });

    const fieldInputs: Record<string, HTMLInputElement> = {};
    const fieldsHost = h("div", { class: "stack" });

    const buildFields = () => {
      clear(fieldsHost);
      for (const k of Object.keys(fieldInputs)) delete fieldInputs[k];
      if (isEdit) {
        for (const f of state.item.fields) {
          if (f.type === "passkey") continue;
          const inp = h("input", {
            class: "input",
            type: f.sensitive ? "password" : "text",
            value: existingValues[f.id] ?? "",
            attrs: { "aria-label": f.label },
          });
          fieldInputs[f.id] = inp;
          fieldsHost.append(
            h(
              "div",
              { class: "field m-0" },
              h("label", { text: f.label }),
              f.sensitive ? passwordField(inp) : inp,
            ),
          );
        }
        return;
      }
      if (kind === "login") {
        const user = h("input", { class: "input", type: "text", placeholder: "name@example.com" });
        const pw = h("input", { class: "input", type: "password", placeholder: "••••••••••••" });
        const totpIn = h("input", {
          class: "input",
          type: "text",
          placeholder: "JBSWY3DPEHPK3PXP",
        });
        fieldInputs.username = user;
        fieldInputs.password = pw;
        fieldInputs.totp = totpIn;
        const genBtn = h(
          "button",
          {
            class: "icon-btn",
            type: "button",
            title: t("tabGenerator"),
            attrs: { "aria-label": t("tabGenerator") },
            on: {
              click: async () => {
                pw.value = await call<string>({ type: "generate" });
                pw.type = "text";
              },
            },
          },
          icon("sparkles", 15),
        );
        fieldsHost.append(
          h("div", { class: "field m-0" }, h("label", { text: t("actionCopyUser") }), user),
          h(
            "div",
            { class: "field m-0" },
            h(
              "div",
              { class: "row" },
              h("label", { text: t("actionCopyPassword") }),
              h("span", { class: "spacer" }),
              genBtn,
            ),
            passwordField(pw),
          ),
          h("div", { class: "field m-0" }, h("label", { text: "2FA / TOTP" }), totpIn),
        );
      } else if (kind === "card") {
        const num = h("input", {
          class: "input",
          type: "text",
          placeholder: "4242 •••• •••• 4242",
        });
        const exp = h("input", { class: "input", type: "text", placeholder: "MM/YY" });
        const cvv = h("input", { class: "input", type: "password", placeholder: "123" });
        fieldInputs.cardNumber = num;
        fieldInputs.cardExpiry = exp;
        fieldInputs.cardCvv = cvv;
        fieldsHost.append(
          h("div", { class: "field m-0" }, h("label", { text: t("inlineSectionCards") }), num),
          h("div", { class: "row" }, exp, passwordField(cvv)),
        );
      } else if (kind === "identity") {
        const first = h("input", { class: "input", type: "text", placeholder: "Alex" });
        const last = h("input", { class: "input", type: "text", placeholder: "Morgan" });
        const email = h("input", {
          class: "input",
          type: "email",
          placeholder: "alex@example.com",
        });
        fieldInputs.givenName = first;
        fieldInputs.familyName = last;
        fieldInputs.email = email;
        fieldsHost.append(
          h("div", { class: "row" }, first, last),
          h("div", { class: "field m-0" }, h("label", { text: "Email" }), email),
        );
      }
    };

    const kindSeg = !isEdit
      ? h(
          "div",
          { class: "seg" },
          ...(
            [
              ["login", t("inlineSectionLogins")],
              ["card", t("inlineSectionCards")],
              ["identity", t("inlineSectionIdentities")],
              ["note", t("labelNotes")],
            ] as const
          ).map(([k, lbl]) =>
            h("button", {
              type: "button",
              text: lbl,
              attrs: { "aria-pressed": String(kind === k) },
              on: {
                click: () => {
                  kind = k;
                  for (const b of kindSeg?.querySelectorAll("button") ?? []) {
                    b.setAttribute("aria-pressed", String(b.textContent === lbl));
                  }
                  buildFields();
                },
              },
            }),
          ),
        )
      : null;

    buildFields();

    const err = h("div", { class: "error", attrs: { role: "alert" } });
    const saveBtn = h("button", {
      class: "btn primary block",
      type: "submit",
      text: t("actionSave"),
    });

    const form = h(
      "form",
      { class: "card stack" },
      h("div", { class: "field m-0" }, h("label", { text: "Title" }), titleInput),
      fieldsHost,
      kind === "login" || isEdit
        ? h("div", { class: "field m-0" }, h("label", { text: "URL" }), urlInput)
        : null,
      h("div", { class: "field m-0" }, h("label", { text: t("labelNotes") }), notesInput),
      err,
      saveBtn,
    );

    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      err.textContent = "";
      saveBtn.disabled = true;
      saveBtn.textContent = t("statusWorking");
      const values: Record<string, string> = {};
      for (const [k, inp] of Object.entries(fieldInputs)) values[k] = inp.value;
      const urls = urlInput.value.trim() ? [urlInput.value.trim()] : [];
      try {
        if (isEdit) {
          await call({
            type: "item.update",
            vaultId: state.item.vaultId,
            recordId: state.item.recordId,
            title: titleInput.value,
            fields: values,
            urls,
            notes: notesInput.value,
          });
          this.editor = null;
          await this.openDetail(state.item.vaultId, state.item.recordId);
          this.showToast(t("statusSaved"));
        } else {
          const created = await call<{ vaultId: string; recordId: string }>({
            type: "item.create",
            kind,
            title: titleInput.value,
            fields: values,
            urls,
            notes: notesInput.value,
          });
          this.editor = null;
          await this.openDetail(created.vaultId, created.recordId);
          this.showToast(t("statusSaved"));
        }
      } catch (ex) {
        err.textContent = errorText(ex);
        saveBtn.disabled = false;
        saveBtn.textContent = t("actionSave");
      }
    });

    const left = h(
      "div",
      { class: "row" },
      h(
        "button",
        {
          class: "icon-btn",
          type: "button",
          title: t("actionBack"),
          attrs: { "aria-label": t("actionBack") },
          on: { click: goBack },
        },
        icon("arrowLeft", 16),
      ),
      h("span", { class: "brand", text: t("actionSave") }),
    );
    this.mount(this.header([], left), h("div", { class: "scroll-body" }, kindSeg, form));
    titleInput.focus();
  }

  // ------------------------------------------------------------------ detail

  private async openDetail(vaultId: string, recordId: string): Promise<void> {
    try {
      this.detail = await call<ItemDetail>({ type: "item.get", vaultId, recordId });
      await this.render();
    } catch (ex) {
      this.showToast(errorText(ex));
    }
  }

  private renderDetail(d: ItemDetail): void {
    const goBack = () => {
      this.detail = null;
      void this.render();
    };
    this.keyHandler = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.preventDefault();
        goBack();
      }
    };
    document.addEventListener("keydown", this.keyHandler);

    const left = h(
      "div",
      { class: "row" },
      h(
        "button",
        {
          class: "icon-btn",
          type: "button",
          title: t("actionBack"),
          attrs: { "aria-label": t("actionBack") },
          on: { click: goBack },
        },
        icon("arrowLeft", 16),
      ),
      h("span", { class: "brand", text: t("actionBack") }),
    );

    const favBtn = h(
      "button",
      {
        class: d.favorite ? "icon-btn fav-on" : "icon-btn",
        type: "button",
        title: "★",
        attrs: { "aria-label": "Favorite", "aria-pressed": String(d.favorite) },
        on: {
          click: async () => {
            const fav = await call<boolean>({
              type: "item.toggleFavorite",
              vaultId: d.vaultId,
              recordId: d.recordId,
            }).catch(() => d.favorite);
            d.favorite = fav;
            favBtn.className = fav ? "icon-btn fav-on" : "icon-btn";
            favBtn.setAttribute("aria-pressed", String(fav));
          },
        },
      },
      icon("star", 16),
    );

    const editBtn = h(
      "button",
      {
        class: "icon-btn",
        type: "button",
        title: t("actionUpdate"),
        attrs: { "aria-label": t("actionUpdate") },
        on: {
          click: () => {
            this.editor = { mode: "edit", item: d };
            void this.render();
          },
        },
      },
      icon("edit", 15),
    );

    const body = h("div", { class: "scroll-body" });

    const delBtn = h(
      "button",
      {
        class: "icon-btn",
        type: "button",
        title: t("actionRemove"),
        attrs: { "aria-label": t("actionRemove") },
        on: {
          click: () => {
            this.showInlineConfirm(
              body,
              `${t("actionRemove")} "${d.title}"?`,
              t("actionRemove"),
              async () => {
                await call({ type: "item.delete", vaultId: d.vaultId, recordId: d.recordId });
                this.detail = null;
                await this.render();
              },
              true,
            );
          },
        },
      },
      icon("trash", 15),
    );

    const urlChips = d.urls.length
      ? h(
          "div",
          { class: "url-chips" },
          ...d.urls.map((u) => {
            let parsed: URL | null = null;
            try {
              parsed = new URL(u);
            } catch {}
            const safe = parsed && (parsed.protocol === "https:" || parsed.protocol === "http:");
            if (safe && parsed) {
              return h(
                "a",
                {
                  class: "url-chip",
                  attrs: { href: parsed.href, target: "_blank", rel: "noopener noreferrer" },
                },
                h("span", { text: parsed.host }),
                icon("externalLink", 11),
              );
            }
            return h("span", { class: "url-chip", text: u });
          }),
        )
      : null;

    const fieldsCard = h("div", { class: "detail-card" });
    for (const f of d.fields) {
      const actions: HTMLElement[] = [];
      let valueNode: HTMLElement = h("div", {
        class: "value",
        text: f.sensitive ? "••••••••••••" : (f.value ?? ""),
      });

      if (f.type === "passkey") {
        // Read-only summary; private key never revealed or copied.
      } else if (f.type === "totp") {
        const codeText = h("span", { class: "totp-code", text: "••• •••" });
        const ringWrap = h("span", { class: "totp-ring-wrap" });
        valueNode = h("div", { class: "totp-row" }, codeText, ringWrap);
        let timerId: ReturnType<typeof setInterval> | null = null;
        const tick = async () => {
          const c = await call<{ code: string; remaining: number }>({
            type: "totp.code",
            vaultId: d.vaultId,
            recordId: d.recordId,
          }).catch((ex: unknown) => {
            if ((ex as { code?: string })?.code === "premium_required") {
              codeText.textContent = t("totpLocked");
              codeText.classList.add("locked");
              clear(ringWrap);
              if (timerId) clearInterval(timerId);
              timerId = null;
            }
            return null;
          });
          if (c) {
            const half = Math.floor(c.code.length / 2);
            codeText.textContent =
              c.code.length === 6 ? `${c.code.slice(0, half)} ${c.code.slice(half)}` : c.code;
            clear(ringWrap);
            ringWrap.append(
              totpRing(c.remaining),
              h("span", { class: "totp-ring-num", text: String(c.remaining) }),
            );
          }
        };
        void tick();
        timerId = setInterval(() => void tick(), 1000);
        this.totpTimers.push(timerId);
      } else if (f.sensitive) {
        actions.push(
          h(
            "button",
            {
              class: "icon-btn",
              type: "button",
              title: t("actionReveal"),
              attrs: { "aria-label": t("actionReveal") },
              on: {
                click: async (e) => {
                  const b = e.currentTarget as HTMLButtonElement;
                  if (b.dataset.shown) {
                    valueNode.textContent = "••••••••••••";
                    delete b.dataset.shown;
                    b.title = t("actionReveal");
                    b.setAttribute("aria-label", t("actionReveal"));
                    b.replaceChildren(icon("eye", 15));
                    return;
                  }
                  valueNode.textContent = await call<string>({
                    type: "item.reveal",
                    vaultId: d.vaultId,
                    recordId: d.recordId,
                    fieldId: f.id,
                  });
                  b.dataset.shown = "1";
                  b.title = t("actionHide");
                  b.setAttribute("aria-label", t("actionHide"));
                  b.replaceChildren(icon("eyeOff", 15));
                },
              },
            },
            icon("eye", 15),
          ),
        );
      }

      if (f.type !== "passkey") {
        actions.push(
          h(
            "button",
            {
              class: "icon-btn",
              type: "button",
              title: t("actionCopy"),
              attrs: { "aria-label": t("actionCopy") },
              on: {
                click: async (e) => {
                  const b = e.currentTarget as HTMLButtonElement;
                  try {
                    await call({
                      type: "copy",
                      vaultId: d.vaultId,
                      recordId: d.recordId,
                      what: f.type === "totp" ? "totp" : { fieldId: f.id },
                    });
                    b.classList.add("copied");
                    b.replaceChildren(icon("check", 15));
                    this.showToast(this.copiedToastText());
                    setTimeout(() => {
                      b.classList.remove("copied");
                      b.replaceChildren(icon("copy", 15));
                    }, 1400);
                  } catch (ex) {
                    b.title = errorText(ex);
                  }
                },
              },
            },
            icon("copy", 15),
          ),
        );
      }

      fieldsCard.append(
        h(
          "div",
          { class: "detail-field" },
          h("div", { class: "field-label", text: f.label }),
          h("div", { class: "row" }, h("div", { class: "spacer" }, valueNode), ...actions),
        ),
      );
    }

    body.append(
      h(
        "div",
        { class: "detail-hero" },
        itemAvatar(d.title, d.kind),
        h("div", { class: "spacer min-w-0" }, h("h2", { text: d.title }), urlChips),
      ),
    );
    if (d.fields.length) body.append(fieldsCard);
    if (d.notes) {
      body.append(
        h(
          "div",
          { class: "detail-card" },
          h(
            "div",
            { class: "detail-field" },
            h("div", { class: "field-label", text: t("labelNotes") }),
            h("div", { class: "notes-val", text: d.notes }),
          ),
        ),
      );
    }
    this.mount(this.header([favBtn, editBtn, delBtn], left), body);
  }
}
