// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Popup: account setup (recovery phrase or QR pairing, server selector), unlock, current-site
 * matches with suggestions, search, item details, copy (auto-cleared by the background),
 * generator and lock. Holds no key material: every secret operation is a background call.
 */
import qrcode from "qrcode-generator";
import { browser } from "wxt/browser";
import { nativeMessagingGranted, requestNativeMessaging } from "../lib/desktop-bridge.ts";
import { t } from "../lib/i18n.ts";
import type { ItemSummary } from "../lib/items.ts";
import type { SiteMatch } from "../lib/matching.ts";
import type { CopyWhat, ItemDetail, PairStatus, StatusData } from "../lib/messages.ts";
import type { PasskeyListData } from "../lib/passkeys.ts";
import { LISO_CLOUD_URL, normalizeServerInput, type Settings } from "../lib/settings.ts";
import { applyTheme, call, errorText } from "./api.ts";
import { clear, h } from "./dom.ts";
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

/** Algorithm names in the post-quantum status line (not translated). */
export const PQ_ALGORITHMS = "X-Wing + ML-DSA-65";

export function qrDataUrl(text: string): string {
  const qr = qrcode(0, "M");
  qr.addData(text);
  qr.make();
  const svg = qr.createSvgTag({ cellSize: 4, margin: 2, scalable: true });
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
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
  private query = "";
  private detail: ItemDetail | null = null;
  private pairTimer: ReturnType<typeof setInterval> | null = null;
  private totpTimers: ReturnType<typeof setInterval>[] = [];
  private refreshQueued = false;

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
        await this.render();
        return;
      }
      if (!this.status.enrolled || !this.status.unlocked) {
        if (prev?.unlocked || prev?.enrolled !== this.status.enrolled) {
          this.detail = null;
          await this.render();
        }
        return;
      }
      if (!this.detail && !this.query.trim()) await this.render();
    }, 150);
  }

  private stopTimers(): void {
    if (this.pairTimer) clearInterval(this.pairTimer);
    for (const id of this.totpTimers) clearInterval(id);
    this.pairTimer = null;
    this.totpTimers = [];
  }

  private mount(...nodes: (Node | null)[]): void {
    clear(this.app);
    for (const n of nodes) if (n) this.app.append(n);
  }

  async render(): Promise<void> {
    this.stopTimers();
    const s = this.status;
    if (!s) return;
    if (!s.enrolled) return this.renderSetup();
    if (!s.unlocked) return this.renderUnlock();
    if (s.moved) return this.renderMoved(s.moved);
    if (this.detail) return this.renderDetail(this.detail);
    return this.renderMain();
  }

  private header(extra: Node[] = []): HTMLElement {
    const s = this.status;
    return h(
      "header",
      {},
      h(
        "div",
        { class: "brand" },
        h("img", { src: "/icon/32.png", alt: "" }),
        h("span", { text: t("extName") }),
      ),
      s?.enrolled
        ? h("span", {
            class: `sync${s.realtime ? " on" : ""}`,
            title: s.realtime ? t("syncLive") : t("syncPeriodic"),
            attrs: { "aria-label": s.realtime ? t("syncLive") : t("syncPeriodic") },
          })
        : null,
      h("span", { class: "spacer" }),
      ...extra,
      h("button", {
        class: "icon-btn",
        text: "⚙",
        title: t("actionSettings"),
        attrs: { "aria-label": t("actionSettings") },
        on: { click: () => void browser.runtime.openOptionsPage() },
      }),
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

  /** Self-hosted servers need a host permission granted from a user gesture. */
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
    this.mount(
      this.header(),
      h("p", { text: t("setupIntro") }),
      picker.node,
      h(
        "div",
        { class: "row" },
        h("button", {
          class: "btn primary",
          text: t("actionRecover"),
          on: { click: () => void go((url) => Promise.resolve(this.renderRecover(url))) },
        }),
        h("button", {
          class: "btn",
          text: t("actionPair"),
          on: { click: () => void go((url) => this.renderPair(url)) },
        }),
      ),
      err,
      h("p", { class: "muted", text: t("setupNoAccount") }),
    );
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
    const submit = h("button", { class: "btn primary", text: t("actionSignIn"), type: "submit" });
    const form = h(
      "form",
      {},
      h("div", { class: "field" }, h("label", { text: t("labelRecoveryPhrase") }), phrase),
      h("p", { class: "muted", text: t("recoverPasswordHint") }),
      h("div", { class: "field" }, h("label", { text: t("labelNewMasterPassword") }), pw),
      h("div", { class: "field" }, h("label", { text: t("labelConfirmPassword") }), pw2),
      err,
      h(
        "div",
        { class: "row" },
        h("button", {
          class: "btn",
          type: "button",
          text: t("actionBack"),
          on: { click: () => void this.render() },
        }),
        h("span", { class: "spacer" }),
        submit,
      ),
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
    this.mount(
      this.header(),
      h("h2", { text: t("titleRecover") }),
      h("p", { class: "muted", text: serverUrl }),
      form,
    );
    phrase.focus();
  }

  private async renderPair(serverUrl: string): Promise<void> {
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    this.mount(this.header(), h("p", { text: t("statusWorking") }));
    let st: PairStatus;
    try {
      st = await call<PairStatus>({ type: "pair.start", serverUrl });
    } catch (ex) {
      this.mount(
        this.header(),
        h("div", { class: "error", text: errorText(ex) }),
        this.backButton(),
      );
      return;
    }
    const img = h("img", { class: "qr", src: qrDataUrl(st.qrText ?? ""), alt: t("pairQrAlt") });
    const info = h("p", { class: "muted", text: t("pairStepScan") });
    const code = h("input", {
      class: "input code-input",
      inputMode: "numeric",
      maxLength: 6,
      autocomplete: "one-time-code",
      attrs: { "aria-label": t("labelPairCode"), pattern: "[0-9]{6}" },
    });
    const submit = h("button", {
      class: "btn primary",
      type: "submit",
      text: t("actionConfirmCode"),
    });
    const expires = h("p", { class: "muted" });
    const form = h(
      "form",
      {},
      h("div", { class: "field" }, h("label", { text: t("labelPairCode") }), code),
      err,
      h("div", { class: "row" }, this.backButton(true), h("span", { class: "spacer" }), submit),
    );
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      // Each submit spends one of the limited code attempts: ignore repeats while one runs.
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
    this.mount(this.header(), h("h2", { text: t("titlePair") }), img, info, form, expires);
    const tick = async () => {
      const s = await call<PairStatus>({ type: "pair.status" }).catch(() => null);
      if (!s) return;
      if (s.expiresAt) {
        const left = Math.max(0, Math.round((s.expiresAt - Date.now()) / 1000));
        expires.textContent = t("pairExpires", [String(left)]);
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

  private backButton(cancelPairing = false): HTMLButtonElement {
    return h("button", {
      class: "btn",
      type: "button",
      text: t("actionBack"),
      on: {
        click: async () => {
          if (cancelPairing) await call({ type: "pair.cancel" }).catch(() => undefined);
          await this.render();
        },
      },
    });
  }

  // ------------------------------------------------------------------ unlock

  /** "ready" when a usable passkey slot exists for this browser; "expired" after 14 days. */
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
    const [passkey, desktopReady, nativeGranted] = await Promise.all([
      this.passkeyState(),
      call<boolean>({ type: "desktop.available" }).catch(() => false),
      nativeMessagingGranted(),
    ]);
    // `nativeMessaging` is optional: until it is granted the background cannot see the desktop
    // app, so offer the button anyway; the click requests the permission.
    const desktopAvailable = desktopReady || nativeGranted === false;
    const pw = h("input", {
      class: "input",
      type: "password",
      autocomplete: "current-password",
      attrs: { "aria-label": t("labelMasterPassword") },
    });
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    const submit = h("button", { class: "btn primary", type: "submit", text: t("actionUnlock") });
    const form = h(
      "form",
      {},
      h("div", { class: "field" }, h("label", { text: t("labelMasterPassword") }), pw),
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
        submit.textContent = t("actionUnlock");
        pw.select();
      }
    });
    // The WebAuthn prompt runs in a tab: the popup would close when the OS prompt takes focus.
    const passkeyBtn =
      passkey === "ready"
        ? h("button", {
            class: "btn primary",
            type: "button",
            text: t("actionUnlockPasskey"),
            on: {
              click: async () => {
                await browser.tabs.create({ url: browser.runtime.getURL("/passkey.html") });
                window.close();
              },
            },
          })
        : null;
    const desktopErr = h("div", { class: "error", attrs: { role: "alert" } });
    const desktopBtn = desktopAvailable
      ? h("button", {
          class: "btn",
          type: "button",
          text: t("actionUnlockDesktop"),
          on: {
            click: async (e) => {
              const btn = e.currentTarget as HTMLButtonElement;
              // Request first, synchronously in the gesture: Firefox refuses a permission
              // request that follows an await.
              const granted = requestNativeMessaging();
              btn.disabled = true;
              btn.textContent = t("statusUnlocking");
              desktopErr.textContent = "";
              try {
                if (!(await granted)) {
                  desktopErr.textContent = t("error_desktop_unavailable");
                  btn.disabled = false;
                  btn.textContent = t("actionUnlockDesktop");
                  return;
                }
                this.status = await call<StatusData>({ type: "UNLOCK_WITH_DESKTOP" });
                await this.render();
              } catch (ex) {
                desktopErr.textContent = errorText(ex);
                btn.disabled = false;
                btn.textContent = t("actionUnlockDesktop");
              }
            },
          },
        })
      : null;
    const usePassword = h("button", {
      class: "btn link",
      type: "button",
      text: t("actionUsePassword"),
      on: {
        click: () => {
          form.hidden = false;
          usePassword.hidden = true;
          pw.focus();
        },
      },
    });
    const hasPassword = this.status?.hasPassword !== false;
    const noPasswordlessMethod = !hasPassword && passkey !== "ready" && !desktopBtn;
    form.hidden = !hasPassword || passkey === "ready";
    usePassword.hidden = !hasPassword || passkey !== "ready";
    const signOutBtn = noPasswordlessMethod
      ? h("button", {
          class: "btn",
          type: "button",
          text: t("actionSignOut"),
          on: {
            click: async () => {
              if (!window.confirm(t("confirmSignOut"))) return;
              this.status = await call<StatusData>({ type: "signout" });
              await this.render();
            },
          },
        })
      : null;
    this.mount(
      this.header(),
      h("p", { text: hasPassword ? t("unlockIntro") : t("unlockIntroPasswordless") }),
      this.status?.moved ? h("p", { class: "warn", text: t("movedUnlockFirst") }) : null,
      this.status?.lisoId
        ? h("p", { class: "muted", text: t("labelLisoId", [this.status.lisoId]) })
        : null,
      this.pqLine(),
      passkey === "expired" && hasPassword
        ? h("p", { class: "warn", text: t("error_passkey_expired") })
        : null,
      noPasswordlessMethod
        ? h("p", { class: "warn", text: t("unlockPasswordlessNoMethod") })
        : null,
      passkeyBtn ? h("div", { class: "row" }, passkeyBtn, usePassword) : null,
      desktopBtn ? h("div", { class: "row" }, desktopBtn) : null,
      desktopBtn ? desktopErr : null,
      signOutBtn ? h("div", { class: "row" }, signOutBtn) : null,
      form,
    );
    if (passkey === "ready") passkeyBtn?.focus();
    else if (hasPassword) pw.focus();
    else if (desktopBtn) desktopBtn.focus();
    else signOutBtn?.focus();
  }

  /** "Post-quantum protection: on (X-Wing + ML-DSA-65)" once an account exists. */
  private pqLine(): HTMLElement | null {
    return this.status?.enrolled && this.status.postQuantum
      ? h("p", { class: "muted pq-status", text: t("statusPostQuantum", [PQ_ALGORITHMS]) })
      : null;
  }

  // ------------------------------------------------------------------ moved account

  /** The account moved to another server: switch this browser (or set it up again). */
  private renderMoved(moved: NonNullable<StatusData["moved"]>): void {
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    let host = moved.toServer;
    try {
      host = new URL(moved.toServer).host;
    } catch {}
    const setupAgain = h("button", {
      class: "btn",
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
      class: "btn primary",
      text: t("actionSwitchBrowser"),
      on: {
        click: async (e) => {
          const btn = e.currentTarget as HTMLButtonElement;
          err.textContent = "";
          // A self-hosted target needs its host permission, asked for inside this click.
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
    this.mount(
      this.header(),
      h("h2", { text: moved.cloud ? t("movedTitle") : t("movedTitleServer", [host]) }),
      h("p", { text: t("movedBody") }),
      moved.fromDevice
        ? h("p", { class: "muted", text: t("movedByDevice", [moved.fromDevice]) })
        : null,
      h("div", { class: "row" }, sw, setupAgain),
      err,
    );
    sw.focus();
  }

  // ------------------------------------------------------------------ main

  private async renderMain(): Promise<void> {
    const search = h("input", {
      class: "input",
      type: "search",
      value: this.query,
      placeholder: t("searchPlaceholder"),
      attrs: { "aria-label": t("searchPlaceholder") },
    });
    const body = h("div", {});
    const tabs = h("div", { class: "seg tabs", attrs: { role: "tablist" } });
    for (const [id, label] of [
      ["site", t("tabSite")],
      ["all", t("tabAll")],
      ["generator", t("tabGenerator")],
    ] as [Tab, string][]) {
      tabs.append(
        h("button", {
          text: label,
          attrs: { role: "tab", "aria-pressed": String(this.tab === id) },
          on: {
            click: () => {
              this.tab = id;
              void this.renderMain();
            },
          },
        }),
      );
    }
    let debounce: ReturnType<typeof setTimeout> | null = null;
    search.addEventListener("input", () => {
      if (debounce) clearTimeout(debounce);
      debounce = setTimeout(() => {
        this.query = search.value;
        void this.fillBody(body);
      }, 120);
    });
    const lock = h("button", {
      class: "icon-btn",
      text: "🔒",
      title: t("actionLock"),
      attrs: { "aria-label": t("actionLock") },
      on: {
        click: async () => {
          this.status = await call<StatusData>({ type: "lock" });
          await this.render();
        },
      },
    });
    this.mount(this.header([lock]), search, tabs, body, this.pqLine());
    await this.fillBody(body);
    if (this.tab !== "generator") search.focus();
  }

  private async fillBody(body: HTMLElement): Promise<void> {
    clear(body);
    try {
      if (this.query.trim()) {
        const items = await call<ItemSummary[]>({ type: "search", query: this.query });
        body.append(
          h("div", { class: "section-title", text: t("sectionResults") }),
          this.itemList(items),
        );
        return;
      }
      if (this.tab === "generator") return this.renderGenerator(body);
      if (this.tab === "all") {
        const items = await call<ItemSummary[]>({ type: "search", query: "" });
        body.append(this.itemList(items));
        return;
      }
      await this.renderSite(body);
    } catch (ex) {
      body.append(h("div", { class: "error", text: errorText(ex) }));
    }
  }

  private async renderSite(body: HTMLElement): Promise<void> {
    const site = await call<SiteView>({ type: "site.matches" });
    if (!site.host) {
      body.append(h("div", { class: "empty", text: t("siteNone") }));
      return;
    }
    body.append(h("div", { class: "section-title", text: site.unicodeHost ?? site.host }));
    if (site.risk === "homograph")
      body.append(
        h("div", {
          class: "warn",
          text: site.lookalikeOf
            ? t("warnLookalike", [site.unicodeHost ?? site.host, site.lookalikeOf])
            : t("warnHomograph", [site.unicodeHost ?? site.host]),
        }),
      );
    else if (site.risk === "idn")
      body.append(
        h("div", { class: "warn", text: t("warnIdn", [site.unicodeHost ?? site.host, site.host]) }),
      );
    if (site.insecure) body.append(h("div", { class: "warn", text: t("warnInsecurePage") }));
    const list = h("div", { class: "list" });
    for (const m of site.matches) list.append(this.matchRow(m, site.insecure));
    if (!site.matches.length) list.append(h("div", { class: "empty", text: t("siteNoMatches") }));
    body.append(list);
    if (site.suggestions.length) {
      body.append(h("div", { class: "section-title", text: t("sectionSuggestions") }));
      body.append(h("p", { class: "muted", text: t("suggestionExplain") }));
      const sl = h("div", { class: "list" });
      for (const s of site.suggestions) sl.append(this.suggestionRow(s, site.host));
      body.append(sl);
    }
  }

  private matchRow(m: SiteMatch, insecurePage: boolean): HTMLElement {
    const fill = h("button", {
      class: "btn small primary",
      text: t("actionFill"),
      on: {
        click: async () => {
          let confirmInsecure = false;
          if (insecurePage || m.insecure) {
            if (!window.confirm(t("confirmInsecureFill"))) return;
            confirmInsecure = true;
          }
          await call({
            type: "fill.tab",
            vaultId: m.vaultId,
            recordId: m.recordId,
            confirmInsecure,
          }).catch(() => undefined);
          window.close();
        },
      },
    });
    return this.row(
      { vaultId: m.vaultId, recordId: m.recordId, title: m.title, subtitle: m.username ?? "" },
      [fill, ...this.copyButtons(m.vaultId, m.recordId, m.hasPassword, m.hasTotp, !!m.username)],
    );
  }

  private suggestionRow(s: SiteMatch, host: string): HTMLElement {
    const confirmBtn = h("button", {
      class: "btn small",
      text: t("actionUseOnSite"),
      on: {
        click: async () => {
          if (!window.confirm(t("confirmSuggestion", [s.title, host]))) return;
          await call({ type: "site.confirm", vaultId: s.vaultId, recordId: s.recordId });
          await this.renderMain();
        },
      },
    });
    return this.row(
      { vaultId: s.vaultId, recordId: s.recordId, title: s.title, subtitle: s.username ?? "" },
      [confirmBtn],
    );
  }

  private copyButtons(
    vaultId: string,
    recordId: string,
    pw: boolean,
    totp: boolean,
    user: boolean,
  ): HTMLElement[] {
    const btn = (label: string, what: CopyWhat) =>
      h("button", {
        class: "btn small",
        text: label,
        on: {
          click: async (e) => {
            const b = e.currentTarget as HTMLButtonElement;
            try {
              await call({ type: "copy", vaultId, recordId, what });
              b.textContent = t("statusCopied");
              setTimeout(() => {
                b.textContent = label;
              }, 1200);
            } catch (ex) {
              b.title = errorText(ex);
            }
          },
        },
      });
    const out: HTMLElement[] = [];
    if (user) out.push(btn(t("actionCopyUser"), "username"));
    if (pw) out.push(btn(t("actionCopyPassword"), "password"));
    if (totp) out.push(btn(t("actionCopyTotp"), "totp"));
    return out;
  }

  private row(
    it: { vaultId: string; recordId: string; title: string; subtitle: string },
    actions: HTMLElement[],
  ): HTMLElement {
    return h(
      "div",
      { class: "item" },
      h(
        "button",
        {
          class: "main",
          title: t("actionOpenDetails"),
          on: { click: () => void this.openDetail(it.vaultId, it.recordId) },
        },
        h("span", { class: "title", text: it.title }),
        h("span", { class: "sub", text: it.subtitle }),
      ),
      ...actions,
    );
  }

  private itemList(items: ItemSummary[]): HTMLElement {
    const list = h("div", { class: "list" });
    if (!items.length) list.append(h("div", { class: "empty", text: t("listEmpty") }));
    for (const it of items) {
      list.append(
        this.row(
          it,
          it.kind === "login"
            ? this.copyButtons(it.vaultId, it.recordId, it.hasPassword, it.hasTotp, !!it.subtitle)
            : [],
        ),
      );
    }
    return list;
  }

  private async renderGenerator(body: HTMLElement): Promise<void> {
    const out = h("div", { class: "gen", attrs: { "aria-live": "polite" } });
    const regen = async () => {
      out.textContent = await call<string>({ type: "generate" });
    };
    body.append(
      h("div", { class: "section-title", text: t("tabGenerator") }),
      out,
      h(
        "div",
        { class: "row" },
        h("button", {
          class: "btn",
          text: t("actionRegenerate"),
          on: { click: () => void regen() },
        }),
        h("button", {
          class: "btn primary",
          text: t("actionCopy"),
          on: {
            click: async (e) => {
              const b = e.currentTarget as HTMLButtonElement;
              try {
                await call({ type: "copy.text", text: out.textContent ?? "" });
                b.textContent = t("statusCopied");
                setTimeout(() => {
                  b.textContent = t("actionCopy");
                }, 1200);
              } catch (ex) {
                b.title = errorText(ex);
              }
            },
          },
        }),
      ),
      h("p", { class: "muted", text: t("generatorHint") }),
    );
    await regen();
  }

  // ------------------------------------------------------------------ detail

  private async openDetail(vaultId: string, recordId: string): Promise<void> {
    try {
      this.detail = await call<ItemDetail>({ type: "item.get", vaultId, recordId });
      await this.render();
    } catch (ex) {
      window.alert(errorText(ex));
    }
  }

  private renderDetail(d: ItemDetail): void {
    const back = h("button", {
      class: "btn small",
      text: t("actionBack"),
      on: {
        click: () => {
          this.detail = null;
          void this.render();
        },
      },
    });
    const fields = h("div", {});
    for (const f of d.fields) {
      const value = h("div", { class: "value", text: f.sensitive ? "••••••••" : (f.value ?? "") });
      const actions: HTMLElement[] = [];
      if (f.type === "passkey") {
        // Passkeys are read-only summaries (rp_id · user_name); private key is never revealed/copied.
      } else if (f.type === "totp") {
        let timerId: ReturnType<typeof setInterval> | null = null;
        const tick = async () => {
          const c = await call<{ code: string; remaining: number }>({
            type: "totp.code",
            vaultId: d.vaultId,
            recordId: d.recordId,
          }).catch((ex: unknown) => {
            // Liso Cloud Free: the code is Premium; say so instead of a blank value.
            if ((ex as { code?: string })?.code === "premium_required") {
              value.textContent = t("totpLocked");
              if (timerId) clearInterval(timerId);
              timerId = null;
            }
            return null;
          });
          if (c) value.textContent = `${c.code}  (${c.remaining}s)`;
        };
        void tick();
        timerId = setInterval(() => void tick(), 1000);
        this.totpTimers.push(timerId);
      } else if (f.sensitive) {
        actions.push(
          h("button", {
            class: "btn small",
            text: t("actionReveal"),
            on: {
              click: async (e) => {
                const b = e.currentTarget as HTMLButtonElement;
                if (b.dataset.shown) {
                  value.textContent = "••••••••";
                  delete b.dataset.shown;
                  b.textContent = t("actionReveal");
                  return;
                }
                value.textContent = await call<string>({
                  type: "item.reveal",
                  vaultId: d.vaultId,
                  recordId: d.recordId,
                  fieldId: f.id,
                });
                b.dataset.shown = "1";
                b.textContent = t("actionHide");
              },
            },
          }),
        );
      }
      if (f.type !== "passkey") {
        actions.push(
          h("button", {
            class: "btn small",
            text: t("actionCopy"),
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
                  b.textContent = t("statusCopied");
                  setTimeout(() => {
                    b.textContent = t("actionCopy");
                  }, 1200);
                } catch (ex) {
                  b.title = errorText(ex);
                }
              },
            },
          }),
        );
      }
      fields.append(
        h(
          "div",
          { class: "detail-field" },
          h("div", { class: "muted", text: f.label }),
          h("div", { class: "row" }, h("div", { class: "spacer" }, value), ...actions),
        ),
      );
    }
    this.mount(
      this.header([back]),
      h("h2", { text: d.title }),
      d.urls.length ? h("p", { class: "muted", text: d.urls.join(" · ") }) : null,
      fields,
      d.notes
        ? h(
            "div",
            { class: "detail-field" },
            h("div", { class: "muted", text: t("labelNotes") }),
            h("div", { text: d.notes }),
          )
        : null,
    );
  }
}
