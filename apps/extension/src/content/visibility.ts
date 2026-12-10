// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Anti-clickjacking / hidden-field checks. A field Liso fills must be rendered, opaque enough to
 * see, big enough to click, on the page and not covered by another element. Pages that hide a
 * password field (to harvest autofilled values) get nothing.
 */

export type HiddenReason =
  | "not_connected"
  | "display"
  | "visibility"
  | "opacity"
  | "size"
  | "offscreen"
  | "clipped"
  | "covered";

export type VisibilityResult = { visible: true } | { visible: false; reason: HiddenReason };

export const MIN_OPACITY = 0.2;
export const MIN_SIZE = 4;

function parentOf(el: Element): Element | null {
  if (el.parentElement) return el.parentElement;
  const root = el.getRootNode();
  return root instanceof ShadowRoot ? root.host : null;
}

/** True when `node` is `ancestor` or inside it, counting shadow trees as inside their host. */
function composedContains(ancestor: Node, node: Node): boolean {
  for (let cur: Node | null = node; cur; ) {
    if (cur === ancestor) return true;
    const p: Node | null = cur.parentNode;
    cur = p && typeof ShadowRoot !== "undefined" && p instanceof ShadowRoot ? p.host : p;
  }
  return false;
}

/**
 * A document-level hit test answers with the shadow host for anything inside a shadow tree.
 * When that host holds the field, ask its (open) shadow root what is really on top, level by
 * level, so an overlay inside a web component still counts as covering the field.
 */
function drillIntoShadow(
  top: Element | null,
  el: Element,
  x: number,
  y: number,
  isIgnored: (n: Element) => boolean,
): Element | null {
  for (let i = 0; top && i < 16; i++) {
    const sr = top.shadowRoot;
    if (!sr || top === el || !composedContains(top, el)) return top;
    let inner: Element | null = null;
    if (typeof sr.elementsFromPoint === "function")
      inner = sr.elementsFromPoint(x, y).find((n) => !isIgnored(n)) ?? null;
    else if (typeof sr.elementFromPoint === "function") inner = sr.elementFromPoint(x, y);
    else return top;
    if (!inner || inner === top) return top;
    top = inner;
  }
  return top;
}

function isZeroClip(cs: CSSStyleDeclaration): boolean {
  const clip = cs.getPropertyValue("clip").replace(/\s+/g, "");
  if (
    clip === "rect(0px,0px,0px,0px)" ||
    clip === "rect(0,0,0,0)" ||
    clip === "rect(1px,1px,1px,1px)"
  )
    return cs.position === "absolute" || cs.position === "fixed";
  const cp = cs.getPropertyValue("clip-path").replace(/\s+/g, "");
  if (cp === "inset(50%)" || cp === "inset(100%)" || /circle\(0(px|%)?\)/.test(cp)) return true;
  // A mask hides an element as well as opacity does; Liso does not try to evaluate it.
  for (const p of ["mask-image", "-webkit-mask-image"]) {
    const v = cs.getPropertyValue(p);
    if (v && v !== "none" && v !== "initial") return true;
  }
  return false;
}

/** The opacity a `filter: opacity(x)` applies (1 when there is none). */
function filterOpacity(cs: CSSStyleDeclaration): number {
  const m = /opacity\(\s*([0-9.]+)(%?)\s*\)/.exec(cs.filter ?? "");
  if (!m?.[1]) return 1;
  const n = Number.parseFloat(m[1]);
  if (Number.isNaN(n)) return 1;
  return m[2] === "%" ? n / 100 : n;
}

export function checkVisible(
  el: Element,
  win: Window = window,
  ignore?: readonly (Element | null | undefined)[],
): VisibilityResult {
  if (!el.isConnected) return { visible: false, reason: "not_connected" };
  const doc = el.ownerDocument;
  const own = win.getComputedStyle(el);
  if (own.visibility === "hidden" || own.visibility === "collapse")
    return { visible: false, reason: "visibility" };
  let opacity = 1;
  for (let cur: Element | null = el; cur && cur !== doc.documentElement; cur = parentOf(cur)) {
    const cs = cur === el ? own : win.getComputedStyle(cur);
    if (cs.display === "none") return { visible: false, reason: "display" };
    if (cs.getPropertyValue("content-visibility") === "hidden")
      return { visible: false, reason: "display" };
    const o = Number.parseFloat(cs.opacity);
    if (!Number.isNaN(o)) opacity *= o;
    opacity *= filterOpacity(cs);
    if (isZeroClip(cs)) return { visible: false, reason: "clipped" };
    const tf = cs.transform;
    if (tf && /^matrix\(0(\.0+)?, 0, 0, 0(\.0+)?/.test(tf))
      return { visible: false, reason: "size" };
  }
  if (opacity < MIN_OPACITY) return { visible: false, reason: "opacity" };
  const r = el.getBoundingClientRect();
  if (r.width < MIN_SIZE || r.height < MIN_SIZE) return { visible: false, reason: "size" };
  const docW = Math.max(win.innerWidth, doc.documentElement.scrollWidth);
  const docH = Math.max(win.innerHeight, doc.documentElement.scrollHeight);
  const absTop = r.top + win.scrollY;
  const absLeft = r.left + win.scrollX;
  if (absLeft + r.width <= 0 || absTop + r.height <= 0 || absLeft >= docW || absTop >= docH)
    return { visible: false, reason: "offscreen" };
  // Covered check only for on-screen fields (elementFromPoint returns null off-viewport).
  const cx = r.left + r.width / 2;
  const cy = r.top + r.height / 2;
  if (cx >= 0 && cy >= 0 && cx <= win.innerWidth && cy <= win.innerHeight) {
    const ignored = ignore?.filter((n): n is Element => Boolean(n)) ?? [];
    const isIgnored = (node: Element) => ignored.some((h) => node === h || h.contains(node));
    let top: Element | null = null;
    if (ignored.length && typeof doc.elementsFromPoint === "function") {
      top = doc.elementsFromPoint(cx, cy).find((node) => !isIgnored(node)) ?? null;
    } else if (typeof doc.elementFromPoint === "function") {
      const hit = doc.elementFromPoint(cx, cy);
      top = hit && isIgnored(hit) ? null : hit;
    }
    top = drillIntoShadow(top, el, cx, cy, isIgnored);
    if (top && top !== el && !el.contains(top) && !top.contains(el)) {
      const isLabel = top instanceof HTMLLabelElement && top.control === el;
      if (!isLabel) return { visible: false, reason: "covered" };
    }
  }
  return { visible: true };
}

/** True when every element is visible (ignores nulls). */
export function allVisible(
  els: (Element | null | undefined)[],
  win: Window = window,
  ignore?: readonly (Element | null | undefined)[],
): boolean {
  return els.every((e) => !e || checkVisible(e, win, ignore).visible);
}
