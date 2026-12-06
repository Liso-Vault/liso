// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Extension-origin inline menu iframe: receives view data over a single-use MessageChannel
 * authenticated by the per-instance nonce in location.hash. Vault item titles and usernames
 * live strictly inside the extension origin — never in the host web page's DOM.
 */
import "../../ui/theme.css";
import "./style.css";
import { t } from "../../lib/i18n.ts";
import { clear, h } from "../../ui/dom.ts";

export type SerializedMenuView =
  | { kind: "locked" }
  | { kind: "message"; message: string }
  | { kind: "confirm"; message: string; confirmLabel: string }
  | {
      kind: "list";
      warning?: string;
      sections: { title: string; entries: { id: number; title: string; subtitle: string }[] }[];
      empty: string;
    };

const app = document.getElementById("app") as HTMLElement;
const expectedNonce = location.hash.replace(/^#/, "");
let port: MessagePort | null = null;

function reportHeight(): void {
  if (!port) return;
  const hPx = Math.ceil(app.getBoundingClientRect().height);
  port.postMessage({ type: "height", height: Math.max(48, Math.min(360, hPx)) });
}

function sendAction(action: Record<string, unknown>): void {
  port?.postMessage(action);
}

function makeButton(
  cls: string,
  label: string,
  action: Record<string, unknown>,
): HTMLButtonElement {
  return h("button", {
    class: cls,
    text: label,
    type: "button",
    on: {
      mousedown: (e) => e.preventDefault(),
      click: (e) => {
        if (!e.isTrusted) return;
        sendAction(action);
      },
    },
  });
}

function render(view: SerializedMenuView): void {
  clear(app);
  const panel = h(
    "div",
    { class: "panel", attrs: { role: "dialog", "aria-label": t("extName") } },
    h("div", { class: "head" }, h("span", { class: "dot" }), t("extName")),
  );
  switch (view.kind) {
    case "locked":
      panel.append(
        h("div", { class: "msg", text: t("inlineLocked") }),
        h(
          "div",
          { class: "actions-row" },
          makeButton("btn small primary", t("actionUnlock"), { type: "unlock" }),
        ),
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
          { class: "actions-row" },
          makeButton("btn small", t("actionCancel"), { type: "cancel" }),
          makeButton("btn small primary", view.confirmLabel, { type: "confirm" }),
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
          const b = makeButton("item", "", { type: "pick", id: en.id });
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
  app.append(panel);
  requestAnimationFrame(reportHeight);
}

window.addEventListener("message", (e) => {
  if (port || !expectedNonce) return;
  const data = e.data as { type?: string; nonce?: string } | null;
  if (data?.type !== "liso.init" || data.nonce !== expectedNonce || !e.ports[0]) return;
  port = e.ports[0];
  port.onmessage = (ev) => {
    const msg = ev.data as { type?: string; view?: SerializedMenuView } | null;
    if (msg?.type === "render" && msg.view) render(msg.view);
  };
  port.postMessage({ type: "ready" });
});
