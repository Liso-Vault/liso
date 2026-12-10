// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Dispatches validated requests to the engine. Trust comes from the browser-provided sender:
 * extension pages (popup, options) may use the UI API; content scripts only get the `cs.*` API,
 * always scoped to their own frame URL and tab. Anything else is refused.
 */
import { browser } from "wxt/browser";
import { isContentRequest, parseRequest, type Request, type Response } from "../lib/messages.ts";
import { type BackgroundEngine, EngineError, type Sender } from "./engine.ts";

export interface RuntimeSender extends Sender {
  id?: string | undefined;
  origin?: string | undefined;
}

export type SenderKind = "page" | "content" | "unknown";

export function senderKind(
  sender: RuntimeSender,
  runtimeId: string,
  extensionOrigin: string,
): SenderKind {
  if (sender.id !== runtimeId) return "unknown";
  if (sender.url?.startsWith(extensionOrigin)) return "page";
  if (sender.tab?.id !== undefined && sender.url && /^https?:/i.test(sender.url)) return "content";
  return "unknown";
}

function errorCode(err: unknown): string {
  if (err instanceof EngineError) return err.code;
  const code = (err as { code?: unknown })?.code;
  return typeof code === "string" ? code : "internal";
}

export async function route(
  engine: BackgroundEngine,
  raw: unknown,
  sender: RuntimeSender,
  env: { runtimeId: string; extensionOrigin: string } = {
    runtimeId: browser.runtime.id,
    extensionOrigin: browser.runtime.getURL("/"),
  },
): Promise<Response> {
  const req = parseRequest(raw);
  if (!req) return { ok: false, error: "bad_request" };
  const kind = senderKind(sender, env.runtimeId, env.extensionOrigin);
  if (kind === "unknown") return { ok: false, error: "forbidden" };
  if (isContentRequest(req) !== (kind === "content")) return { ok: false, error: "forbidden" };
  try {
    await engine.init();
    return { ok: true, data: await dispatch(engine, req, sender) };
  } catch (err) {
    return { ok: false, error: errorCode(err) };
  }
}

async function dispatch(e: BackgroundEngine, req: Request, sender: Sender): Promise<unknown> {
  switch (req.type) {
    // ---- extension pages
    case "status":
      return e.status();
    case "popup.opened":
      await e.activity();
      void e.catchUp("popup");
      return e.status();
    case "setup.recover":
      return e.recover(req.serverUrl, req.phrase, req.password);
    case "pair.start":
      return e.startPairing(req.serverUrl);
    case "pair.status":
      return e.pairingStatus();
    case "pair.code":
      e.submitPairingCode(req.code);
      return e.pairingStatus();
    case "pair.finish":
      return e.pairingStatus();
    case "pair.cancel":
      e.cancelPairing();
      return e.pairingStatus();
    case "unlock":
      return e.unlock(req.password);
    case "lock":
      await e.lock();
      return e.status();
    case "signout":
      await e.signOut();
      return e.status();
    case "search":
      await e.activity();
      return e.search(req.query);
    case "site.matches":
      return e.siteMatches(await e.activeTabUrl());
    case "site.confirm":
      await e.confirmSuggestion(req.vaultId, req.recordId, await e.activeTabUrl());
      return true;
    case "item.get":
      await e.activity();
      return e.itemDetail(req.vaultId, req.recordId);
    case "item.reveal":
      await e.activity();
      return e.reveal(req.vaultId, req.recordId, req.fieldId);
    case "copy":
      await e.copy(req.vaultId, req.recordId, req.what);
      return true;
    case "copy.text":
      await e.copyText(req.text);
      return true;
    case "totp.code":
      return e.totpCode(req.vaultId, req.recordId);
    case "generate":
      return e.generate();
    case "fill.tab":
      await e.fillActiveTab(req.vaultId, req.recordId, req.confirmInsecure);
      return true;
    case "settings.get":
      return e.getSettings();
    case "settings.set":
      return e.setSettings(req.patch);
    case "sync.now":
      await e.catchUp("manual");
      return e.status();
    case "passkey.list":
      return e.passkeyList();
    case "passkey.enrollBegin":
      return e.passkeyEnrollBegin(req.password);
    case "passkey.enrollFinish":
      return e.passkeyEnrollFinish(req.ticket, req.credentialId, req.prfOutput, req.attachment);
    case "passkey.enrollCancel":
      await e.passkeyEnrollCancel();
      return true;
    case "passkey.remove":
      return e.passkeyRemove(req.id);
    case "passkey.unlockBegin":
      return e.passkeyUnlockBegin();
    case "passkey.unlock":
      return e.passkeyUnlock(req.credentialId, req.prfOutput);
    case "UNLOCK_WITH_DESKTOP":
      return e.unlockWithDesktop();
    case "desktop.available":
      return e.desktopBridgeAvailable();
    case "move.follow":
      return e.followMove();
    case "gift.availability":
      return e.giftAvailability();
    case "gift.preview":
      return e.giftPreview(req.code);
    case "gift.redeem":
      return e.giftRedeem(req.code);
    case "pin.status":
      return e.pinStatus();
    case "pin.set":
      return e.pinSet(req.pin, req.persistAcrossRestart);
    case "pin.remove":
      return e.pinRemove();
    case "pin.unlock":
      return e.pinUnlock(req.pin);
    case "vaults.list":
      return e.listVaults();
    case "item.create":
      return e.createItem(req);
    case "item.update":
      return e.updateItem(req);
    case "item.delete":
      await e.deleteItem(req.vaultId, req.recordId);
      return true;
    case "item.toggleFavorite":
      return e.toggleFavorite(req.vaultId, req.recordId);
    case "generate.passphrase":
      return e.generatePassphrase(req);
    case "gen.history":
      return e.getGenHistory();
    case "gen.historyPush":
      await e.pushGenHistory(req.value);
      return true;
    // ---- content scripts (scoped to the sender frame)
    case "cs.matches":
      return e.contentMatches(sender);
    case "cs.fill":
      return e.contentFill(req, sender);
    case "cs.submitted":
      return e.contentSubmitted(req, sender);
    case "cs.stepUsername":
      return e.contentStepUsername(req.username, sender);
    case "cs.pendingSave":
      return e.contentPendingSave(sender);
    case "cs.saveAction": {
      const r = await e.contentSaveAction(req.action, sender);
      // Saving while locked: unlock in the popup; the engine saves right after the unlock.
      if (r.unlock) await openPopup().catch(() => undefined);
      return r;
    }
    case "cs.generate":
      return e.contentGenerate(sender);
    case "cs.totp":
      return e.contentTotp(req.vaultId, req.recordId, sender);
    case "cs.openPopup":
      await openPopup();
      return true;
    case "PASSKEY_LIST":
      return e.passkeyProviderList(req, sender);
    case "PASSKEY_CREATE":
      return e.passkeyProviderCreate(req, sender);
    case "PASSKEY_GET":
      return e.passkeyProviderGet(req, sender);
  }
}

async function openPopup(): Promise<void> {
  const action = browser.action as unknown as { openPopup?: () => Promise<void> };
  try {
    if (action.openPopup) {
      await action.openPopup();
      return;
    }
  } catch {}
  await browser.windows.create({
    url: browser.runtime.getURL("/popup.html"),
    type: "popup",
    width: 380,
    height: 600,
  });
}
