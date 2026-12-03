// SPDX-License-Identifier: AGPL-3.0-only
import { browser } from "wxt/browser";
import { t } from "../lib/i18n.ts";
import type { Response, UiRequest } from "../lib/messages.ts";

export class ApiError extends Error {
  constructor(readonly code: string) {
    super(code);
  }
}

/** Calls the background; throws `ApiError` with the error code. */
export async function call<T>(req: UiRequest): Promise<T> {
  const r = (await browser.runtime.sendMessage(req)) as Response<T> | undefined;
  if (!r) throw new ApiError("no_response");
  if (!r.ok) throw new ApiError(r.error);
  return r.data;
}

/** A user-facing message for an error code (falls back to a generic message). */
export function errorText(err: unknown): string {
  const code =
    err instanceof ApiError || (err as { name?: string })?.name === "PasskeyError"
      ? (err as { code: string }).code
      : "internal";
  const key = `error_${code}`;
  const msg = t(key);
  return msg === key ? t("errorGeneric") : msg;
}

export function applyTheme(theme: string): void {
  const root = document.documentElement;
  if (theme === "light" || theme === "dark") root.dataset.theme = theme;
  else delete root.dataset.theme;
}

/** Fills `[data-i18n]` text and `[data-i18n-placeholder]` placeholders in static HTML. */
export function localizeDocument(doc: Document = document): void {
  for (const el of doc.querySelectorAll<HTMLElement>("[data-i18n]")) {
    el.textContent = t(el.dataset.i18n ?? "");
  }
  for (const el of doc.querySelectorAll<HTMLInputElement>("[data-i18n-placeholder]")) {
    el.placeholder = t(el.dataset.i18nPlaceholder ?? "");
  }
  doc.documentElement.lang = browser.i18n.getUILanguage?.() ?? "en";
}
