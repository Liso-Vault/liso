// SPDX-License-Identifier: AGPL-3.0-only
/** A tiny element builder (no framework, no innerHTML: text is always set as text). */

type Child = Node | string | null | undefined | false;

export interface Props {
  class?: string;
  text?: string;
  attrs?: Record<string, string>;
  on?: Partial<Record<keyof HTMLElementEventMap, (e: Event) => void>>;
  [key: string]: unknown;
}

export function h<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  props: Props = {},
  ...children: Child[]
): HTMLElementTagNameMap[K] {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v === undefined || v === null) continue;
    if (k === "class") el.className = String(v);
    else if (k === "text") el.textContent = String(v);
    else if (k === "attrs") {
      for (const [a, av] of Object.entries(v as Record<string, string>)) el.setAttribute(a, av);
    } else if (k === "on") {
      for (const [ev, fn] of Object.entries(v as Record<string, (e: Event) => void>))
        el.addEventListener(ev, fn);
    } else (el as unknown as Record<string, unknown>)[k] = v;
  }
  for (const c of children) if (c !== null && c !== undefined && c !== false) el.append(c);
  return el;
}

export function clear(el: Element | ShadowRoot): void {
  while (el.firstChild) el.firstChild.remove();
}

/** Attaches styles to a shadow root without inline `<style>` when constructable sheets exist. */
export function adoptStyles(root: ShadowRoot | Document, css: string): void {
  try {
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(css);
    root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet];
    return;
  } catch {}
  const style = document.createElement("style");
  style.textContent = css;
  (root instanceof Document ? root.head : root).append(style);
}
