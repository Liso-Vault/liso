// SPDX-License-Identifier: AGPL-3.0-only
/**
 * `passkey.html`: the tab the popup opens for "Unlock with Passkey". The WebAuthn prompt runs
 * here because the popup closes when the OS/browser prompt takes focus.
 */
import { browser } from "wxt/browser";
import { t } from "../lib/i18n.ts";
import type { Settings } from "../lib/settings.ts";
import { applyTheme, call, errorText } from "./api.ts";
import { clear, h } from "./dom.ts";
import { icon } from "./icons.ts";
import { unlockWithPasskey } from "./passkey-flow.ts";
import type { CredentialsLike } from "./webauthn.ts";

async function closeThisTab(): Promise<void> {
  try {
    const tab = await browser.tabs.getCurrent();
    if (tab?.id !== undefined) {
      await browser.tabs.remove(tab.id);
      return;
    }
  } catch {}
  window.close();
}

async function openPopup(): Promise<void> {
  const action = browser.action as unknown as { openPopup?: () => Promise<void> };
  try {
    await action.openPopup?.();
  } catch {}
}

export async function startPasskeyPage(app: HTMLElement): Promise<void> {
  document.title = `${t("extName")} · ${t("actionUnlockPasskey")}`;
  try {
    applyTheme((await call<Settings>({ type: "settings.get" })).theme);
  } catch {}
  const creds = navigator.credentials as unknown as CredentialsLike;
  const msg = h("p", { text: t("passkeyPageIntro") });
  const err = h("div", { class: "error", attrs: { role: "alert" } });
  const go = h(
    "button",
    { class: "btn primary block", type: "button" },
    icon("passkey", 16),
    h("span", { text: t("actionUnlockPasskey") }),
  );
  const usePassword = h("button", {
    class: "btn block",
    type: "button",
    text: t("actionUsePassword"),
    on: {
      click: async () => {
        await openPopup();
        await closeThisTab();
      },
    },
  });
  let busy = false;
  const run = async () => {
    if (busy) return;
    busy = true;
    go.disabled = true;
    err.textContent = "";
    msg.textContent = t("passkeyWaiting");
    try {
      await unlockWithPasskey(creds, call);
      msg.textContent = t("passkeyUnlocked");
      go.hidden = true;
      usePassword.hidden = true;
      setTimeout(() => void closeThisTab(), 800);
    } catch (ex) {
      msg.textContent = t("passkeyPageIntro");
      err.textContent = errorText(ex);
      go.disabled = false;
    } finally {
      busy = false;
    }
  };
  go.addEventListener("click", () => void run());
  clear(app);
  app.append(
    h(
      "div",
      { class: "passkey-shell" },
      h(
        "div",
        { class: "passkey-card" },
        h(
          "div",
          { class: "brand" },
          h("img", { src: "/icon/32.png", alt: "" }),
          h("span", { text: t("extName") }),
        ),
        h("div", { class: "passkey-hero-icon" }, icon("passkey", 28)),
        h("h1", { text: t("actionUnlockPasskey") }),
        msg,
        err,
        h("div", { class: "passkey-actions" }, go, usePassword),
      ),
    ),
  );
  if (document.hasFocus()) void run();
}
