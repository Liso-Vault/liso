// SPDX-License-Identifier: AGPL-3.0-only
/**
 * In-page UI (inline menu, save bar) in a CLOSED shadow root so page scripts and styles cannot
 * read or restyle it. Anti-clickjacking (audit E5b): the host is the last child of `<html>` at
 * the maximum z-index, and a click only counts when it is a trusted gesture, the menu has been
 * visible, unchanged and unobstructed for ARM_DELAY_MS (re-checked every GUARD_INTERVAL_MS and,
 * on Chromium, by Intersection Observer v2), no ancestor hides or distorts it (opacity, filter,
 * clip-path, mask, blend mode, scale), nothing in the top layer or `html::after` covers it, and
 * the press and the click both land on it.
 */
import { t } from "../lib/i18n.ts";
import type { SaveBarAction } from "../lib/messages.ts";
import { adoptStyles, clear, h } from "../ui/dom.ts";

const CSS = `
:host { all: initial; }
* { box-sizing: border-box; font-family: "Google Sans", "Inter", system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; -webkit-font-smoothing: antialiased; }
.panel { background: #ffffff; color: #111315; border: 1px solid rgba(17, 19, 21, 0.1); border-radius: 14px;
  box-shadow: 0 12px 32px rgba(17, 19, 21, 0.16), 0 2px 6px rgba(17, 19, 21, 0.06); font-size: 13px; line-height: 1.4; overflow: hidden; }
.head { display: flex; align-items: center; gap: 7px; padding: 9px 12px; background: #f6f7f9;
  border-bottom: 1px solid rgba(17, 19, 21, 0.07); color: #111315; font-weight: 700; font-size: 12.5px; letter-spacing: -0.01em; }
.dot { width: 9px; height: 9px; border-radius: 50%; background: linear-gradient(135deg, #00ab69 0%, #00d4aa 100%);
  box-shadow: 0 0 0 3px rgba(0, 164, 101, 0.16); flex-shrink: 0; }
.section { padding: 8px 12px 3px; font-size: 10.5px; font-weight: 700; text-transform: uppercase; letter-spacing: .06em; color: #6c7582; }
.list { padding: 4px 6px 6px; display: flex; flex-direction: column; gap: 2px; }
button.item { display: flex; align-items: center; gap: 9px; width: 100%; text-align: left; border: 0; background: transparent;
  padding: 7px 8px; border-radius: 10px; cursor: pointer; color: inherit; font-size: 13px; transition: background 0.12s ease; }
button.item:hover, button.item:focus-visible { background: #eef1f4; outline: none; }
.av { width: 28px; height: 28px; border-radius: 8px; background: rgba(0, 164, 101, 0.12); color: #00a465;
  font-weight: 700; font-size: 12px; display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0; }
.meta { flex: 1; min-width: 0; }
.title { font-weight: 600; display: block; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; color: #111315; }
.sub { color: #6c7582; display: block; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 11.5px; }
.warn { margin: 8px 10px; padding: 9px 10px; border-radius: 10px; background: rgba(245, 158, 11, 0.12);
  border: 1px solid rgba(217, 119, 6, 0.24); color: #92400e; font-size: 12px; line-height: 1.4; }
.empty { padding: 14px 12px; color: #6c7582; text-align: center; font-size: 12.5px; }
.row { display: flex; gap: 6px; padding: 8px 12px 12px; justify-content: flex-end; flex-wrap: wrap; }
button.btn { border: 1px solid rgba(17, 19, 21, 0.14); background: #ffffff; color: #111315; border-radius: 999px;
  padding: 6px 12px; font-size: 12px; font-weight: 600; cursor: pointer; transition: background 0.12s ease, transform 0.1s ease; }
button.btn:hover { background: #eef1f4; }
button.btn:active { transform: scale(0.97); }
button.btn.primary { background: linear-gradient(135deg, #00ab69 0%, #00d4aa 100%); border: 0; color: #071912;
  box-shadow: 0 2px 8px rgba(0, 171, 105, 0.25); }
button.btn.primary:hover { background: linear-gradient(135deg, #00995d 0%, #00c29b 100%); }
.msg { padding: 10px 12px 2px; font-size: 13px; color: #111315; }
.msg.sub { padding-top: 2px; color: #6c7582; font-size: 12px; }
@media (prefers-color-scheme: dark) {
  .panel { background: #1c1c1f; color: #f4f4f6; border-color: rgba(255, 255, 255, 0.1);
    box-shadow: 0 14px 36px rgba(0, 0, 0, 0.55), 0 2px 8px rgba(0, 0, 0, 0.35); }
  .head { background: #141414; border-bottom-color: rgba(255, 255, 255, 0.08); color: #f4f4f6; }
  .dot { background: linear-gradient(135deg, #00ab69 0%, #00ffd5 100%); box-shadow: 0 0 0 3px rgba(2, 242, 151, 0.18); }
  .section, .sub, .empty, .msg.sub { color: #8b8b96; }
  .title, .msg { color: #f4f4f6; }
  .av { background: rgba(2, 242, 151, 0.14); color: #02f297; }
  button.item:hover, button.item:focus-visible { background: #26262b; }
  .warn { background: rgba(251, 191, 36, 0.12); border-color: rgba(251, 191, 36, 0.26); color: #fde68a; }
  button.btn { background: #252529; border-color: rgba(255, 255, 255, 0.14); color: #f4f4f6; }
  button.btn:hover { background: #2f2f35; }
  button.btn.primary { background: linear-gradient(135deg, #00ab69 0%, #00ffd5 100%); color: #071912; }
}
`;

export interface IsolatedHost {
  host: HTMLElement;
  root: ShadowRoot;
}

/** The host's z-index: the maximum, so only later siblings and the top layer can cover it. */
export const HOST_Z_INDEX = "2147483647";
/** A menu must be shown, unchanged and unobstructed for this long before a click counts. */
export const ARM_DELAY_MS = 500;
/** How often an open menu re-checks that it is visible and on top. */
export const GUARD_INTERVAL_MS = 100;

const HOST_STYLE: Record<string, string> = {
  all: "initial",
  position: "absolute",
  "z-index": HOST_Z_INDEX,
  top: "0px",
  left: "0px",
  display: "block",
  opacity: "1",
  visibility: "visible",
  "pointer-events": "auto",
  transform: "none",
  filter: "none",
  "backdrop-filter": "none",
  "clip-path": "none",
  mask: "none",
  "-webkit-mask": "none",
  "mix-blend-mode": "normal",
  zoom: "1",
  "content-visibility": "visible",
};

export function createIsolatedHost(doc: Document = document): IsolatedHost {
  const host = doc.createElement("div");
  const s = host.style;
  for (const [k, v] of Object.entries(HOST_STYLE)) s.setProperty(k, v, "important");
  const root = host.attachShadow({ mode: "closed" });
  adoptStyles(root, CSS);
  return { host, root };
}

/**
 * Mounts the host as the LAST child of `<html>`. With the maximum z-index there, every element
 * of the page (all of `<body>` comes earlier in tree order) paints below it; only later siblings,
 * `html::after` and the top layer can cover it, and {@link hostProblem} checks exactly those.
 */
export function mountHost(host: HTMLElement, doc: Document = host.ownerDocument): void {
  const root = doc.documentElement;
  if (root.lastElementChild !== host) root.append(host);
}

export type HostProblem =
  | "detached"
  | "not_last"
  | "display"
  | "visibility"
  | "opacity"
  | "filter"
  | "clip"
  | "mask"
  | "blend"
  | "z_index"
  | "pointer_events"
  | "size"
  | "pseudo_overlay"
  | "top_layer"
  | "covered"
  | "occluded";

function parentOf(el: Element): Element | null {
  if (el.parentElement) return el.parentElement;
  const root = el.getRootNode();
  return root instanceof ShadowRoot ? root.host : null;
}

const none = (v: string | null | undefined) => !v || v === "none" || v === "initial";

/** A style that hides, distorts or makes an element see-through (checked up the ancestor chain). */
function styleProblem(cs: CSSStyleDeclaration): HostProblem | null {
  if (cs.display === "none" || cs.display === "contents") return "display";
  if (cs.visibility === "hidden" || cs.visibility === "collapse") return "visibility";
  if (cs.getPropertyValue("content-visibility") === "hidden") return "visibility";
  if (!none(cs.filter) || !none(cs.getPropertyValue("backdrop-filter"))) return "filter";
  if (!none(cs.getPropertyValue("clip-path"))) return "clip";
  const clip = cs.getPropertyValue("clip").replace(/\s+/g, "");
  if (clip && clip !== "auto" && (cs.position === "absolute" || cs.position === "fixed"))
    return "clip";
  for (const p of ["mask", "mask-image", "-webkit-mask", "-webkit-mask-image"]) {
    if (!none(cs.getPropertyValue(p))) return "mask";
  }
  const blend = cs.getPropertyValue("mix-blend-mode");
  if (blend && blend !== "normal") return "blend";
  return null;
}

const TOP_LAYER_SELECTORS = [":modal", ":popover-open", ":fullscreen", "dialog[open]"];

function overlaps(a: DOMRect, b: DOMRect): boolean {
  return a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
}

/**
 * Why our host may not be what the user sees, or null when it is rendered, opaque, undistorted
 * and on top. Checks the host and every ancestor (opacity, filter, backdrop-filter, clip,
 * clip-path, mask, blend mode, display, visibility), the host's own z-index and pointer-events,
 * its rendered size (catches scale/zoom), that it is still the last child of `<html>`, an
 * `html::after` overlay, top-layer elements (modal dialogs, popovers, fullscreen) over it, and
 * (defence in depth) hit-testing at its corners and centre.
 */
export function hostProblem(host: HTMLElement, win: Window = window): HostProblem | null {
  if (!host.isConnected) return "detached";
  const doc = host.ownerDocument;
  if (host.parentElement === doc.documentElement && doc.documentElement.lastElementChild !== host)
    return "not_last";
  let opacity = 1;
  for (let el: Element | null = host; el; el = parentOf(el)) {
    const cs = win.getComputedStyle(el);
    const p = styleProblem(cs);
    if (p) return p;
    const o = Number.parseFloat(cs.opacity);
    if (!Number.isNaN(o)) opacity *= o;
  }
  if (opacity < 0.9) return "opacity";
  const own = win.getComputedStyle(host);
  if (own.zIndex && own.zIndex !== HOST_Z_INDEX && own.zIndex !== "auto") return "z_index";
  if (own.pointerEvents === "none") return "pointer_events";
  const r = host.getBoundingClientRect();
  if (r.width < 100 || r.height < 16) return "size";
  const ow = host.offsetWidth;
  if (ow > 0 && Math.abs(r.width / ow - 1) > 0.1) return "size";
  try {
    const after = win.getComputedStyle(doc.documentElement, "::after");
    const content = after.getPropertyValue("content");
    if (content && content !== "none" && content !== "normal" && after.display !== "none")
      return "pseudo_overlay";
  } catch {}
  for (const sel of TOP_LAYER_SELECTORS) {
    let els: NodeListOf<Element>;
    try {
      els = doc.querySelectorAll(sel);
    } catch {
      continue;
    }
    for (const el of els) {
      if (el === host || el.contains(host)) continue;
      if (overlaps(el.getBoundingClientRect(), r)) return "top_layer";
    }
  }
  if (typeof doc.elementsFromPoint === "function" || typeof doc.elementFromPoint === "function") {
    // Probe the corners inside any rounded corner: hit-testing goes through the cut-off part
    // (the inline menu iframe has a 14px radius), which would read as always "covered".
    const radius = Math.max(
      0,
      ...[
        "border-top-left-radius",
        "border-top-right-radius",
        "border-bottom-left-radius",
        "border-bottom-right-radius",
      ].map((p) => Number.parseFloat(own.getPropertyValue(p)) || 0),
    );
    const d = Math.min(2 + radius, r.width / 2, r.height / 2);
    const pts: [number, number][] = [
      [r.left + r.width / 2, r.top + r.height / 2],
      [r.left + d, r.top + d],
      [r.right - d, r.top + d],
      [r.left + d, r.bottom - d],
      [r.right - d, r.bottom - d],
    ];
    for (const [x, y] of pts) {
      if (x < 0 || y < 0 || x > win.innerWidth || y > win.innerHeight) continue;
      if (!isTopmostAt(host, x, y)) return "covered";
    }
  }
  return null;
}

/** True when nothing hit-testable is above our host at (x, y). */
function isTopmostAt(host: HTMLElement, x: number, y: number): boolean {
  const doc = host.ownerDocument;
  const top =
    typeof doc.elementsFromPoint === "function"
      ? (doc.elementsFromPoint(x, y)[0] ?? null)
      : doc.elementFromPoint(x, y);
  return !top || top === host || host.contains(top);
}

/** Our host is rendered, opaque, undistorted and on top (see {@link hostProblem}). */
export function hostIsVisible(host: HTMLElement, win: Window = window): boolean {
  return hostProblem(host, win) === null;
}

/**
 * The stateless half of the click check: the event must be a trusted user gesture, the host
 * must pass {@link hostProblem}, and a pointer click must land inside the host with our host
 * topmost at that point. Keyboard activation (`detail === 0`) is allowed: page scripts cannot
 * focus a button inside our closed shadow root.
 */
export function isGenuineClick(e: Event, host: HTMLElement, win: Window = window): boolean {
  if (!e.isTrusted) return false;
  if (hostProblem(host, win) !== null) return false;
  const me = e as MouseEvent;
  if (me.detail > 0 && typeof me.clientX === "number") {
    const r = host.getBoundingClientRect();
    if (me.clientX < r.left || me.clientX > r.right || me.clientY < r.top || me.clientY > r.bottom)
      return false;
    if (!isTopmostAt(host, me.clientX, me.clientY)) return false;
  }
  return true;
}

interface IoV2Entry extends IntersectionObserverEntry {
  isVisible?: boolean;
}

/**
 * Keeps an in-page UI host honest while it is open: clicks only count once the host has been
 * shown, in place and unobstructed for {@link ARM_DELAY_MS}. Every re-render, move, failed
 * periodic check, mutation of `<html>`/`<body>`/the host, or (Chromium) Intersection Observer v2
 * occlusion report re-arms the delay. A click must also pass {@link isGenuineClick} at the moment
 * it happens, and a pointer press on the host is checked too, so an overlay removed between
 * press and release still voids the click.
 */
export class ClickGuard {
  private armedAt = Number.POSITIVE_INFINITY;
  private ioVisible: boolean | null = null;
  private io: IntersectionObserver | null = null;
  private mo: MutationObserver | null = null;
  private timer: ReturnType<typeof setInterval> | null = null;
  private lastRect = "";
  private pressOk = true;

  constructor(
    private readonly host: HTMLElement,
    private readonly win: Window = window,
    private readonly now: () => number = () => Date.now(),
    private readonly delayMs: number = ARM_DELAY_MS,
  ) {}

  /** Starts watching; call once the host is in the document. */
  attach(): void {
    this.rearm();
    const doc = this.host.ownerDocument;
    const IO = (this.win as unknown as { IntersectionObserver?: typeof IntersectionObserver })
      .IntersectionObserver;
    if (IO) {
      try {
        const opts = { trackVisibility: true, delay: 100, threshold: [1] };
        this.io = new IO((entries) => {
          for (const en of entries as IoV2Entry[]) {
            if (typeof en.isVisible !== "boolean") continue;
            this.ioVisible = en.isVisible;
            if (!en.isVisible) this.rearm();
          }
        }, opts as IntersectionObserverInit);
        this.io.observe(this.host);
      } catch {
        this.io = null;
      }
    }
    const MO = (this.win as unknown as { MutationObserver?: typeof MutationObserver })
      .MutationObserver;
    if (MO) {
      this.mo = new MO((records) => {
        for (const r of records) {
          if (r.type === "attributes" || r.target === doc.documentElement) {
            if (r.type === "childList" && doc.documentElement.lastElementChild !== this.host)
              mountHost(this.host, doc);
            this.rearm();
            return;
          }
        }
      });
      this.mo.observe(doc.documentElement, {
        childList: true,
        attributes: true,
        attributeFilter: ["style", "class", "hidden", "popover"],
      });
      if (doc.body)
        this.mo.observe(doc.body, {
          attributes: true,
          attributeFilter: ["style", "class", "hidden"],
        });
      this.mo.observe(this.host, { attributes: true });
    }
    this.timer = setInterval(() => this.tick(), GUARD_INTERVAL_MS);
    this.host.addEventListener(
      "pointerdown",
      (e) => {
        this.pressOk = isGenuineClick(e, this.host, this.win);
        if (!this.pressOk) this.rearm();
      },
      true,
    );
  }

  detach(): void {
    this.io?.disconnect();
    this.mo?.disconnect();
    if (this.timer) clearInterval(this.timer);
    this.io = null;
    this.mo = null;
    this.timer = null;
    this.armedAt = Number.POSITIVE_INFINITY;
  }

  /** Restarts the delay (new content, new position, or something looked wrong). */
  rearm(): void {
    this.armedAt = this.now() + this.delayMs;
    this.pressOk = false;
  }

  /** Re-arms when the host moved since the last call. */
  noteRect(): void {
    const r = this.host.getBoundingClientRect();
    const key = `${Math.round(r.left + this.win.scrollX)},${Math.round(r.top + this.win.scrollY)},${Math.round(r.width)}`;
    if (key !== this.lastRect) {
      this.lastRect = key;
      this.rearm();
    }
  }

  /** One periodic check; public for tests. */
  tick(): void {
    if (hostProblem(this.host, this.win) !== null) this.rearm();
  }

  get armed(): boolean {
    return this.now() >= this.armedAt;
  }

  /** May this click act? */
  allows(e: Event): boolean {
    if (!this.armed) return false;
    if (this.ioVisible === false) return false;
    if (!isGenuineClick(e, this.host, this.win)) {
      this.rearm();
      return false;
    }
    // A pointer click must also have been pressed on a clean host (keyboard clicks have no press).
    if ((e as MouseEvent).detail > 0 && !this.pressOk) return false;
    return true;
  }
}

export interface MenuEntry {
  title: string;
  subtitle: string;
  onPick: () => void;
}

export type MenuView =
  | { kind: "locked"; onUnlock: () => void }
  | {
      kind: "list";
      warning?: string;
      sections: { title: string; entries: MenuEntry[] }[];
      empty: string;
    }
  | {
      kind: "confirm";
      message: string;
      confirmLabel: string;
      onConfirm: () => void;
      onCancel: () => void;
    }
  | { kind: "message"; message: string };

export class InlineMenu {
  private iso: IsolatedHost | null = null;
  private frame: HTMLIFrameElement | null = null;
  private port: MessagePort | null = null;
  private portReady = false;
  private pendingView: MenuView | null = null;
  private callbacks = new Map<number, () => void>();
  private currentView: MenuView | null = null;
  private guard: ClickGuard | null = null;
  private anchor: HTMLElement | null = null;
  private readonly reposition = () => this.place();

  /**
   * @param iframeOrigins Origins the menu page may have. Chrome loads web-accessible pages
   *   through a per-session dynamic URL (`use_dynamic_url`) while the document keeps the
   *   extension's own origin, so the URL's origin alone can miss it. Defaults to the URL's origin.
   */
  constructor(
    private readonly doc: Document = document,
    private readonly iframeUrl?: string,
    private readonly iframeOrigins: readonly string[] = [],
  ) {}

  get open(): boolean {
    return this.iso !== null || this.frame !== null;
  }

  /** The mounted shadow-root or iframe host element, if open. */
  get hostElement(): HTMLElement | null {
    return this.frame ?? this.iso?.host ?? null;
  }

  /** True when an event target is inside our host (focus moves into the menu). */
  owns(node: EventTarget | null): boolean {
    const host = this.hostElement;
    return !!host && node === host;
  }

  private randomNonce(): string {
    const bytes = new Uint8Array(16);
    crypto.getRandomValues(bytes);
    return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
  }

  private mountIframe(): void {
    const url = this.iframeUrl;
    if (!url) return;
    const nonce = this.randomNonce();
    const frame = this.doc.createElement("iframe");
    for (const [k, v] of Object.entries(HOST_STYLE)) frame.style.setProperty(k, v, "important");
    frame.style.setProperty("border", "0", "important");
    frame.style.setProperty("background", "transparent", "important");
    frame.style.setProperty("height", "120px", "important");
    frame.style.setProperty("border-radius", "14px", "important");
    frame.style.setProperty("box-shadow", "0 14px 36px rgba(0, 0, 0, 0.28)", "important");
    frame.setAttribute("title", t("extName"));
    frame.src = `${url}#${nonce}`;
    this.frame = frame;
    this.portReady = false;
    mountHost(frame, this.doc);
    this.guard = new ClickGuard(frame, this.doc.defaultView ?? window);
    this.guard.attach();
    this.doc.defaultView?.addEventListener("scroll", this.reposition, true);
    this.doc.defaultView?.addEventListener("resize", this.reposition);

    const origins = this.iframeOrigins.length ? this.iframeOrigins : [new URL(url).origin];
    frame.addEventListener(
      "load",
      () => {
        const win = frame.contentWindow;
        if (this.frame !== frame || !win) return;
        // One channel per candidate origin (all of them this extension's): postMessage drops
        // the ones that don't match the frame's origin, and the menu page answers "ready" on
        // the one it got. The page never sees the nonce or a port.
        const ports: MessagePort[] = [];
        for (const origin of origins) {
          const ch = new MessageChannel();
          const port = ch.port1;
          ports.push(port);
          port.onmessage = (ev) => {
            if (this.frame !== frame) return;
            if (!this.port) {
              if ((ev.data as { type?: unknown } | null)?.type !== "ready") return;
              this.port = port;
              for (const other of ports) if (other !== port) other.close();
            }
            if (this.port === port) this.onIframeMessage(ev.data);
          };
          try {
            win.postMessage({ type: "liso.init", nonce }, origin, [ch.port2]);
          } catch {
            port.close();
          }
        }
      },
      { once: true },
    );
  }

  private onIframeMessage(raw: unknown): void {
    if (!raw || typeof raw !== "object") return;
    const msg = raw as { type?: string; height?: number; id?: number };
    if (msg.type === "ready") {
      this.portReady = true;
      if (this.pendingView) {
        const v = this.pendingView;
        this.pendingView = null;
        this.postView(v);
      }
      return;
    }
    if (msg.type === "height" && typeof msg.height === "number" && this.frame) {
      this.frame.style.setProperty("height", `${Math.round(msg.height)}px`, "important");
      this.guard?.noteRect();
      return;
    }
    // Enforce ClickGuard arm delay + host visibility on the outer iframe before acting.
    if (
      !this.guard?.armed ||
      !this.frame ||
      hostProblem(this.frame, this.doc.defaultView ?? window) !== null
    ) {
      this.guard?.rearm();
      return;
    }
    const v = this.currentView;
    if (msg.type === "unlock" && v?.kind === "locked") v.onUnlock();
    else if (msg.type === "confirm" && v?.kind === "confirm") v.onConfirm();
    else if (msg.type === "cancel" && v?.kind === "confirm") v.onCancel();
    else if (msg.type === "pick" && typeof msg.id === "number") this.callbacks.get(msg.id)?.();
  }

  private postView(view: MenuView): void {
    this.currentView = view;
    this.callbacks.clear();
    if (!this.port || !this.portReady) {
      this.pendingView = view;
      return;
    }
    let nextId = 1;
    let serialized: unknown;
    switch (view.kind) {
      case "locked":
        serialized = { kind: "locked" };
        break;
      case "message":
        serialized = { kind: "message", message: view.message };
        break;
      case "confirm":
        serialized = { kind: "confirm", message: view.message, confirmLabel: view.confirmLabel };
        break;
      case "list":
        serialized = {
          kind: "list",
          ...(view.warning ? { warning: view.warning } : {}),
          empty: view.empty,
          sections: view.sections.map((s) => ({
            title: s.title,
            entries: s.entries.map((en) => {
              const id = nextId++;
              this.callbacks.set(id, en.onPick);
              return { id, title: en.title, subtitle: en.subtitle };
            }),
          })),
        };
        break;
    }
    this.port.postMessage({ type: "render", view: serialized });
  }

  show(anchor: HTMLElement, view: MenuView): void {
    if (this.iframeUrl) {
      if (!this.frame) this.mountIframe();
      this.anchor = anchor;
      this.place();
      this.postView(view);
      this.guard?.rearm();
      return;
    }
    if (!this.iso) {
      this.iso = createIsolatedHost(this.doc);
      mountHost(this.iso.host, this.doc);
      this.guard = new ClickGuard(this.iso.host, this.doc.defaultView ?? window);
      this.guard.attach();
      this.doc.defaultView?.addEventListener("scroll", this.reposition, true);
      this.doc.defaultView?.addEventListener("resize", this.reposition);
    }
    this.anchor = anchor;
    this.render(view);
    this.place();
    // New content: the user gets ARM_DELAY_MS to see it before a click counts.
    this.guard?.rearm();
  }

  hide(): void {
    if (!this.iso && !this.frame) return;
    this.guard?.detach();
    this.guard = null;
    this.port?.close();
    this.port = null;
    this.portReady = false;
    this.pendingView = null;
    this.currentView = null;
    this.callbacks.clear();
    this.frame?.remove();
    this.frame = null;
    this.iso?.host.remove();
    this.iso = null;
    this.anchor = null;
    this.doc.defaultView?.removeEventListener("scroll", this.reposition, true);
    this.doc.defaultView?.removeEventListener("resize", this.reposition);
  }

  /** The click guard of the open menu (tests). */
  get clickGuard(): ClickGuard | null {
    return this.guard;
  }

  private place(): void {
    const host = this.hostElement;
    if (!host || !this.anchor) return;
    const win = this.doc.defaultView ?? window;
    const r = this.anchor.getBoundingClientRect();
    const width = Math.max(240, Math.min(340, r.width));
    const s = host.style;
    const set = (k: string, v: string) => {
      if (s.getPropertyValue(k) !== v) s.setProperty(k, v, "important");
    };
    set("top", `${Math.round(r.bottom + win.scrollY + 4)}px`);
    set("left", `${Math.round(r.left + win.scrollX)}px`);
    set("width", `${Math.round(width)}px`);
    this.guard?.noteRect();
  }

  private button(cls: string, label: string, fn: () => void): HTMLButtonElement {
    return h("button", {
      class: cls,
      text: label,
      type: "button",
      on: {
        mousedown: (e) => e.preventDefault(), // keep focus in the page field
        click: (e) => {
          if (this.guard?.allows(e)) fn();
        },
      },
    });
  }

  private render(view: MenuView): void {
    if (!this.iso) return;
    clear(this.iso.root);
    const panel = h("div", {
      class: "panel",
      attrs: { role: "dialog", "aria-label": t("extName") },
    });
    panel.append(h("div", { class: "head" }, h("span", { class: "dot" }), t("extName")));
    switch (view.kind) {
      case "locked":
        panel.append(
          h("div", { class: "msg", text: t("inlineLocked") }),
          h("div", { class: "row" }, this.button("btn primary", t("actionUnlock"), view.onUnlock)),
        );
        break;
      case "message":
        panel.append(h("div", { class: "msg", text: view.message }));
        break;
      case "confirm":
        panel.append(
          h("div", { class: "warn", text: view.message }),
          h(
            "div",
            { class: "row" },
            this.button("btn", t("actionCancel"), view.onCancel),
            this.button("btn primary", view.confirmLabel, view.onConfirm),
          ),
        );
        break;
      case "list": {
        if (view.warning) panel.append(h("div", { class: "warn", text: view.warning }));
        let any = false;
        for (const sec of view.sections) {
          if (!sec.entries.length) continue;
          any = true;
          panel.append(h("div", { class: "section", text: sec.title }));
          const list = h("div", { class: "list" });
          for (const en of sec.entries) {
            const b = this.button("item", "", en.onPick);
            const initial = (Array.from(en.title.trim())[0] ?? "?").toUpperCase();
            b.append(
              h("span", { class: "av", text: initial }),
              h(
                "span",
                { class: "meta" },
                h("span", { class: "title", text: en.title }),
                en.subtitle ? h("span", { class: "sub", text: en.subtitle }) : null,
              ),
            );
            list.append(b);
          }
          panel.append(list);
        }
        if (!any) panel.append(h("div", { class: "empty", text: view.empty }));
        break;
      }
    }
    this.iso.root.append(panel);
  }
}

export interface SaveBarView {
  /** "locked": the vault is locked; the primary button unlocks, then the login is saved. */
  mode: "save" | "update" | "locked";
  title: string;
  username: string;
  /** The site the login was typed on. */
  host: string;
  /** Shown on another site after a sign-in redirect: name the site it was typed on. */
  crossSite?: boolean;
  onAction: (a: SaveBarAction) => void;
}

const SAVE_BAR_LABELS: Record<SaveBarAction, string> = {
  save: "actionSave",
  update: "actionUpdate",
  unlock: "actionUnlock",
  never: "actionNeverForSite",
  dismiss: "actionNotNow",
};

/** The "save / update login" bar, fixed to the top-right corner of the top frame. */
export class SaveBar {
  private iso: IsolatedHost | null = null;
  private guard: ClickGuard | null = null;

  constructor(private readonly doc: Document = document) {}

  get open(): boolean {
    return this.iso !== null;
  }

  /** The mounted shadow-root host element, if open. */
  get hostElement(): HTMLElement | null {
    return this.iso?.host ?? null;
  }

  show(view: SaveBarView): void {
    this.hide();
    const iso = createIsolatedHost(this.doc);
    this.iso = iso;
    const s = iso.host.style;
    s.setProperty("position", "fixed", "important");
    s.setProperty("top", "12px", "important");
    s.setProperty("left", "auto", "important");
    s.setProperty("right", "12px", "important");
    s.setProperty("width", "320px", "important");
    const act = (a: SaveBarAction) =>
      h("button", {
        class: a === "never" || a === "dismiss" ? "btn" : "btn primary",
        type: "button",
        text: t(SAVE_BAR_LABELS[a]),
        on: {
          click: (e) => {
            if (!this.guard?.allows(e)) return;
            this.hide();
            view.onAction(a);
          },
        },
      });
    const message =
      view.mode === "update"
        ? t("saveBarUpdate", [view.title])
        : view.mode === "locked"
          ? t("saveBarLocked", [view.host])
          : t("saveBarSave", [view.host]);
    const primary: SaveBarAction = view.mode === "locked" ? "unlock" : view.mode;
    iso.root.append(
      h(
        "div",
        { class: "panel", attrs: { role: "dialog", "aria-label": t("extName") } },
        h("div", { class: "head" }, h("span", { class: "dot" }), t("extName")),
        h("div", { class: "msg", text: message }),
        view.username ? h("div", { class: "msg sub", text: view.username }) : null,
        view.crossSite
          ? h("div", { class: "msg sub", text: t("saveBarEnteredOn", [view.host]) })
          : null,
        h("div", { class: "row" }, act("never"), act("dismiss"), act(primary)),
      ),
    );
    mountHost(iso.host, this.doc);
    this.guard = new ClickGuard(iso.host, this.doc.defaultView ?? window);
    this.guard.attach();
  }

  hide(): void {
    this.guard?.detach();
    this.guard = null;
    this.iso?.host.remove();
    this.iso = null;
  }
}
