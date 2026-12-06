// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Background bootstrap. Listeners are registered synchronously on every start (MV3 rule: a
 * restarted worker must have them before the event that woke it is dispatched).
 */
import { browser } from "wxt/browser";
import { t } from "../lib/i18n.ts";
import { domClipboard, offscreenClipboard } from "./clipboard-writers.ts";
import { BackgroundEngine } from "./engine.ts";
import { route } from "./router.ts";

const MENU_FILL = "liso-fill";
const MENU_GENERATE = "liso-generate";
const MENU_LOCK = "liso-lock";

/** Locks the vault when the OS reports the screen locked (audit E2b). */
export async function onIdleState(
  engine: Pick<BackgroundEngine, "init" | "lock">,
  state: string,
): Promise<void> {
  if (state !== "locked") return;
  await engine.init();
  await engine.lock();
}

export function startBackground(opts: { firefox: boolean; safari?: boolean }): BackgroundEngine {
  const nonChromium = opts.firefox || opts.safari === true;
  const engine = new BackgroundEngine({
    // Firefox and Safari do not implement the Chrome offscreen API; use direct DOM clipboard writes.
    clipboard: nonChromium ? domClipboard() : offscreenClipboard(),
    // Chrome MV3 service workers use a 20 s keepalive ping while unlocked; Firefox event pages
    // and Safari background contexts suspend independently and rely on alarm/wake catch-up.
    keepAlive: !nonChromium,
  });

  browser.runtime.onMessage.addListener((msg, sender, sendResponse) => {
    // Messages for the offscreen document are not ours.
    if ((msg as { target?: string })?.target === "offscreen") return false;
    route(engine, msg, sender).then(sendResponse, () =>
      sendResponse({ ok: false, error: "internal" }),
    );
    return true;
  });

  browser.alarms.onAlarm.addListener((alarm) => {
    void engine.handleAlarm(alarm.name);
  });

  browser.commands.onCommand.addListener((command, tab) => {
    if (command !== "fill-login") return;
    void (async () => {
      const id =
        tab?.id ?? (await browser.tabs.query({ active: true, currentWindow: true }))[0]?.id;
      if (id !== undefined) await engine.commandFill(id);
    })();
  });

  browser.runtime.onInstalled.addListener(() => {
    void browser.contextMenus.removeAll().then(() => {
      browser.contextMenus.create({
        id: MENU_FILL,
        title: t("menuFillLogin"),
        contexts: ["editable"],
      });
      browser.contextMenus.create({
        id: MENU_GENERATE,
        title: t("menuGenerateFill"),
        contexts: ["editable"],
      });
      browser.contextMenus.create({ id: MENU_LOCK, title: t("menuLock"), contexts: ["action"] });
    });
  });

  browser.contextMenus.onClicked.addListener((info, tab) => {
    void (async () => {
      await engine.init();
      if (info.menuItemId === MENU_LOCK) return engine.lock();
      if (tab?.id === undefined) return;
      if (info.menuItemId === MENU_FILL) return engine.commandFill(tab.id, info.frameId);
      if (info.menuItemId === MENU_GENERATE) return engine.commandGenerate(tab.id, info.frameId);
    })();
  });

  // Lock with the OS: screen lock, or sleep, which Chrome and Firefox report as "locked".
  browser.idle?.onStateChanged.addListener((state) => void onIdleState(engine, state));

  // Keep the toolbar badge count in sync with the active tab.
  browser.tabs?.onActivated?.addListener((info) => {
    void engine.init().then(() => engine.updateBadge(info.tabId));
  });
  browser.tabs?.onUpdated?.addListener((tabId, change, tab) => {
    if (change.url || change.status === "complete") {
      if (tab.active) void engine.init().then(() => engine.updateBadge(tabId, tab.url));
    }
  });

  browser.runtime.onStartup.addListener(() => {
    void engine.init().then(() => engine.catchUp("startup"));
  });

  if (opts.safari) {
    // Safari may suspend the background context and drop WebSockets silently; trigger a catch-up
    // sync on every wake so state recovers cleanly alongside 1-minute alarms and popup-open sync.
    void engine.init().then(() => engine.catchUp("startup"));
  } else {
    void engine.init();
  }
  return engine;
}
