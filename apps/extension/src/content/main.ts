// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Content script: detects login / card / identity fields, shows the inline menu, fills on
 * request (inline menu, `Cmd/Ctrl+Shift+L`, context menu, popup), and offers to save logins
 * after a submit. It never sees a secret it did not ask the background for, and the background
 * only answers for this frame's own (browser-reported) URL.
 *
 * Save detection: a submit is a form `submit` event, Enter in a login field, or a click on a
 * control that reads like a submit ("Sign in", "Next", "Create account", ...); reveal toggles,
 * "Forgot password?", social sign-in and similar controls are not. As a fallback for pages that
 * sign in with `fetch`, an ambiguous click followed by the password field disappearing (or the
 * page unloading) counts too. The bar then waits for the sign-in to look successful: the form
 * goes away, or the next page has no sign-in form for that site.
 */

import type { FillKind } from "../lib/fill-policy.ts";
import { t } from "../lib/i18n.ts";
import type {
  ContentMatches,
  ContentRequest,
  FillResult,
  PendingSaveView,
  Response,
  TabFillResult,
  TabMessage,
} from "../lib/messages.ts";
import { confirmMismatch } from "../lib/save-decision.ts";
import { fillLogin, fillSlotted, setValue } from "./fill.ts";
import {
  classifyControl,
  classifyField,
  collectFields,
  composedClosest,
  composedContains,
  deepActiveElement,
  deepQueryAll,
  detectLoginForms,
  detectSlottedFields,
  isPasswordField,
  isSubmitButton,
  type LoginForm,
  type LoginFormKind,
  rememberPasswordField,
  type SlottedField,
  stepUsername,
} from "./form-detect.ts";
import { InlineMenu, type MenuEntry, SaveBar } from "./ui.ts";
import { allVisible, checkVisible } from "./visibility.ts";

/** A field Liso may write into: not a hidden input, not disabled or read-only. */
function isFillable(el: Element): boolean {
  if (el instanceof HTMLInputElement)
    return el.type.toLowerCase() !== "hidden" && !el.disabled && !el.readOnly;
  if (el instanceof HTMLSelectElement) return !el.disabled;
  return false;
}

/** The element an event really happened on, inside open shadow roots too. */
function targetOf(e: Event): Element | null {
  const path = typeof e.composedPath === "function" ? e.composedPath() : [];
  const first = path[0] ?? e.target;
  return first instanceof Element ? first : null;
}

/** How recent a trusted input must be for a focus to open the inline menu. */
export const USER_FOCUS_WINDOW_MS = 1000;
/** How long after a submit the same page may still turn out to be a successful sign-in. */
export const SUCCESS_WAIT_MS = 10_000;
/** An ambiguous click counts as a submit only if the form goes away within this time. */
export const INTENT_WINDOW_MS = 10_000;
/** After a click on "Forgot password?", "Cancel", ... a vanishing form is not a submit. */
const AWAY_GRACE_MS = 2000;
/** The page loaded: wait for it to render before deciding whether the sign-in worked. */
const NAV_CHECK_DELAY_MS = 700;
/** Step one of a two-step sign-in, remembered for the password step in this page. */
const STEP_USER_TTL_MS = 5 * 60_000;
/** Liso's own writes: their focus events must not reopen the inline menu. */
const FILLING_MS = 600;

const CONTROL_SELECTOR =
  'button, input[type="submit"], input[type="button"], input[type="image"], [role="button"], [role="link"], a[href]';

export interface ContentTransport {
  send<T>(req: ContentRequest): Promise<Response<T>>;
  onMessage(fn: (msg: TabMessage) => Promise<unknown> | undefined): void;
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
  private readonly watchedRoots = new WeakSet<ShadowRoot>();
  /** Time of the last trusted pointer / key / touch input (page scripts cannot fake these). */
  private lastUserInput = Number.NEGATIVE_INFINITY;
  /** Last value seen in each field: some pages clear a field before they remove it. */
  private readonly lastValues = new WeakMap<HTMLInputElement, string>();
  /** Password fields the user typed into (or Liso filled). */
  private readonly touched = new WeakSet<HTMLInputElement>();
  /** The value already sent for a field: one sign-in, one prompt. */
  private readonly capturedValue = new WeakMap<HTMLInputElement, string>();
  /** An ambiguous click in a form that may have submitted it. */
  private intent: { root: Element; at: number } | null = null;
  private lastAway = Number.NEGATIVE_INFINITY;
  private stepUser: { value: string; at: number } | null = null;
  private fillingUntil = 0;
  private successTimer: number | null = null;
  private intentTimer: number | null = null;

  constructor(
    private readonly transport: ContentTransport,
    private readonly win: Window = window,
    opts: { iframeUrl?: string; iframeOrigins?: string[] } = {},
  ) {
    this.menu = new InlineMenu(win.document, opts.iframeUrl, opts.iframeOrigins);
    this.bar = new SaveBar(win.document);
  }

  get state(): Readonly<State> {
    return this.st;
  }

  start(): void {
    const doc = this.win.document;
    this.observer = new MutationObserver(() => this.scheduleScan());
    this.watch(doc.documentElement);
    this.scan();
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
    doc.addEventListener("submit", (e) => this.onSubmit(e), true);
    doc.addEventListener("click", (e) => this.onClick(e), true);
    doc.addEventListener("input", (e) => this.onInput(e), true);
    doc.addEventListener("change", (e) => this.onInput(e), true);
    // `pagehide` (not `beforeunload`, which would cost the page its back/forward cache).
    this.win.addEventListener("pagehide", () => this.onPageHide());
    this.transport.onMessage((m) => this.onTabMessage(m));
    if (this.win.top === this.win)
      this.win.setTimeout(() => void this.checkPendingAfterLoad(), NAV_CHECK_DELAY_MS);
  }

  stop(): void {
    this.observer?.disconnect();
    this.stopTimers();
    this.menu.hide();
    this.bar.hide();
  }

  private stopTimers(): void {
    if (this.successTimer) this.win.clearInterval(this.successTimer);
    if (this.intentTimer) this.win.clearInterval(this.intentTimer);
    this.successTimer = null;
    this.intentTimer = null;
  }

  // ------------------------------------------------------------------- detection

  /** Observes a tree (the document, or an open shadow root) for new or changed fields. */
  private watch(root: Node): void {
    this.observer?.observe(root, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["type"],
    });
  }

  /** Shadow roots: `submit` and `change` do not cross their boundary, so listen on each root. */
  private watchShadowRoot(root: ShadowRoot): void {
    if (this.watchedRoots.has(root)) return;
    this.watchedRoots.add(root);
    this.watch(root);
    root.addEventListener("submit", (e) => this.onSubmit(e), true);
    root.addEventListener("change", (e) => this.onInput(e), true);
  }

  scan(): void {
    const doc = this.win.document;
    const prev = this.st.logins;
    const fields = collectFields(doc);
    for (const r of fields.roots) this.watchShadowRoot(r);
    this.st.logins = detectLoginForms(doc, fields);
    const slotted = detectSlottedFields(doc, fields);
    this.st.cards = slotted.cards;
    this.st.identity = slotted.identity;
    this.checkVanished(prev);
  }

  private scheduleScan(): void {
    if (this.scanTimer) return;
    this.scanTimer = setTimeout(() => {
      this.scanTimer = null;
      this.scan();
    }, 300);
  }

  private formOf(el: Element | null, rescan = false): LoginForm | undefined {
    if (!el) return undefined;
    const find = () =>
      this.st.logins.find(
        (f) =>
          f.username === el || f.password === el || f.newPasswords.includes(el as HTMLInputElement),
      );
    const hit = find();
    if (hit || !rescan || !(el instanceof HTMLInputElement)) return hit;
    this.scan();
    return find();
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

  private isFilling(): boolean {
    return Date.now() < this.fillingUntil;
  }

  private markFilling(): void {
    this.fillingUntil = Date.now() + FILLING_MS;
  }

  private isTotpInput(el: HTMLInputElement): boolean {
    if (el.type === "password" || el.type === "hidden" || el.disabled || el.readOnly) return false;
    const ac = (el.getAttribute("autocomplete") ?? "").toLowerCase();
    if (ac === "one-time-code") return true;
    const hint = `${el.name} ${el.id} ${el.placeholder}`.toLowerCase();
    return /\b(totp|otp|2fa|mfa|auth.?code|one.?time|verification.?code)\b/.test(hint);
  }

  private async onFocus(e: Event, fromCommand = false): Promise<void> {
    const el = targetOf(e);
    if (this.menu.owns(el)) return;
    if (!(el instanceof HTMLInputElement)) return;
    if (!fromCommand && (!this.focusIsFromUser(e) || this.isFilling())) return;
    const form = this.formOf(el);
    const isTotp = !form && this.isTotpInput(el);
    const slot = form || isTotp ? null : classifyField(el);
    const inCards = !form && !isTotp && slot && this.st.cards.some((f) => f.el === el);
    const inIdentity = !form && !isTotp && slot && this.st.identity.some((f) => f.el === el);
    if (!form && !isTotp && !inCards && !inIdentity) return;
    const m = await this.matches();
    // Liso filled a field meanwhile (its own focus events): do not reopen the menu.
    if (!fromCommand && this.isFilling()) return;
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
              this.markFilling();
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
                    this.markFilling();
                    setValue(anchor, res.data);
                    // Fill the confirmation field of the same form too.
                    const form = this.formOf(anchor);
                    for (const p of form?.newPasswords ?? [])
                      if (p !== anchor && isFillable(p)) setValue(p, res.data);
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
    const active = deepActiveElement(this.win.document);
    if (this.menu.owns(active)) return;
    if (active instanceof HTMLInputElement && (this.formOf(active) || classifyField(active)))
      return;
    this.menu.hide();
  }

  private onKey(e: KeyboardEvent): void {
    if (e.key === "Escape") {
      if (this.menu.open) this.menu.hide();
      // Escape usually closes a sign-in dialog: a form vanishing now is not a submit.
      else this.lastAway = Date.now();
      return;
    }
    if (e.key !== "Enter" || e.isComposing) return;
    const el = targetOf(e);
    if (!(el instanceof HTMLInputElement)) return;
    const form = this.formOf(el, true);
    if (form) this.captureSubmit(form);
  }

  // ------------------------------------------------------------------- filling

  private ownHosts(): (HTMLElement | null)[] {
    return [this.menu.hostElement, this.bar.hostElement];
  }

  private visible(el: Element | null | undefined): el is HTMLInputElement {
    return !!el && allVisible([el], this.win, this.ownHosts());
  }

  private async requestFill(
    anchor: HTMLElement | null,
    kind: FillKind,
    vaultId: string,
    recordId: string,
    fieldsVisible: () => boolean,
    confirm: { insecure?: boolean; homograph?: boolean; site?: boolean } = {},
  ): Promise<FillResult | null> {
    const r = await this.transport.send<FillResult>({
      type: "cs.fill",
      vaultId,
      recordId,
      kind,
      fieldsVisible: fieldsVisible(),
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
            void this.requestFill(anchor, kind, vaultId, recordId, fieldsVisible, view.next).then(
              resolve,
            );
          },
        });
      });
    }
    this.menu.show(anchor, { kind: "message", message: t(`refusal_${res.reason}`) });
    return res;
  }

  /**
   * Fills a login form. Only visible fields are written: a hidden password field means the page
   * may be harvesting, so nothing is filled; a hidden username field (the password step of a
   * two-step sign-in) is just skipped.
   */
  async fillLoginItem(
    anchor: HTMLElement | null,
    form: LoginForm,
    vaultId: string,
    recordId: string,
    confirmInsecure = false,
  ): Promise<boolean> {
    const fieldsVisible = () => {
      if (form.password && !this.visible(form.password)) return false;
      return this.visible(form.username) || this.visible(form.password);
    };
    const res = await this.requestFill(
      anchor,
      "login",
      vaultId,
      recordId,
      fieldsVisible,
      confirmInsecure ? { insecure: true } : {},
    );
    if (!res?.filled) return false;
    // Re-check right before writing: a field hidden since the request gets nothing.
    if (form.password && !this.visible(form.password)) return false;
    this.markFilling();
    fillLogin(form, res.values, (el) => isFillable(el) && this.visible(el));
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
    const els = fields.map((f) => f.el);
    const res = await this.requestFill(
      anchor,
      kind,
      vaultId,
      recordId,
      () => els.length > 0 && allVisible(els, this.win, this.ownHosts()),
    );
    if (!res?.filled) return false;
    // Re-check right before writing: a field hidden since the request gets nothing.
    this.markFilling();
    fillSlotted(
      fields.filter((f) => isFillable(f.el) && allVisible([f.el], this.win, this.ownHosts())),
      res.values,
    );
    this.menu.hide();
    return true;
  }

  /** Is focus inside a child frame of this document? */
  private focusInChildFrame(): boolean {
    return deepActiveElement(this.win.document) instanceof HTMLIFrameElement;
  }

  /** Should this frame act on a tab-wide command? The focused frame does; else the top frame. */
  private actsOnCommand(): boolean {
    if (this.win.top === this.win) return !this.focusInChildFrame();
    return this.win.document.hasFocus() && !this.focusInChildFrame();
  }

  async onTabMessage(m: TabMessage): Promise<TabFillResult> {
    const isTop = this.win.top === this.win;
    if (m.type === "tab.generateAndFill") {
      if (!this.actsOnCommand()) return { handled: false };
      const el = deepActiveElement(this.win.document);
      if (!(el instanceof HTMLInputElement) || !isFillable(el) || !this.visible(el))
        return { handled: false };
      const r = await this.transport.send<string>({ type: "cs.generate" });
      if (!r.ok) return { handled: false };
      this.markFilling();
      setValue(el, r.data);
      const form = this.formOf(el, true);
      for (const p of form?.newPasswords ?? []) if (p !== el && isFillable(p)) setValue(p, r.data);
      return { handled: true };
    }
    // Second round after the top frame found nothing to fill: subframes only.
    if (m.frames && isTop) return { handled: false };
    if (m.frames === "focused" && !this.actsOnCommand()) return { handled: false };
    this.scan();
    if (m.vaultId && m.recordId) {
      const form = this.pickForm();
      if (!form) return { handled: false };
      await this.fillLoginItem(
        this.anchorOf(form),
        form,
        m.vaultId,
        m.recordId,
        m.confirmInsecure ?? false,
      );
      return { handled: true };
    }
    if (!m.frames && !this.actsOnCommand())
      return { handled: false, ...(isTop ? { delegate: "focused" as const } : {}) };
    const active = deepActiveElement(this.win.document);
    const form = this.formOf(active) ?? this.pickForm();
    if (form) {
      const matches = await this.matches(true);
      const best = matches?.logins.find((l) => l.autofill);
      const anchor = this.anchorOf(form);
      if (best) await this.fillLoginItem(anchor, form, best.vaultId, best.recordId);
      else if (matches && anchor) this.showLoginMenu(anchor, form, matches);
      return { handled: true };
    }
    // Card / identity forms fill only from an explicit pick in the inline menu.
    if (active instanceof HTMLInputElement && classifyField(active)) {
      await this.onFocus({ target: active } as unknown as Event, true);
      return { handled: true };
    }
    return { handled: false, ...(isTop ? { delegate: "sub" as const } : {}) };
  }

  private pickForm(): LoginForm | undefined {
    const shown = (f: LoginForm) =>
      [f.password, f.username, ...f.newPasswords].some((el) => this.visible(el));
    return (
      this.st.logins.find((f) => f.kind === "login" && shown(f)) ??
      this.st.logins.find((f) => shown(f))
    );
  }

  /** Where the inline menu opens for a form: its first visible field. */
  private anchorOf(form: LoginForm): HTMLElement | null {
    const fields = [form.username, form.password, ...form.newPasswords];
    return fields.find((el) => this.visible(el)) ?? fields.find(Boolean) ?? null;
  }

  // ------------------------------------------------------------------- save / update

  private onInput(e: Event): void {
    const el = targetOf(e);
    if (!(el instanceof HTMLInputElement)) return;
    const type = el.type.toLowerCase();
    if (!["", "text", "email", "tel", "password", "number", "url"].includes(type)) return;
    this.lastValues.set(el, el.value);
    if (el.value && isPasswordField(el)) this.touched.add(el);
  }

  /** The field's value, or the last one seen if the page has since cleared it. */
  private valueOf(el: HTMLInputElement | null | undefined): string {
    if (!el) return "";
    return el.value || this.lastValues.get(el) || "";
  }

  /** Gone from the page: removed, or hidden (not merely covered by a loading overlay). */
  private gone(el: HTMLInputElement): boolean {
    if (!el.isConnected) return true;
    const v = checkVisible(el, this.win, this.ownHosts());
    return !v.visible && v.reason !== "covered" && v.reason !== "offscreen";
  }

  private primaryOf(form: LoginForm): HTMLInputElement | null {
    return form.password ?? form.newPasswords[0] ?? null;
  }

  private hasVisibleForm(kind: LoginFormKind): boolean {
    return this.st.logins.some((f) => {
      const p = this.primaryOf(f);
      return f.kind === kind && !!p && !this.gone(p);
    });
  }

  private onSubmit(e: Event): void {
    const target = targetOf(e) ?? (e.target as Element | null);
    if (!(target instanceof HTMLFormElement)) return;
    let form = this.st.logins.find((f) => f.form === target);
    if (!form) {
      this.scan();
      form = this.st.logins.find((f) => f.form === target);
    }
    if (!form) return;
    const submitter = (e as SubmitEvent).submitter;
    if (submitter) {
      const role = classifyControl(submitter, form.kind);
      // A "Sign in with Google" or reveal button that happens to submit the form.
      if (role === "toggle" || role === "away") return;
    }
    this.captureSubmit(form);
  }

  private onClick(e: Event): void {
    const path = typeof e.composedPath === "function" ? e.composedPath() : [e.target];
    const els = path.filter((n): n is Element => n instanceof Element).slice(0, 8);
    const first = els[0];
    if (!first) return;
    if (this.ownHosts().some((h) => h && composedContains(h, first))) return;
    const ctrl = els.find((el) => el.matches(CONTROL_SELECTOR)) ?? null;
    const target = ctrl ?? first;
    const inForm = this.st.logins.find((f) => f.form && composedContains(f.form, target));
    // A control of some other form (a search box, a newsletter) is not about the login.
    if (!inForm && composedClosest(target, "form")) return;
    const formless = inForm ? undefined : this.st.logins.find((f) => !f.form && this.hasValues(f));
    const form = inForm ?? formless;
    if (!form) return;
    if (!ctrl) {
      // A plain element inside a <form> (custom buttons): maybe a submit, if the form goes away.
      if (inForm && !first.closest("input, select, textarea, label, option"))
        this.noteIntent(inForm);
      return;
    }
    let role = classifyControl(ctrl, form.kind);
    // A link that is not a sign-in action leaves the page.
    if (
      role === "unknown" &&
      ctrl.matches("a[href]") &&
      !/^(#|javascript:)/i.test(ctrl.getAttribute("href") ?? "")
    )
      role = "away";
    if (role === "toggle") return;
    if (role === "away") {
      this.lastAway = Date.now();
      this.intent = null;
      return;
    }
    if (role === "submit" || isSubmitButton(ctrl)) {
      this.captureSubmit(form);
      return;
    }
    // Ambiguous: only inside the form, or inside a form-less login's own field group.
    if (inForm || (formless && composedContains(this.loginBox(formless), ctrl)))
      this.noteIntent(form);
  }

  /**
   * A form-less login's own area: the closest element holding all its fields. Ambiguous clicks
   * elsewhere on the page (menus, navigation) are not about this login.
   */
  private loginBox(f: LoginForm): Element {
    const fields = [f.username, f.password, ...f.newPasswords].filter(
      (x): x is HTMLInputElement => !!x,
    );
    const first = fields[0];
    if (!first) return f.root;
    let box: Element | null = first.parentElement;
    while (box && !fields.every((x) => composedContains(box as Element, x)))
      box = box.parentElement;
    return box ?? f.root;
  }

  private hasValues(f: LoginForm): boolean {
    if (f.kind === "username") return !!this.valueOf(f.username);
    return !!(this.valueOf(f.password) || f.newPasswords.some((p) => this.valueOf(p)));
  }

  /** An ambiguous click: watch the form for a few seconds; if it goes away, it was a submit. */
  private noteIntent(form: LoginForm): void {
    this.intent = { root: form.root, at: Date.now() };
    if (this.intentTimer) this.win.clearInterval(this.intentTimer);
    const started = Date.now();
    this.intentTimer = this.win.setInterval(() => {
      if (Date.now() - started > INTENT_WINDOW_MS / 2) {
        if (this.intentTimer) this.win.clearInterval(this.intentTimer);
        this.intentTimer = null;
        return;
      }
      this.scan();
    }, 300);
  }

  private intentFor(root: Element): boolean {
    const i = this.intent;
    return (
      !!i &&
      Date.now() - i.at <= INTENT_WINDOW_MS &&
      (i.root === root || composedContains(i.root, root) || composedContains(root, i.root))
    );
  }

  /**
   * Forms from the previous scan whose (typed) password field has since been removed or hidden:
   * after an ambiguous click in that form, that is how `fetch` sign-ins look.
   */
  private checkVanished(prev: readonly LoginForm[]): void {
    for (const f of prev) {
      if (!this.intentFor(f.root) || Date.now() - this.lastAway < AWAY_GRACE_MS) continue;
      if (f.kind === "username") {
        if (f.username && this.gone(f.username) && this.valueOf(f.username))
          this.rememberStepUser(this.valueOf(f.username));
        continue;
      }
      const primary = this.primaryOf(f);
      if (!primary || !this.touched.has(primary)) continue;
      const value = this.valueOf(primary);
      if (!value || this.capturedValue.get(primary) === value || !this.gone(primary)) continue;
      // The page swapped in a new input holding the same password ("show password"): no submit.
      if (this.adoptReplacement(f, primary, value)) continue;
      this.captureSubmit(f);
    }
  }

  private adoptReplacement(form: LoginForm, old: HTMLInputElement, value: string): boolean {
    const root = form.root.isConnected ? form.root : this.win.document.body;
    if (!root) return false;
    const twin = deepQueryAll<HTMLInputElement>(root, "input").find(
      (i) => i !== old && i.value === value && !this.gone(i),
    );
    if (!twin) return false;
    if (!isPasswordField(twin)) {
      rememberPasswordField(twin);
      this.scheduleScan();
    }
    this.touched.add(twin);
    this.lastValues.set(twin, value);
    return true;
  }

  private onPageHide(): void {
    if (Date.now() - this.lastAway < AWAY_GRACE_MS) return;
    for (const f of this.st.logins) {
      if (!this.intentFor(f.root)) continue;
      const primary = this.primaryOf(f);
      if (f.kind === "username" || (primary && this.touched.has(primary))) this.captureSubmit(f);
    }
  }

  private rememberStepUser(value: string): void {
    const v = value.trim();
    if (!v || v.length > 512) return;
    if (this.stepUser?.value === v && Date.now() - this.stepUser.at < 1000) return;
    this.stepUser = { value: v, at: Date.now() };
    void this.transport.send({ type: "cs.stepUsername", username: v });
  }

  /**
   * The username for a submit: the username field, else what a password-only step shows (a
   * hidden or read-only input, or the address printed by the form), else step one's username.
   * Left empty, the background fills in step one's username from an earlier page of this tab.
   */
  private usernameFor(form: LoginForm): string {
    const typed = this.valueOf(form.username).trim();
    if (typed) return typed;
    const shown = stepUsername(form);
    if (shown) return shown;
    if (this.stepUser && Date.now() - this.stepUser.at < STEP_USER_TTL_MS)
      return this.stepUser.value;
    return "";
  }

  captureSubmit(form: LoginForm): void {
    if (form.kind === "username") {
      const u = this.valueOf(form.username);
      if (u) this.rememberStepUser(u);
      return;
    }
    const password = this.valueOf(form.password);
    const fresh = form.newPasswords.map((p) => this.valueOf(p));
    const newPassword = fresh[0] ?? "";
    if (!password && !newPassword) return;
    if (form.password && !isPasswordField(form.password)) return;
    // Only the current password so far: the change form is not complete.
    if (form.kind === "change" && !newPassword) return;
    // A confirmation that differs from the new password: the page will refuse it.
    if (confirmMismatch(fresh)) return;
    const username = this.usernameFor(form);
    for (const el of [form.password, ...form.newPasswords])
      if (el) this.capturedValue.set(el, this.valueOf(el));
    const key = `${username}\u0000${password}\u0000${newPassword}`;
    if (key === this.lastSubmit) return;
    this.lastSubmit = key;
    this.intent = null;
    const kind = form.kind === "change" || form.kind === "signup" ? form.kind : "login";
    void this.transport
      .send<{ show: boolean }>({
        type: "cs.submitted",
        username,
        password,
        ...(newPassword ? { newPassword } : {}),
        kind,
      })
      .then((r) => {
        // Pages that do not navigate: show the bar once the sign-in looks done.
        if (r.ok && r.data.show && this.win.top === this.win) this.watchForSuccess(form);
      });
  }

  /**
   * After a submit on a page that stays: the bar appears once the form is gone (or, for sign-up
   * and change forms, emptied). A form still showing after SUCCESS_WAIT_MS most likely failed;
   * if the page navigates instead, the next page decides.
   */
  private watchForSuccess(form: LoginForm): void {
    if (this.successTimer) this.win.clearInterval(this.successTimer);
    const started = Date.now();
    const stop = () => {
      if (this.successTimer) this.win.clearInterval(this.successTimer);
      this.successTimer = null;
    };
    const tick = () => {
      if (this.bar.open) return stop();
      if (this.signInLooksDone(form)) {
        stop();
        void this.checkPendingSave();
      } else if (Date.now() - started > SUCCESS_WAIT_MS) {
        // The sign-in form is still (or again) on screen: the attempt most likely failed.
        stop();
        this.dropPending();
      }
    };
    this.successTimer = this.win.setInterval(tick, 400);
  }

  /** Forgets this tab's pending login (a failed attempt), so no later page offers it. */
  private dropPending(): void {
    void this.transport.send({ type: "cs.saveAction", action: "dismiss" });
  }

  private signInLooksDone(form: LoginForm): boolean {
    const fields = (form.kind === "login" ? [form.password] : form.newPasswords).filter(
      (f): f is HTMLInputElement => !!f,
    );
    if (!fields.length) return true;
    if (form.kind !== "login" && fields.every((f) => f.isConnected && !f.value)) return true;
    if (!fields.every((f) => this.gone(f))) return false;
    // Re-rendered with a fresh form of the same kind (an error message, a new attempt).
    this.scan();
    return !this.hasVisibleForm(form.kind);
  }

  private async fetchPending(): Promise<PendingSaveView | null> {
    const r = await this.transport.send<PendingSaveView | null>({ type: "cs.pendingSave" });
    return r.ok ? r.data : null;
  }

  /**
   * A new page in this tab: show the bar for a login submitted on the previous page, unless the
   * same site shows its sign-in form again (the attempt most likely failed: forget it, so a
   * later page doesn't offer the wrong password).
   */
  private async checkPendingAfterLoad(): Promise<void> {
    // A login submitted on this page already has its own success watch.
    if (this.bar.open || this.lastSubmit) return;
    this.scan();
    const v = await this.fetchPending();
    if (!v || this.bar.open || this.lastSubmit) return;
    if (v.kind === "login" && !v.crossSite && this.hasVisibleForm("login")) {
      this.dropPending();
      return;
    }
    this.showBar(v);
  }

  async checkPendingSave(): Promise<void> {
    if (this.bar.open) return;
    const v = await this.fetchPending();
    if (v && !this.bar.open) this.showBar(v);
  }

  private showBar(v: PendingSaveView): void {
    this.bar.show({
      mode: v.mode,
      title: v.title,
      username: v.username,
      host: v.host,
      crossSite: v.crossSite,
      onAction: (action) => void this.transport.send({ type: "cs.saveAction", action }),
    });
  }
}
