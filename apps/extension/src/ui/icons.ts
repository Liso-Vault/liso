// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Crisp inline SVG icons built with createElementNS (zero innerHTML, CSP-safe)
 * plus small shared UI primitives (password eye-toggle wrapper, monogram avatars).
 */

import { t } from "../lib/i18n.ts";
import type { ItemKind } from "../lib/items.ts";
import { h } from "./dom.ts";

const SVG_NS = "http://www.w3.org/2000/svg";

export type IconName =
  | "settings"
  | "lock"
  | "unlock"
  | "search"
  | "globe"
  | "vault"
  | "sparkles"
  | "key"
  | "card"
  | "user"
  | "file"
  | "copy"
  | "check"
  | "eye"
  | "eyeOff"
  | "refresh"
  | "arrowLeft"
  | "chevronRight"
  | "zap"
  | "shield"
  | "passkey"
  | "desktop"
  | "qr"
  | "alert"
  | "clock"
  | "externalLink"
  | "mail"
  | "help"
  | "logOut"
  | "gift"
  | "trash"
  | "star"
  | "x"
  | "sun"
  | "moon"
  | "monitor"
  | "plus"
  | "edit"
  | "pin";

type SvgShape =
  | ["path", string]
  | ["circle", number, number, number]
  | ["rect", number, number, number, number, number?]
  | ["line", number, number, number, number]
  | ["polyline", string];

const SHAPES: Record<IconName, SvgShape[]> = {
  settings: [
    ["circle", 12, 12, 3],
    [
      "path",
      "M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 0 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 0 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 0 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.604.852.997 1.51 1H21a2 2 0 0 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z",
    ],
  ],
  lock: [
    ["rect", 3, 11, 18, 11, 2],
    ["path", "M7 11V7a5 5 0 0 1 10 0v4"],
  ],
  unlock: [
    ["rect", 3, 11, 18, 11, 2],
    ["path", "M7 11V7a5 5 0 0 1 9.9-1"],
  ],
  search: [
    ["circle", 11, 11, 7],
    ["line", 21, 21, 16.65, 16.65],
  ],
  globe: [
    ["circle", 12, 12, 9],
    ["path", "M3.6 9h16.8M3.6 15h16.8"],
    ["path", "M12 3a13.5 13.5 0 0 1 0 18 13.5 13.5 0 0 1 0-18z"],
  ],
  vault: [
    ["rect", 3, 4, 18, 16, 3],
    ["circle", 12, 12, 3],
    ["path", "M12 9v-2M12 17v-2M9 12H7M17 12h-2"],
  ],
  sparkles: [
    ["path", "M12 3l1.9 5.1L19 10l-5.1 1.9L12 17l-1.9-5.1L5 10l5.1-1.9L12 3z"],
    ["path", "M19 15l.8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8L19 15z"],
  ],
  key: [
    ["circle", 7.5, 15.5, 4.5],
    ["path", "M21 2l-9.6 9.6"],
    ["path", "M15.5 7.5l3 3L21 8l-3-3"],
  ],
  card: [
    ["rect", 2, 5, 20, 14, 2.5],
    ["line", 2, 10, 22, 10],
  ],
  user: [
    ["circle", 12, 8, 4],
    ["path", "M4 20c0-3.8 3.6-6 8-6s8 2.2 8 6"],
  ],
  file: [
    ["path", "M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"],
    ["polyline", "14 2 14 8 20 8"],
  ],
  copy: [
    ["rect", 9, 9, 13, 13, 2],
    ["path", "M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"],
  ],
  check: [["polyline", "20 6 9 17 4 12"]],
  eye: [
    ["path", "M2 12s3.8-7 10-7 10 7 10 7-3.8 7-10 7-10-7-10-7z"],
    ["circle", 12, 12, 3],
  ],
  eyeOff: [
    ["path", "M17.94 17.94A10.1 10.1 0 0 1 12 19c-6.2 0-10-7-10-7a18.5 18.5 0 0 1 5.06-5.94"],
    ["path", "M9.9 5.2A9.8 9.8 0 0 1 12 5c6.2 0 10 7 10 7a18.6 18.6 0 0 1-2.16 3.19"],
    ["line", 2, 2, 22, 22],
  ],
  refresh: [
    ["path", "M21 12a9 9 0 1 1-2.64-6.36"],
    ["polyline", "21 3 21 9 15 9"],
  ],
  arrowLeft: [
    ["line", 19, 12, 5, 12],
    ["polyline", "12 19 5 12 12 5"],
  ],
  chevronRight: [["polyline", "9 18 15 12 9 6"]],
  zap: [["path", "M13 2L4 14h7l-1 8 9-12h-7l1-8z"]],
  shield: [
    ["path", "M12 2l7 3v6c0 5-3.4 9.3-7 11-3.6-1.7-7-6-7-11V5l7-3z"],
    ["polyline", "9 12 11 14 15 10"],
  ],
  passkey: [
    ["circle", 9, 8, 4],
    ["path", "M3 20c0-3.2 2.7-5 6-5"],
    ["circle", 17.5, 14.5, 2.5],
    ["path", "M17.5 17v4M17.5 19h2"],
  ],
  desktop: [
    ["rect", 2, 3, 20, 14, 2],
    ["line", 8, 21, 16, 21],
    ["line", 12, 17, 12, 21],
  ],
  qr: [
    ["rect", 3, 3, 7, 7, 1],
    ["rect", 14, 3, 7, 7, 1],
    ["rect", 3, 14, 7, 7, 1],
    ["path", "M14 14h3v3h-3zM19 14h2v2M14 19h2v2M19 19h2v2"],
  ],
  alert: [
    ["path", "M10.3 3.9L1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z"],
    ["line", 12, 9, 12, 13],
    ["circle", 12, 17, 0.7],
  ],
  clock: [
    ["circle", 12, 12, 9],
    ["polyline", "12 7 12 12 15.5 14"],
  ],
  externalLink: [
    ["path", "M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"],
    ["polyline", "15 3 21 3 21 9"],
    ["line", 10, 14, 21, 3],
  ],
  mail: [
    ["rect", 2, 4, 20, 16, 2],
    ["polyline", "22 6 12 13 2 6"],
  ],
  help: [
    ["circle", 12, 12, 9],
    ["path", "M9.1 9a3 3 0 0 1 5.8 1c0 2-3 2.5-3 4"],
    ["circle", 12, 17.2, 0.7],
  ],
  logOut: [
    ["path", "M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"],
    ["polyline", "16 17 21 12 16 7"],
    ["line", 21, 12, 9, 12],
  ],
  gift: [
    ["rect", 3, 8, 18, 4, 1],
    ["path", "M12 8v13M5 12v7a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-7"],
    ["path", "M7.5 8a2.5 2.5 0 0 1 0-5C11 3 12 8 12 8s1-5 4.5-5a2.5 2.5 0 0 1 0 5"],
  ],
  trash: [
    ["polyline", "3 6 5 6 21 6"],
    ["path", "M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6"],
    ["path", "M10 11v6M14 11v6M9 6V4a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v2"],
  ],
  star: [["path", "M12 2l3.1 6.3 6.9 1-5 4.9 1.2 6.8L12 17.8 5.8 21 7 14.2 2 9.3l6.9-1L12 2z"]],
  x: [
    ["line", 18, 6, 6, 18],
    ["line", 6, 6, 18, 18],
  ],
  sun: [
    ["circle", 12, 12, 4],
    [
      "path",
      "M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4",
    ],
  ],
  moon: [["path", "M21 12.8A9 9 0 1 1 11.2 3 7 7 0 0 0 21 12.8z"]],
  monitor: [
    ["rect", 2, 3, 20, 14, 2],
    ["line", 8, 21, 16, 21],
    ["line", 12, 17, 12, 21],
  ],
  plus: [
    ["line", 12, 5, 12, 19],
    ["line", 5, 12, 19, 12],
  ],
  edit: [
    ["path", "M11 4H4a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7"],
    ["path", "M18.5 2.5a2.12 2.12 0 0 1 3 3L12 15l-4 1 1-4 9.5-9.5z"],
  ],
  pin: [
    ["rect", 4, 4, 4, 4, 1],
    ["rect", 10, 4, 4, 4, 1],
    ["rect", 16, 4, 4, 4, 1],
    ["rect", 4, 10, 4, 4, 1],
    ["rect", 10, 10, 4, 4, 1],
    ["rect", 16, 10, 4, 4, 1],
    ["rect", 10, 16, 4, 4, 1],
  ],
};

export function icon(name: IconName, size = 16, cls = ""): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("width", String(size));
  svg.setAttribute("height", String(size));
  svg.setAttribute("fill", "none");
  svg.setAttribute("stroke", "currentColor");
  svg.setAttribute("stroke-width", "1.9");
  svg.setAttribute("stroke-linecap", "round");
  svg.setAttribute("stroke-linejoin", "round");
  svg.setAttribute("aria-hidden", "true");
  svg.setAttribute("class", cls ? `icon ${cls}` : "icon");
  for (const shape of SHAPES[name]) {
    if (shape[0] === "path") {
      const el = document.createElementNS(SVG_NS, "path");
      el.setAttribute("d", shape[1]);
      svg.append(el);
    } else if (shape[0] === "circle") {
      const el = document.createElementNS(SVG_NS, "circle");
      el.setAttribute("cx", String(shape[1]));
      el.setAttribute("cy", String(shape[2]));
      el.setAttribute("r", String(shape[3]));
      svg.append(el);
    } else if (shape[0] === "rect") {
      const el = document.createElementNS(SVG_NS, "rect");
      el.setAttribute("x", String(shape[1]));
      el.setAttribute("y", String(shape[2]));
      el.setAttribute("width", String(shape[3]));
      el.setAttribute("height", String(shape[4]));
      if (shape[5] !== undefined) el.setAttribute("rx", String(shape[5]));
      svg.append(el);
    } else if (shape[0] === "line") {
      const el = document.createElementNS(SVG_NS, "line");
      el.setAttribute("x1", String(shape[1]));
      el.setAttribute("y1", String(shape[2]));
      el.setAttribute("x2", String(shape[3]));
      el.setAttribute("y2", String(shape[4]));
      svg.append(el);
    } else if (shape[0] === "polyline") {
      const el = document.createElementNS(SVG_NS, "polyline");
      el.setAttribute("points", shape[1]);
      svg.append(el);
    }
  }
  return svg;
}

/** Wraps a password input with a reveal/hide eye button. */
export function passwordField(input: HTMLInputElement): HTMLElement {
  let shown = false;
  const toggle = h(
    "button",
    {
      class: "icon-btn pw-toggle",
      type: "button",
      title: t("actionReveal"),
      attrs: { "aria-label": t("actionReveal"), "aria-pressed": "false" },
      on: {
        click: () => {
          shown = !shown;
          input.type = shown ? "text" : "password";
          toggle.setAttribute("aria-pressed", String(shown));
          toggle.setAttribute("aria-label", shown ? t("actionHide") : t("actionReveal"));
          toggle.title = shown ? t("actionHide") : t("actionReveal");
          toggle.replaceChildren(icon(shown ? "eyeOff" : "eye", 15));
          input.focus();
        },
      },
    },
    icon("eye", 15),
  );
  return h("div", { class: "pw-wrap" }, input, toggle);
}

/** Item avatar: clean monogram for logins or category icon for cards/identities/other. */
export function itemAvatar(title: string, kind: ItemKind = "login"): HTMLElement {
  if (kind === "card") return h("span", { class: "avatar kind-card" }, icon("card", 16));
  if (kind === "identity") return h("span", { class: "avatar kind-identity" }, icon("user", 16));
  if (kind === "other") return h("span", { class: "avatar kind-other" }, icon("file", 16));
  const clean = title.trim();
  const initial = clean ? (Array.from(clean)[0] ?? "?").toUpperCase() : "?";
  return h("span", { class: "avatar", text: initial });
}

/** Animated SVG countdown ring for 30s TOTP codes. */
export function totpRing(remaining: number, period = 30): SVGSVGElement {
  const r = 10;
  const c = 2 * Math.PI * r;
  const pct = Math.max(0, Math.min(1, remaining / period));
  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("viewBox", "0 0 26 26");
  svg.setAttribute("width", "26");
  svg.setAttribute("height", "26");
  svg.setAttribute("class", remaining <= 5 ? "totp-ring low" : "totp-ring");
  svg.setAttribute("aria-hidden", "true");

  const bg = document.createElementNS(SVG_NS, "circle");
  bg.setAttribute("cx", "13");
  bg.setAttribute("cy", "13");
  bg.setAttribute("r", String(r));
  bg.setAttribute("class", "totp-track");

  const fg = document.createElementNS(SVG_NS, "circle");
  fg.setAttribute("cx", "13");
  fg.setAttribute("cy", "13");
  fg.setAttribute("r", String(r));
  fg.setAttribute("class", "totp-progress");
  fg.setAttribute("stroke-dasharray", String(c));
  fg.setAttribute("stroke-dashoffset", String(c * (1 - pct)));
  fg.setAttribute("transform", "rotate(-90 13 13)");

  svg.append(bg, fg);
  return svg;
}
