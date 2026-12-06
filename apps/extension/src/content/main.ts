// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Content script: detects login / card / identity fields, shows the inline menu, fills on
 * request (inline menu, `Cmd/Ctrl+Shift+L`, context menu, popup), and offers to save logins
 * after a submit. It never sees a secret it did not ask the background for, and the background
 * only answers for this frame's own (browser-reported) URL.
 */

import type { FillKind } from "../lib/fill-policy.ts";
import { t } from "../lib/i18n.ts";
import type {
  ContentMatches,
  ContentRequest,
  FillResult,
  PendingSaveView,
  Response,
  TabMessage,
} from "../lib/messages.ts";
import { fillLogin, fillSlotted, setValue } from "./fill.ts";
import {
  classifyField,
  detectLoginForms,
  detectSlottedFields,
  isPasswordField,
  type LoginForm,
  type SlottedField,
} from "./form-detect.ts";
import { InlineMenu, type MenuEntry, SaveBar } from "./ui.ts";

/** A field Liso may write into: not a hidden input, not disabled or read-only. */
function isFillable(el: Element): boolean {
  if (el instanceof HTMLInputElement)
    return el.type.toLowerCase() !== "hidden" && !el.disabled && !el.readOnly;
  if (el instanceof HTMLSelectElement) return !el.disabled;
  return false;
}

import { allVisible } from "./visibility.ts";

/** How recent a trusted input must be for a focus to open the inline menu. */
export const USER_FOCUS_WINDOW_MS = 1000;

export interface ContentTransport {
  send<T>(req: ContentRequest): Promise<Response<T>>;
  onMessage(fn: (msg: TabMessage) => void): void;
}

interface State {
  logins: LoginForm[];
  cards: SlottedField[];
  identity: SlottedField[];
  matches: ContentMatches | null;
  matchesAt: number;
}

export class ContentController {
  private readonly st: State = { logins: [], cards: [], identity: [], matches: null, matchesAt: 0 };
  private readonly menu: InlineMenu;
  private readonly bar: SaveBar;
  private scanTimer: ReturnType<typeof setTimeout> | null = null;
  private lastSubmit = "";
  private observer: MutationObserver | null = null;
  /** Time of the last trusted pointer / key / touch input (page scripts cannot fake these). */
  private lastUserInput = Number.NEGATIVE_INFINITY;

  constructor(
    private readonly transport: ContentTransport,
    private readonly win: Window = window,
    opts: { iframeUrl?: string } = {},
  ) {
    this.menu = new InlineMenu(win.document, opts.iframeUrl);
    this.bar = new SaveBar(win.document);
  }

  get state(): Readonly<State> {
    return this.st;
  }

  start(): void {
    const doc = this.win.document;
    this.scan();
    this.observer = new MutationObserver(() => this.scheduleScan());
    this.observer.observe(doc.documentElement, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["type"],
    });
    const noteInput = (e: Event) => {
      if (e.isTrusted) this.lastUserInput = Date.now();
    };
    for (const type of ["pointerdown", "mousedown", "keydown", "touchstart"])
      this.win.addEventListener(type, noteInput, { capture: true, passive: true });
    doc.addEventListener("focusin", (e) => void this.onFocus(e), true);
    doc.addEventListener(
      "focusout",
      () => this.win.setTimeout(() => this.maybeCloseMenu(), 150),
      true,
    );
    doc.addEventListener("keydown", (e) => this.onKey(e), true);
    doc.addEventListener("submit", (e) => this.onSubmit(e.target), true);
    doc.addEventListener("click", (e) => this.onClick(e), true);
    this.transport.onMessage((m) => void this.onTabMessage(m));
    if (this.win.top === this.win) void this.checkPendingSave();
  }

  stop(): void {
    this.observer?.disconnect();
    this.menu.hide();
    this.bar.hide();
  }

  // ------------------------------------------------------------------- detection

  scan(): void {
    const doc = this.win.document;
    this.st.logins = detectLoginForms(doc);
    const slotted = detectSlottedFields(doc);
    this.st.cards = slotted.cards;
    this.st.identity = slotted.identity;
  }

  private scheduleScan(): void {
    if (this.scanTimer) return;
    this.scanTimer = setTimeout(() => {
      this.scanTimer = null;
      this.scan();
    }, 300);
  }

  private formOf(el: Element | null): LoginForm | undefined {
    if (!el) return undefined;
    return this.st.logins.find(
      (f) =>
        f.username === el || f.password === el || f.newPasswords.includes(el as HTMLInputElement),
    );
  }

  private async matches(force = false): Promise<ContentMatches | null> {
    if (!force && this.st.matches && Date.now() - this.st.matchesAt < 5000) return this.st.matches;
    const r = await this.transport.send<ContentMatches>({ type: "cs.matches" });
    this.st.matches = r.ok ? r.data : null;
    this.st.matchesAt = Date.now();
    return this.st.matches;
  }

  // ------------------------------------------------------------------- inline menu

  /**
   * True when focus came from the user: a trusted focus event within USER_FOCUS_WINDOW_MS of a
   * trusted pointer, key or touch input. A page that calls `field.focus()` from script (to pop
   * the menu up under the pointer) gets no menu.
   */
  private focusIsFromUser(e: Event): boolean {
    return e.isTrusted && Date.now() - this.lastUserInput <= USER_FOCUS_WINDOW_MS;
  }

  private isTotpInput(el: HTMLInputElement): boolean {
    if (el.type === "password" || el.type === "hidden" || el.disabled || el.readOnly) return false;
    const ac = (el.getAttribute("autocomplete") ?? "").toLowerCase();
    if (ac === "one-time-code") return true;
    const hint = `${el.name} ${el.id} ${el.placeholder}`.toLowerCase();
    return /\b(totp|otp|2fa|mfa|auth.?code|one.?time|verification.?code)\b/.test(hint);
  }

  private async onFocus(e: Event, fromCommand = false): Promise<void> {
    const el = e.target as Element | null;
    if (this.menu.owns(el)) return;
    if (!(el instanceof HTMLInputElement)) return;
    if (!fromCommand && !this.focusIsFromUser(e)) return;
    const form = this.formOf(el);
    const isTotp = !form && this.isTotpInput(el);
    const slot = form || isTotp ? null : classifyField(el);
    const inCards = !form && !isTotp && slot && this.st.cards.some((f) => f.el === el);
    const inIdentity = !form && !isTotp && slot && this.st.identity.some((f) => f.el === el);
    if (!form && !isTotp && !inCards && !inIdentity) return;
    const m = await this.matches();
    if (!m?.allowed || !m.inlineMenu) return;
    if (!m.unlocked) {
      this.menu.show(el, {
        kind: "locked",
        onUnlock: () => void this.transport.send({ type: "cs.openPopup" }),
      });
      return;
    }
    if (isTotp) {
      this.showTotpMenu(el, m);
      return;
    }
    if (form && (form.kind === "signup" || form.kind === "change") && isPasswordField(el)) {
      this.showGenerateMenu(el, m);
      return;
    }
    if (form) this.showLoginMenu(el, form, m);
    else if (inCards) this.showSlottedMenu(el, "card", m);
    else this.showSlottedMenu(el, "identity", m);
  }

  private showTotpMenu(anchor: HTMLInputElement, m: ContentMatches): void {
    const entries: MenuEntry[] = m.logins
      .filter((l) => l.hasTotp)
      .map((l) => ({
        title: l.title,
        subtitle: l.username ?? t("actionCopyTotp"),
        onPick: () => {
          void (async () => {
            const res = await this.transport.send<{ code: string }>({
              type: "cs.totp",
              vaultId: l.vaultId,
              recordId: l.recordId,
            });
            if (res.ok && res.data.code && isFillable(anchor)) {
              setValue(anchor, res.data.code);
              this.menu.hide();
            }
          })();
        },
      }));
    if (!entries.length) return;
    this.menu.show(anchor, {
      kind: "list",
      ...(this.warningOf(m) ? { warning: this.warningOf(m) as string } : {}),
      sections: [{ title: t("actionCopyTotp"), entries }],
      empty: t("inlineNoMatches"),
    });
  }

  private showGenerateMenu(anchor: HTMLInputElement, m: ContentMatches): void {
    this.menu.show(anchor, {
      kind: "list",
      ...(this.warningOf(m) ? { warning: this.warningOf(m) as string } : {}),
      sections: [
        {
          title: t("tabGenerator"),
          entries: [
            {
              title: t("menuGenerateFill"),
              subtitle: t("generatorHint"),
              onPick: () => {
                void (async () => {
                  const res = await this.transport.send<string>({ type: "cs.generate" });
                  if (res.ok && res.data && isFillable(anchor)) {
                    setValue(anchor, res.data);
                    this.menu.hide();
                  }
                })();
              },
            },
          ],
        },
      ],
      empty: t("inlineNoMatches"),
    });
  }

  private warningOf(m: ContentMatches): string | undefined {
    if (m.risk === "homograph")
      return m.lookalikeOf
        ? t("warnLookalike", [m.unicodeHost ?? "", m.lookalikeOf])
        : t("warnHomograph", [m.unicodeHost ?? ""]);
    if (m.insecure) return t("warnInsecurePage");
    return undefined;
  }

  private showLoginMenu(anchor: HTMLElement, form: LoginForm, m: ContentMatches): void {
    const entries: MenuEntry[] = m.logins.map((l) => ({
      title: l.title,
      subtitle: l.username ?? "",
      onPick: () => void this.fillLoginItem(anchor, form, l.vaultId, l.recordId),
    }));
    const suggestions: MenuEntry[] = m.suggestions.map((s) => ({
      title: s.title,
      subtitle: t("inlineSuggestionHint"),
      onPick: () => void this.transport.send({ type: "cs.openPopup" }),
    }));
    this.menu.show(anchor, {
      kind: "list",
      ...(this.warningOf(m) ? { warning: this.warningOf(m) as string } : {}),
      sections: [
        { title: t("inlineSectionLogins"), entries },
        { title: t("inlineSectionSuggestions"), entries: suggestions },
      ],
      empty: t("inlineNoMatches"),
    });
  }

  private showSlottedMenu(anchor: HTMLElement, kind: "card" | "identity", m: ContentMatches): void {
    const list = kind === "card" ? m.cards : m.identities;
    this.menu.show(anchor, {
      kind: "list",
      ...(m.insecure ? { warning: t("warnInsecurePage") } : {}),
      sections: [
        {
          title: kind === "card" ? t("inlineSectionCards") : t("inlineSectionIdentities"),
          entries: list.map((c) => ({
            title: c.title,
            subtitle: c.subtitle,
            onPick: () => void this.fillSlottedItem(anchor, kind, c.vaultId, c.recordId),
          })),
        },
      ],
      empty: kind === "card" ? t("inlineNoCards") : t("inlineNoIdentities"),
    });
  }

  private maybeCloseMenu(): void {
    const active = this.win.document.activeElement;
    if (this.menu.owns(active)) return;
    if (active instanceof HTMLInputElement && (this.formOf(active) || classifyField(active)))
      return;
    this.menu.hide();
  }

  private onKey(e: KeyboardEvent): void {
    if (e.key === "Escape" && this.menu.open) this.menu.hide();
    if (e.key === "Enter" && e.target instanceof HTMLInputElement) {
      const form = this.formOf(e.target);
      if (form) this.captureSubmit(form);
    }
  }

  // ------------------------------------------------------------------- filling

  private ownHosts(): (HTMLElement | null)[] {
    return [this.menu.hostElement, this.bar.hostElement];
  }

  private async requestFill(
    anchor: HTMLElement | null,
    kind: FillKind,
    vaultId: string,
    recordId: string,
    fields: (Element | null | undefined)[],
    confirm: { insecure?: boolean; homograph?: boolean; site?: boolean } = {},
  ): Promise<FillResult | null> {
    const fieldsVisible = fields.some(Boolean) && allVisible(fields, this.win, this.ownHosts());
    const r = await this.transport.send<FillResult>({
      type: "cs.fill",
      vaultId,
      recordId,
      kind,
      fieldsVisible,
      ...(confirm.insecure ? { confirmInsecure: true } : {}),
      ...(confirm.homograph ? { confirmHomograph: true } : {}),
      ...(confirm.site ? { confirmSite: true } : {}),
    });
    if (!r.ok) return null;
    const res = r.data;
    if (res.filled || !anchor) return res;
    if (res.overridable) {
      const reason = res.reason;
      const view =
        reason === "site_unconfirmed"
          ? {
              message: t("confirmSuggestion", [res.title ?? "", res.site ?? ""]),
              confirmLabel: t("actionUseOnSite"),
              next: { ...confirm, site: true },
            }
          : reason === "insecure_http"
            ? {
                message: t("confirmInsecureFill"),
                confirmLabel: t("actionFillAnyway"),
                next: { ...confirm, insecure: true },
              }
            : {
                message: t("confirmHomographFill"),
                confirmLabel: t("actionFillAnyway"),
                next: { ...confirm, homograph: true },
              };
      return new Promise((resolve) => {
        this.menu.show(anchor, {
          kind: "confirm",
          message: view.message,
          confirmLabel: view.confirmLabel,
          onCancel: () => {
            this.menu.hide();
            resolve(res);
          },
          onConfirm: () => {
            void this.requestFill(anchor, kind, vaultId, recordId, fields, view.next).then(resolve);
          },
        });
      });
    }
    this.menu.show(anchor, { kind: "message", message: t(`refusal_${res.reason}`) });
    return res;
  }

  async fillLoginItem(
    anchor: HTMLElement | null,
    form: LoginForm,
    vaultId: string,
    recordId: string,
    confirmInsecure = false,
  ): Promise<boolean> {
    const res = await this.requestFill(
      anchor,
      "login",
      vaultId,
      recordId,
      [form.username, form.password],
      confirmInsecure ? { insecure: true } : {},
    );
    if (!res?.filled) return false;
    fillLogin(form, res.values);
    this.menu.hide();
    return true;
  }

  async fillSlottedItem(
    anchor: HTMLElement | null,
    kind: "card" | "identity",
    vaultId: string,
    recordId: string,
  ): Promise<boolean> {
    // Only the fields of the form the user is in (or, without a form, the other form-less
    // fields): a page cannot collect values through a second, hidden card form.
    const all = kind === "card" ? this.st.cards : this.st.identity;
    const scope = anchor instanceof HTMLInputElement ? anchor.form : null;
    const fields = all.filter((f) => f.el.form === scope);
    const res = await this.requestFill(
      anchor,
      kind,
      vaultId,
      recordId,
      fields.map((f) => f.el),
    );
    if (!res?.filled) return false;
    // Re-check right before writing: a field hidden since the request gets nothing.
    fillSlotted(
      fields.filter((f) => isFillable(f.el) && allVisible([f.el], this.win, this.ownHosts())),
      res.values,
    );
    this.menu.hide();
    return true;
  }

  /** Should this frame act on a tab-wide command? The focused frame does; else the top frame. */
  private actsOnCommand(): boolean {
    const doc = this.win.document;
    const focused = doc.hasFocus();
    const activeIsFrame = doc.activeElement instanceof HTMLIFrameElement;
    if (this.win.top === this.win) return !activeIsFrame;
    return focused && !activeIsFrame;
  }

  async onTabMessage(m: TabMessage): Promise<void> {
    if (m.type === "tab.generateAndFill") {
      if (!this.actsOnCommand()) return;
      const el = this.win.document.activeElement;
      if (!(el instanceof HTMLInputElement) || !allVisible([el], this.win, this.ownHosts())) return;
      const r = await this.transport.send<string>({ type: "cs.generate" });
      if (!r.ok) return;
      setValue(el, r.data);
      const form = this.formOf(el);
      for (const p of form?.newPasswords ?? []) if (p !== el) setValue(p, r.data);
      return;
    }
    this.scan();
    if (m.vaultId && m.recordId) {
      const form = this.pickForm();
      if (form)
        await this.fillLoginItem(
          this.anchorOf(form),
          form,
          m.vaultId,
          m.recordId,
          m.confirmInsecure ?? false,
        );
      return;
    }
    if (!this.actsOnCommand()) return;
    const active = this.win.document.activeElement;
    const form = this.formOf(active) ?? this.pickForm();
    if (form) {
      const matches = await this.matches(true);
      const best = matches?.logins.find((l) => l.autofill);
      const anchor = this.anchorOf(form);
      if (best) await this.fillLoginItem(anchor, form, best.vaultId, best.recordId);
      else if (matches && anchor) this.showLoginMenu(anchor, form, matches);
      return;
    }
    // Card / identity forms fill only from an explicit pick in the inline menu.
    if (active instanceof HTMLInputElement)
      await this.onFocus({ target: active } as unknown as Event, true);
  }

  private pickForm(): LoginForm | undefined {
    const own = this.ownHosts();
    return (
      this.st.logins.find(
        (f) => f.kind === "login" && allVisible([f.password ?? f.username], this.win, own),
      ) ?? this.st.logins.find((f) => allVisible([f.password ?? f.username], this.win, own))
    );
  }

  private anchorOf(form: LoginForm): HTMLElement | null {
    return form.username ?? form.password ?? form.newPasswords[0] ?? null;
  }

  // ------------------------------------------------------------------- save / update

  private onSubmit(target: EventTarget | null): void {
    if (!(target instanceof HTMLFormElement)) return;
    const form = this.st.logins.find((f) => f.form === target);
    if (form) this.captureSubmit(form);
  }

  private onClick(e: Event): void {
    const el =
      e.target instanceof Element
        ? e.target.closest("button, input[type=submit], [role=button]")
        : null;
    if (!el) return;
    const scope = el.closest("form") ?? null;
    const form =
      this.st.logins.find((f) => f.form && f.form === scope) ??
      this.st.logins.find((f) => !f.form && (f.password?.value || f.newPasswords[0]?.value));
    if (form) this.captureSubmit(form);
  }

  captureSubmit(form: LoginForm): void {
    const password = form.password?.value ?? "";
    const newPassword = form.newPasswords[0]?.value ?? "";
    if (!password && !newPassword) return;
    if (form.password && !isPasswordField(form.password)) return;
    const username = form.username?.value.trim() ?? "";
    const key = `${username}\u0000${password}\u0000${newPassword}`;
    if (key === this.lastSubmit) return;
    this.lastSubmit = key;
    void this.transport
      .send<{ show: boolean }>({
        type: "cs.submitted",
        username,
        password,
        ...(newPassword ? { newPassword } : {}),
      })
      .then((r) => {
        // Single-page apps do not navigate: show the bar right away.
        if (r.ok && r.data.show && this.win.top === this.win)
          this.win.setTimeout(() => void this.checkPendingSave(), 800);
      });
  }

  async checkPendingSave(): Promise<void> {
    if (this.bar.open) return;
    const r = await this.transport.send<PendingSaveView | null>({ type: "cs.pendingSave" });
    if (!r.ok || !r.data) return;
    const v = r.data;
    this.bar.show({
      ...v,
      onAction: (action) => void this.transport.send({ type: "cs.saveAction", action }),
    });
  }
}
