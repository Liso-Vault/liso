// SPDX-License-Identifier: AGPL-3.0-only
/**
 * UI strings come only from `public/_locales/<lang>/messages.json` (English is the source
 * locale; other locales are added by the translation workflow, never filled with English).
 */
import { browser } from "wxt/browser";

type GetMessage = (key: string, subs?: string | string[]) => string;

export function t(key: string, subs?: string | string[]): string {
  const get = (browser.i18n as unknown as { getMessage?: GetMessage }).getMessage;
  const msg = get ? get(key, subs) : "";
  return msg || key;
}
