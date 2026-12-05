// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Options page: server, auto-lock, clipboard clear, unlock with passkey, theme, autofill
 * toggles, sign out. Opens in a tab, so the passkey prompt can run here.
 */
import { browser } from "wxt/browser";
import { t } from "../lib/i18n.ts";
import type { StatusData } from "../lib/messages.ts";
import type { PasskeyInfo, PasskeyListData } from "../lib/passkeys.ts";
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
import { enrollPasskey } from "./passkey-flow.ts";
import { type CredentialsLike, passkeySupported } from "./webauthn.ts";

export async function startOptions(app: HTMLElement): Promise<void> {
  document.title = `${t("extName")} · ${t("actionSettings")}`;
  let settings = await call<Settings>({ type: "settings.get" });
  const status = await call<StatusData>({ type: "status" });
  applyTheme(settings.theme);
  const saved = h("div", { class: "saved", attrs: { role: "status" } });

  const save = async (patch: Partial<Settings>) => {
    try {
      settings = await call<Settings>({ type: "settings.set", patch });
      applyTheme(settings.theme);
      saved.textContent = t("statusSaved");
    } catch (ex) {
      saved.textContent = errorText(ex);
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

  const check = (label: string, value: boolean, onChange: (v: boolean) => void) => {
    const box = h("input", { type: "checkbox", checked: value });
    box.addEventListener("change", () => onChange(box.checked));
    return h("label", { class: "check" }, box, h("span", { text: label }));
  };

  // ---- server
  const server = h("section", {}, h("h2", { text: t("labelServer") }));
  if (status.enrolled) {
    server.append(
      h("p", { text: status.serverUrl ?? "" }),
      h("p", { class: "muted", text: t("serverLockedHint") }),
      ...(status.lisoId
        ? [h("p", { class: "muted", text: t("labelLisoId", [status.lisoId]) })]
        : []),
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
        class: "btn",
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

  // ---- security
  const minutes = (m: number) => (m === 0 ? t("autoLockBrowserClose") : t("minutesN", [String(m)]));
  const seconds = (s: number) => (s === 0 ? t("clipboardNever") : t("secondsN", [String(s)]));
  const security = h(
    "section",
    {},
    h("h2", { text: t("sectionSecurity") }),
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
  );

  // ---- unlock with passkey (hidden where the browser has no WebAuthn PRF)
  const passkeys =
    status.enrolled && (await passkeySupported()) ? await passkeySection(status) : null;

  // ---- plan: "Have a Code?" (Liso Cloud, gift-enabled builds, when the server offers it)
  const plan = await planSection({ status, call });

  // ---- autofill
  const neverList = h("p", {
    class: "muted",
    text: settings.neverSave.join(", ") || t("neverSaveEmpty"),
  });
  const autofill = h(
    "section",
    {},
    h("h2", { text: t("sectionAutofill") }),
    check(t("labelInlineMenu"), settings.inlineMenu, (v) => void save({ inlineMenu: v })),
    check(t("labelOfferSave"), settings.offerSave, (v) => void save({ offerSave: v })),
    check(t("labelTotpAutoCopy"), settings.totpAutoCopy, (v) => void save({ totpAutoCopy: v })),
    check(
      t("labelPasskeyProvider"),
      settings.passkeyProvider,
      (v) => void save({ passkeyProvider: v }),
    ),
    h("div", { class: "muted", text: t("labelNeverSave") }),
    neverList,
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
    h("p", { class: "muted", text: t("shortcutHint") }),
  );

  // ---- appearance
  const appearance = h(
    "section",
    {},
    h("h2", { text: t("sectionAppearance") }),
    select(
      t("labelTheme"),
      settings.theme,
      [
        { value: "system", label: t("themeSystem") },
        { value: "light", label: t("themeLight") },
        { value: "dark", label: t("themeDark") },
      ] as const,
      (v) => void save({ theme: v }),
    ),
  );

  // ---- account
  const account = status.enrolled
    ? h(
        "section",
        {},
        h("h2", { text: t("sectionAccount") }),
        h("p", { class: "muted", text: t("signOutHint") }),
        h("button", {
          class: "btn",
          text: t("actionSignOut"),
          on: {
            click: async () => {
              if (!window.confirm(t("confirmSignOut"))) return;
              await call({ type: "signout" });
              window.location.reload();
            },
          },
        }),
      )
    : null;

  const support = h(
    "section",
    {},
    h("h2", { text: t("sectionSupport") }),
    h("p", { class: "muted", text: t("supportHint") }),
    h(
      "div",
      { class: "row" },
      h("a", {
        class: "btn",
        text: t("actionEmailSupport"),
        attrs: { href: "mailto:hello@lisovault.com?subject=Liso%20Extension%20Support" },
      }),
      h("a", {
        class: "btn",
        text: t("actionHelpWebsite"),
        attrs: {
          href: "https://lisovault.com/support",
          target: "_blank",
          rel: "noopener noreferrer",
        },
      }),
    ),
  );

  clear(app);
  app.append(
    h(
      "div",
      { class: "brand" },
      h("img", { src: "/icon/32.png", alt: "" }),
      h("h1", { text: t("extName") }),
    ),
    server,
    ...(plan ? [plan] : []),
    security,
    ...(passkeys ? [passkeys] : []),
    autofill,
    appearance,
    support,
    ...(account ? [account] : []),
    saved,
  );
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
    return h(
      "div",
      { class: "row" },
      h("span", { text: `${kind} · ${added}` }),
      h("span", { class: "spacer" }),
      status.unlocked
        ? h("button", {
            class: "btn small",
            text: t("actionRemove"),
            on: {
              click: async () => {
                if (!window.confirm(t("confirmRemovePasskey"))) return;
                try {
                  data = await call<PasskeyListData>({ type: "passkey.remove", id: p.id });
                  render();
                } catch (ex) {
                  err.textContent = errorText(ex);
                }
              },
            },
          })
        : null,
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
      {},
      h("p", { class: "muted", text: t("passkeyPasswordPrompt") }),
      h("div", { class: "field" }, h("label", { text: t("labelMasterPassword") }), pw),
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
      h("h2", { text: t("sectionPasskey") }),
      h("p", { class: "muted", text: t("passkeyIntro") }),
    );
    if (!data.rpId) {
      section.append(h("p", { class: "warn", text: t("passkeyNeedsDomain") }));
      return;
    }
    if (data.passkeys.length && !data.passwordFresh)
      section.append(h("p", { class: "warn", text: t("error_passkey_expired") }));
    if (data.passkeys.length) for (const p of data.passkeys) section.append(row(p));
    else section.append(h("p", { class: "muted", text: t("passkeyNone") }));
    if (!status.unlocked) {
      section.append(h("p", { class: "muted", text: t("passkeyLockedHint") }));
    } else {
      const addBtn = h("button", {
        class: "btn",
        text: t("actionAddPasskey"),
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
              btn.textContent = t("actionAddPasskey");
            }
          },
        },
      });
      section.append(addBtn);
    }
    section.append(err, note);
  };
  render();
  return section;
}
