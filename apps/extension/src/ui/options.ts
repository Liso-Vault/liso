// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Options page: server, auto-lock, clipboard clear, unlock with passkey, theme, autofill
 * toggles, sign out. Opens in a tab, so the passkey prompt can run here.
 */
import { browser } from "wxt/browser";
import { t } from "../lib/i18n.ts";
import type { StatusData } from "../lib/messages.ts";
import type { PasskeyInfo, PasskeyListData } from "../lib/passkeys.ts";
import type { PinStatusData } from "../lib/pin.ts";
import {
  AUTO_LOCK_CHOICES,
  CLIPBOARD_CHOICES,
  LISO_CLOUD_URL,
  normalizeServerInput,
  type Settings,
} from "../lib/settings.ts";
import { applyTheme, call, errorText } from "./api.ts";
import { clear, h } from "./dom.ts";
import { planSection } from "./gift-panel.ts";
import { type IconName, icon, passwordField } from "./icons.ts";
import { enrollPasskey } from "./passkey-flow.ts";
import { type CredentialsLike, passkeySupported } from "./webauthn.ts";

function sectionHeader(title: string, ic: IconName, danger = false): HTMLElement {
  return h(
    "div",
    { class: danger ? "sec-head danger" : "sec-head" },
    h("span", { class: "sec-icon" }, icon(ic, 15)),
    h("h2", { text: title }),
  );
}

export async function startOptions(app: HTMLElement): Promise<void> {
  document.title = `${t("extName")} · ${t("actionSettings")}`;
  let settings = await call<Settings>({ type: "settings.get" });
  const status = await call<StatusData>({ type: "status" });
  applyTheme(settings.theme);

  const toast = h("div", { class: "toast", attrs: { role: "status", "aria-live": "polite" } });
  let toastTimer: ReturnType<typeof setTimeout> | null = null;
  const showToast = (msg: string) => {
    clear(toast);
    toast.append(icon("check", 14), h("span", { text: msg }));
    toast.classList.add("show");
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toast.classList.remove("show"), 1800);
  };

  const save = async (patch: Partial<Settings>) => {
    try {
      settings = await call<Settings>({ type: "settings.set", patch });
      applyTheme(settings.theme);
      showToast(t("statusSaved"));
    } catch (ex) {
      showToast(errorText(ex));
    }
  };

  const select = <T extends string | number>(
    label: string,
    value: T,
    choices: readonly { value: T; label: string }[],
    onChange: (v: T) => void,
  ) => {
    const sel = h("select", { class: "input", attrs: { "aria-label": label } });
    for (const c of choices) {
      const o = h("option", { value: String(c.value), text: c.label });
      if (c.value === value) o.selected = true;
      sel.append(o);
    }
    sel.addEventListener("change", () => {
      const raw = sel.value;
      const hit = choices.find((c) => String(c.value) === raw);
      if (hit) onChange(hit.value);
    });
    return h("div", { class: "field" }, h("label", { text: label }), sel);
  };

  const toggle = (label: string, value: boolean, onChange: (v: boolean) => void) => {
    const box = h("input", { type: "checkbox", checked: value });
    box.addEventListener("change", () => onChange(box.checked));
    return h(
      "label",
      { class: "switch-row" },
      h("span", { class: "switch-label", text: label }),
      h("span", { class: "switch" }, box, h("span", { class: "switch-track" })),
    );
  };

  const navItems: { id: string; label: string; ic: IconName }[] = [];
  const addNav = (id: string, label: string, ic: IconName) => navItems.push({ id, label, ic });

  // ---- server
  addNav("sec-server", t("labelServer"), "globe");
  const server = h(
    "section",
    { attrs: { id: "sec-server" } },
    sectionHeader(t("labelServer"), "globe"),
  );
  if (status.enrolled) {
    server.append(
      h(
        "div",
        { class: "info-box" },
        h("span", { class: "mono", text: status.serverUrl ?? "" }),
        ...(status.lisoId
          ? [h("span", { class: "muted", text: t("labelLisoId", [status.lisoId]) })]
          : []),
      ),
      h("p", { class: "muted m-0 mt-2", text: t("serverLockedHint") }),
    );
  } else {
    const url = h("input", {
      class: "input",
      type: "url",
      value: settings.selfHostedUrl,
      placeholder: "https://sync.example.com",
      attrs: { "aria-label": t("labelServerUrl") },
    });
    const err = h("div", { class: "error" });
    server.append(
      select(
        t("labelServerMode"),
        settings.serverMode,
        [
          { value: "cloud", label: `${t("serverCloud")} (${new URL(LISO_CLOUD_URL).host})` },
          { value: "self", label: t("serverSelf") },
        ],
        (v) => void save({ serverMode: v }),
      ),
      h("div", { class: "field" }, h("label", { text: t("labelServerUrl") }), url),
      err,
      h("button", {
        class: "btn primary",
        text: t("actionSave"),
        on: {
          click: async () => {
            err.textContent = "";
            const n = normalizeServerInput(url.value);
            if (!n) {
              err.textContent = t("error_bad_server_url");
              return;
            }
            const ok = await browser.permissions
              .request({ origins: [`${new URL(n).origin}/*`] })
              .catch(() => false);
            if (!ok) {
              err.textContent = t("error_permission_denied");
              return;
            }
            await save({ selfHostedUrl: n, serverMode: "self" });
          },
        },
      }),
    );
  }

  // ---- plan: "Have a Code?"
  const plan = await planSection({ status, call });
  if (plan) {
    plan.id = "sec-plan";
    addNav("sec-plan", t("gift_section_plan"), "gift");
  }

  // ---- security
  addNav("sec-security", t("sectionSecurity"), "shield");
  const minutes = (m: number) => (m === 0 ? t("autoLockBrowserClose") : t("minutesN", [String(m)]));
  const seconds = (s: number) => (s === 0 ? t("clipboardNever") : t("secondsN", [String(s)]));
  const security = h(
    "section",
    { attrs: { id: "sec-security" } },
    sectionHeader(t("sectionSecurity"), "shield"),
    select(
      t("labelAutoLock"),
      settings.autoLockMinutes,
      AUTO_LOCK_CHOICES.map((m) => ({ value: m as number, label: minutes(m) })),
      (v) => void save({ autoLockMinutes: v }),
    ),
    select(
      t("labelClipboardClear"),
      settings.clipboardClearSeconds,
      CLIPBOARD_CHOICES.map((s) => ({ value: s as number, label: seconds(s) })),
      (v) => void save({ clipboardClearSeconds: v }),
    ),
    h("p", {
      class: "muted m-0 mt-2",
      text: "Liso does not request clipboardRead permission, so auto-clear clears the clipboard after the timeout even if you copied something else in the meantime.",
    }),
  );

  // ---- PIN unlock
  const pinSec = status.enrolled ? await pinSection(status, showToast) : null;
  if (pinSec) {
    pinSec.id = "sec-pin";
    addNav("sec-pin", "PIN", "pin");
  }

  // ---- unlock with passkey
  const passkeys =
    status.enrolled && (await passkeySupported()) ? await passkeySection(status) : null;
  if (passkeys) {
    passkeys.id = "sec-passkeys";
    addNav("sec-passkeys", t("sectionPasskey"), "passkey");
  }

  // ---- autofill
  addNav("sec-autofill", t("sectionAutofill"), "zap");
  const neverList = h("p", {
    class: "muted m-0",
    text: settings.neverSave.join(", ") || t("neverSaveEmpty"),
  });
  const autofill = h(
    "section",
    { attrs: { id: "sec-autofill" } },
    sectionHeader(t("sectionAutofill"), "zap"),
    toggle(t("labelInlineMenu"), settings.inlineMenu, (v) => void save({ inlineMenu: v })),
    toggle(t("labelOfferSave"), settings.offerSave, (v) => void save({ offerSave: v })),
    toggle(t("labelTotpAutoCopy"), settings.totpAutoCopy, (v) => void save({ totpAutoCopy: v })),
    toggle(
      t("labelPasskeyProvider"),
      settings.passkeyProvider,
      (v) => void save({ passkeyProvider: v }),
    ),
    h(
      "div",
      { class: "never-box" },
      h(
        "div",
        { class: "row" },
        h("strong", { class: "text-sm", text: t("labelNeverSave") }),
        h("span", { class: "spacer" }),
        settings.neverSave.length
          ? h("button", {
              class: "btn small",
              text: t("actionClearList"),
              on: {
                click: async (e) => {
                  const b = e.currentTarget as HTMLButtonElement;
                  await save({ neverSave: [] });
                  neverList.textContent = t("neverSaveEmpty");
                  b.remove();
                },
              },
            })
          : null,
      ),
      neverList,
      h("p", { class: "muted m-0 mt-2", text: t("shortcutHint") }),
    ),
  );

  // ---- appearance (segmented theme picker!)
  addNav("sec-appearance", t("sectionAppearance"), "sun");
  const themeChoices: { value: Settings["theme"]; label: string; ic: IconName }[] = [
    { value: "system", label: t("themeSystem"), ic: "monitor" },
    { value: "light", label: t("themeLight"), ic: "sun" },
    { value: "dark", label: t("themeDark"), ic: "moon" },
  ];
  const themeSeg = h("div", { class: "seg" });
  const themeBtns = themeChoices.map((c) => {
    const b = h(
      "button",
      {
        type: "button",
        attrs: { "aria-pressed": String(settings.theme === c.value) },
        on: {
          click: () => {
            for (const x of themeBtns)
              x.btn.setAttribute("aria-pressed", String(x.value === c.value));
            void save({ theme: c.value });
          },
        },
      },
      icon(c.ic, 14),
      h("span", { text: c.label }),
    );
    themeSeg.append(b);
    return { value: c.value, btn: b };
  });
  const appearance = h(
    "section",
    { attrs: { id: "sec-appearance" } },
    sectionHeader(t("sectionAppearance"), "sun"),
    h("div", { class: "field m-0" }, h("label", { text: t("labelTheme") }), themeSeg),
  );

  // ---- support
  addNav("sec-support", t("sectionSupport"), "help");
  const support = h(
    "section",
    { attrs: { id: "sec-support" } },
    sectionHeader(t("sectionSupport"), "help"),
    h("p", { class: "muted m-0 mb-3", text: t("supportHint") }),
    h(
      "div",
      { class: "row wrap" },
      h(
        "a",
        {
          class: "btn",
          attrs: { href: "mailto:hello@lisovault.com?subject=Liso%20Extension%20Support" },
        },
        icon("mail", 15),
        h("span", { text: t("actionEmailSupport") }),
      ),
      h(
        "a",
        {
          class: "btn",
          attrs: {
            href: "https://lisovault.com/support",
            target: "_blank",
            rel: "noopener noreferrer",
          },
        },
        icon("externalLink", 15),
        h("span", { text: t("actionHelpWebsite") }),
      ),
    ),
  );

  // ---- account (with inline confirm!)
  let account: HTMLElement | null = null;
  if (status.enrolled) {
    addNav("sec-account", t("sectionAccount"), "logOut");
    const confirmHost = h("div", {});
    const signOutBtn = h(
      "button",
      {
        class: "btn danger",
        type: "button",
        on: {
          click: () => {
            clear(confirmHost);
            confirmHost.append(
              h(
                "div",
                { class: "confirm-card", attrs: { role: "alertdialog" } },
                h("p", { text: t("confirmSignOut") }),
                h(
                  "div",
                  { class: "row" },
                  h("span", { class: "spacer" }),
                  h("button", {
                    class: "btn small",
                    type: "button",
                    text: t("actionCancel"),
                    on: { click: () => clear(confirmHost) },
                  }),
                  h("button", {
                    class: "btn small danger",
                    type: "button",
                    text: t("actionSignOut"),
                    on: {
                      click: async () => {
                        await call({ type: "signout" });
                        window.location.reload();
                      },
                    },
                  }),
                ),
              ),
            );
          },
        },
      },
      icon("logOut", 15),
      h("span", { text: t("actionSignOut") }),
    );
    account = h(
      "section",
      { attrs: { id: "sec-account" } },
      sectionHeader(t("sectionAccount"), "logOut", true),
      h("p", { class: "muted m-0 mb-3", text: t("signOutHint") }),
      signOutBtn,
      confirmHost,
    );
  }

  const sidebar = h(
    "aside",
    { class: "options-nav" },
    h(
      "div",
      { class: "options-brand" },
      h("img", { src: "/icon/48.png", alt: "" }),
      h(
        "div",
        {},
        h("h1", { text: t("extName") }),
        h("span", { class: "sub", text: t("actionSettings") }),
      ),
    ),
    ...navItems.map((n) =>
      h(
        "a",
        { class: "nav-link", attrs: { href: `#${n.id}` } },
        icon(n.ic, 15),
        h("span", { text: n.label }),
      ),
    ),
  );

  const main = h(
    "div",
    { class: "options-main" },
    server,
    ...(plan ? [plan] : []),
    security,
    ...(pinSec ? [pinSec] : []),
    ...(passkeys ? [passkeys] : []),
    autofill,
    appearance,
    support,
    ...(account ? [account] : []),
  );

  clear(app);
  app.append(h("div", { class: "options-shell" }, sidebar, main), toast);
}

/** Options section: list, add (after the master password) and remove passkeys on this device. */
async function passkeySection(status: StatusData): Promise<HTMLElement | null> {
  let data: PasskeyListData;
  try {
    data = await call<PasskeyListData>({ type: "passkey.list" });
  } catch {
    return null;
  }
  const section = h("section", {});
  const err = h("div", { class: "error", attrs: { role: "alert" } });
  const note = h("div", { class: "saved", attrs: { role: "status" } });
  const creds = navigator.credentials as unknown as CredentialsLike;

  const row = (p: PasskeyInfo) => {
    const kind =
      p.attachment === "platform"
        ? t("passkeyPlatform")
        : p.attachment === "cross-platform"
          ? t("passkeyRoaming")
          : t("passkeyGeneric");
    const added = t("passkeyAdded", [new Date(p.createdAt).toLocaleDateString()]);
    const confirmSlot = h("div", {});
    return h(
      "div",
      {},
      h(
        "div",
        { class: "passkey-row" },
        icon("passkey", 16),
        h("span", { class: "text-base", text: `${kind} · ${added}` }),
        h("span", { class: "spacer" }),
        status.unlocked
          ? h(
              "button",
              {
                class: "btn small danger",
                type: "button",
                on: {
                  click: () => {
                    clear(confirmSlot);
                    confirmSlot.append(
                      h(
                        "div",
                        { class: "confirm-card", attrs: { role: "alertdialog" } },
                        h("p", { text: t("confirmRemovePasskey") }),
                        h(
                          "div",
                          { class: "row" },
                          h("span", { class: "spacer" }),
                          h("button", {
                            class: "btn small",
                            type: "button",
                            text: t("actionCancel"),
                            on: { click: () => clear(confirmSlot) },
                          }),
                          h("button", {
                            class: "btn small danger",
                            type: "button",
                            text: t("actionRemove"),
                            on: {
                              click: async () => {
                                try {
                                  data = await call<PasskeyListData>({
                                    type: "passkey.remove",
                                    id: p.id,
                                  });
                                  render();
                                } catch (ex) {
                                  err.textContent = errorText(ex);
                                }
                              },
                            },
                          }),
                        ),
                      ),
                    );
                  },
                },
              },
              icon("trash", 13),
              h("span", { text: t("actionRemove") }),
            )
          : null,
      ),
      confirmSlot,
    );
  };

  const addForm = () => {
    const pw = h("input", {
      class: "input",
      type: "password",
      autocomplete: "current-password",
      attrs: { "aria-label": t("labelMasterPassword") },
    });
    const submit = h("button", { class: "btn primary", type: "submit", text: t("actionContinue") });
    const form = h(
      "form",
      { class: "card mt-3" },
      h("p", {
        class: "muted m-0 mb-2",
        text: t("passkeyPasswordPrompt"),
      }),
      h(
        "div",
        { class: "field" },
        h("label", { text: t("labelMasterPassword") }),
        passwordField(pw),
      ),
      h(
        "div",
        { class: "row" },
        h("button", {
          class: "btn",
          type: "button",
          text: t("actionCancel"),
          on: { click: () => render() },
        }),
        h("span", { class: "spacer" }),
        submit,
      ),
    );
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      if (!pw.value) return;
      err.textContent = "";
      submit.disabled = true;
      submit.textContent = t("statusWorking");
      try {
        data = await enrollPasskey(creds, call, pw.value);
        pw.value = "";
        render();
        note.textContent = t("passkeyAddedStatus");
      } catch (ex) {
        err.textContent = errorText(ex);
        submit.disabled = false;
        submit.textContent = t("actionContinue");
      }
    });
    return { form, pw };
  };

  const render = () => {
    clear(section);
    note.textContent = "";
    section.append(
      sectionHeader(t("sectionPasskey"), "passkey"),
      h("p", { class: "muted m-0 mb-3", text: t("passkeyIntro") }),
    );
    if (!data.rpId) {
      section.append(
        h(
          "div",
          { class: "warn" },
          icon("alert", 15),
          h("span", { text: t("passkeyNeedsDomain") }),
        ),
      );
      return;
    }
    if (data.passkeys.length && !data.passwordFresh)
      section.append(
        h(
          "div",
          { class: "warn" },
          icon("alert", 15),
          h("span", { text: t("error_passkey_expired") }),
        ),
      );
    if (data.passkeys.length) for (const p of data.passkeys) section.append(row(p));
    else section.append(h("p", { class: "muted", text: t("passkeyNone") }));
    if (!status.unlocked) {
      section.append(h("p", { class: "muted", text: t("passkeyLockedHint") }));
    } else {
      const addBtn = h(
        "button",
        {
          class: "btn mt-2",
          type: "button",
          on: {
            click: async (e) => {
              if (status.hasPassword !== false) {
                const { form, pw } = addForm();
                (e.currentTarget as HTMLElement).replaceWith(form);
                pw.focus();
                return;
              }
              const btn = e.currentTarget as HTMLButtonElement;
              err.textContent = "";
              btn.disabled = true;
              btn.textContent = t("statusWorking");
              try {
                data = await enrollPasskey(creds, call, "");
                render();
                note.textContent = t("passkeyAddedStatus");
              } catch (ex) {
                err.textContent = errorText(ex);
                btn.disabled = false;
                btn.replaceChildren(
                  icon("passkey", 15),
                  h("span", { text: t("actionAddPasskey") }),
                );
              }
            },
          },
        },
        icon("passkey", 15),
        h("span", { text: t("actionAddPasskey") }),
      );
      section.append(addBtn);
    }
    section.append(err, note);
  };
  render();
  return section;
}

/** Options section: set, update, or remove hardened PIN unlock (5-attempt wipe). */
async function pinSection(
  status: StatusData,
  showToast: (msg: string) => void,
): Promise<HTMLElement | null> {
  let pinData: PinStatusData;
  try {
    pinData = await call<PinStatusData>({ type: "pin.status" });
  } catch {
    return null;
  }
  const section = h("section", {});
  const err = h("div", { class: "error", attrs: { role: "alert" } });

  const render = () => {
    clear(section);
    err.textContent = "";
    section.append(
      sectionHeader("PIN", "pin"),
      h("p", {
        class: "muted m-0 mb-3",
        text: "Unlock Liso quickly with a local PIN (4–32 characters). After 5 failed attempts, the PIN key is wiped and your master password is required.",
      }),
    );
    if (!status.unlocked) {
      section.append(h("p", { class: "muted m-0", text: t("passkeyLockedHint") }));
      return;
    }

    const pinInput = h("input", {
      class: "input",
      type: "password",
      inputMode: "numeric",
      maxLength: 32,
      placeholder: "••••",
      autocomplete: "new-password",
      attrs: { "aria-label": "PIN" },
    });
    const requireOnRestart = h("input", {
      type: "checkbox",
      checked: !pinData.persistAcrossRestart,
    });
    const saveBtn = h("button", {
      class: "btn primary",
      type: "submit",
      text: t("actionSave"),
    });
    const form = h(
      "form",
      { class: "stack" },
      h("div", { class: "field m-0" }, h("label", { text: "PIN" }), passwordField(pinInput)),
      h(
        "label",
        { class: "switch-row" },
        h("span", {
          class: "switch-label",
          text: "Require master password on browser restart",
        }),
        h("span", { class: "switch" }, requireOnRestart, h("span", { class: "switch-track" })),
      ),
      err,
      h(
        "div",
        { class: "row" },
        saveBtn,
        pinData.enabled
          ? h(
              "button",
              {
                class: "btn danger",
                type: "button",
                on: {
                  click: async () => {
                    pinData = await call<PinStatusData>({ type: "pin.remove" });
                    showToast(t("statusSaved"));
                    render();
                  },
                },
              },
              icon("trash", 14),
              h("span", { text: t("actionRemove") }),
            )
          : null,
      ),
    );
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      err.textContent = "";
      if (pinInput.value.length < 4) {
        err.textContent = "PIN must be at least 4 characters.";
        return;
      }
      saveBtn.disabled = true;
      try {
        pinData = await call<PinStatusData>({
          type: "pin.set",
          pin: pinInput.value,
          persistAcrossRestart: !requireOnRestart.checked,
        });
        pinInput.value = "";
        showToast(t("statusSaved"));
        render();
      } catch (ex) {
        err.textContent = errorText(ex);
        saveBtn.disabled = false;
      }
    });
    section.append(form);
  };
  render();
  return section;
}
