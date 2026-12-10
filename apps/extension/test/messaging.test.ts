// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
// Content script <-> background over a fake `browser` runtime: the background routes by the
// browser-stamped sender, fills only the sender's own frame, and drives the save/update bar.
import type { ItemRecord } from "@liso/contracts";
import { buildItemFromTemplate, MemoryStorage } from "@liso/sync-ts";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";
import { BackgroundEngine } from "../src/background/engine.ts";
import { type RuntimeSender, route } from "../src/background/router.ts";
import { ContentController } from "../src/content/main.ts";
import { runtimeTransport } from "../src/content/transport.ts";
import type { ContentMatches, FillResult, Response } from "../src/lib/messages.ts";
import { loadPage, offlineAccount, offlineVaultFactory, PASSWORD, packs } from "./helpers.ts";

const P = packs();
const TOP = "https://github.com/login";
const content = (url = TOP, frameId = 0, topUrl = url): RuntimeSender => ({
  id: fakeBrowser.runtime.id,
  url,
  frameId,
  tab: { id: 1, url: topUrl },
});
/** A top frame in another tab. */
const inTab = (id: number, url: string): RuntimeSender => ({
  id: fakeBrowser.runtime.id,
  url,
  frameId: 0,
  tab: { id, url },
});
const popup = (): RuntimeSender => ({
  id: fakeBrowser.runtime.id,
  url: fakeBrowser.runtime.getURL("/popup.html"),
});

let engine: BackgroundEngine;
let sender: RuntimeSender;
let clip: string[];
let vaultId: string;
let githubId: string;

/** What the browser does: stamps the real sender on every runtime message. */
function wireRuntime() {
  fakeBrowser.runtime.onMessage.addListener(((
    msg: unknown,
    s: RuntimeSender,
    respond: (r: unknown) => void,
  ) => {
    const type = (msg as { type?: string })?.type ?? "";
    if (type.startsWith("tab.") || type === "bg.changed") return false;
    route(engine, msg, s).then(respond);
    return true;
  }) as never);
  (fakeBrowser.runtime as unknown as { sendMessage: unknown }).sendMessage = async (
    msg: unknown,
  ) => {
    let respond!: (r: unknown) => void;
    const p = new Promise((r) => {
      respond = r;
    });
    const results = await fakeBrowser.runtime.onMessage.trigger(
      msg as never,
      sender as never,
      respond as never,
    );
    return results.some((r: unknown) => r === true) ? p : undefined;
  };
}

function stubLayout() {
  vi.spyOn(Element.prototype, "getBoundingClientRect").mockReturnValue({
    x: 10,
    y: 10,
    left: 10,
    top: 10,
    width: 200,
    height: 30,
    right: 210,
    bottom: 40,
    toJSON() {},
  } as DOMRect);
}

async function send<T>(msg: unknown, s: RuntimeSender = sender): Promise<Response<T>> {
  return route(engine, msg, s) as Promise<Response<T>>;
}

beforeEach(async () => {
  stubLayout();
  const storage = new MemoryStorage();
  ({ vaultId } = await offlineAccount(storage));
  clip = [];
  engine = new BackgroundEngine({
    clipboard: { write: async (t) => void clip.push(t) },
    openVault: offlineVaultFactory(storage),
    packs: P,
  });
  await engine.init();
  await engine.unlock(PASSWORD);
  const item = buildItemFromTemplate({
    template: P.template("liso.login") as never,
    templateRef: P.templateRef("liso.login") as ItemRecord["template"],
    values: {
      username: "octocat",
      password: "hunter2-SECRET",
      url: "https://github.com",
      totp: "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub",
    },
    url: "https://github.com",
  });
  githubId = await engine.current.put(vaultId, item);
  sender = content();
  wireRuntime();
});

afterEach(async () => {
  vi.restoreAllMocks();
  await engine.lock();
});

describe("sender trust", () => {
  it("refuses UI requests from content scripts and content requests from pages", async () => {
    expect(
      await send({ type: "item.reveal", vaultId, recordId: githubId, fieldId: "password" }),
    ).toEqual({
      ok: false,
      error: "forbidden",
    });
    expect(await send({ type: "cs.matches" }, popup())).toEqual({ ok: false, error: "forbidden" });
  });

  it("refuses other extensions and malformed messages", async () => {
    expect(
      await send(
        { type: "status" },
        { id: "evil-extension", url: "chrome-extension://evil/x.html" },
      ),
    ).toEqual({
      ok: false,
      error: "forbidden",
    });
    expect(await send({ type: "unlock" }, popup())).toEqual({ ok: false, error: "bad_request" });
    expect(await send({ type: "nope" }, popup())).toEqual({ ok: false, error: "bad_request" });
    expect(await send("hello", popup())).toEqual({ ok: false, error: "bad_request" });
  });
});

describe("content <-> background", () => {
  it("cs.matches lists this site's logins without any secret", async () => {
    const r = await send<ContentMatches>({ type: "cs.matches" });
    expect(r.ok && r.data.logins.map((l) => l.username)).toEqual(["octocat"]);
    expect(JSON.stringify(r)).not.toContain("hunter2-SECRET");
    expect(JSON.stringify(r)).not.toContain("JBSWY3DPEHPK3PXP");
  });

  it("popup Fill -> tab message -> content fill, then TOTP auto-copy", async () => {
    loadPage("classic-login.html");
    const controller = new ContentController(runtimeTransport(), window);
    controller.scan();
    vi.spyOn(fakeBrowser.tabs, "query").mockResolvedValue([{ id: 1, url: TOP }] as never);
    const delivered = new Promise<void>((resolve) => {
      vi.spyOn(fakeBrowser.tabs, "sendMessage").mockImplementation((async (
        _tab: number,
        msg: never,
      ) => {
        await controller.onTabMessage(msg);
        resolve();
      }) as never);
    });
    const r = await send({ type: "fill.tab", vaultId, recordId: githubId }, popup());
    expect(r).toEqual({ ok: true, data: true });
    await delivered;
    expect((document.getElementById("login_field") as HTMLInputElement).value).toBe("octocat");
    expect((document.getElementById("password") as HTMLInputElement).value).toBe("hunter2-SECRET");
    expect(clip.at(-1)).toMatch(/^\d{6}$/);
  });

  it("refuses a cross-origin iframe even if it names a valid item", async () => {
    const evilFrame = content("https://evil.example/frame", 3, TOP);
    const m = await send<ContentMatches>({ type: "cs.matches" }, evilFrame);
    expect(m.ok && m.data.allowed).toBe(false);
    const r = await send<FillResult>(
      {
        type: "cs.fill",
        vaultId,
        recordId: githubId,
        kind: "login",
        fieldsVisible: true,
        pageUrl: TOP,
      },
      evilFrame,
    );
    expect(r).toEqual({
      ok: true,
      data: { filled: false, reason: "cross_origin_iframe", overridable: false },
    });
  });

  it("refuses a page whose eTLD+1 does not match the item", async () => {
    const r = await send<FillResult>(
      { type: "cs.fill", vaultId, recordId: githubId, kind: "login", fieldsVisible: true },
      content("https://github-login.example/"),
    );
    expect(r.ok && r.data).toEqual({ filled: false, reason: "site_mismatch", overridable: false });
  });

  it("asks before filling on http and fills after confirmation", async () => {
    const http = content("http://github.com/login");
    const req = {
      type: "cs.fill",
      vaultId,
      recordId: githubId,
      kind: "login",
      fieldsVisible: true,
    };
    expect(
      (await send<FillResult>(req, http)).ok && (await send<FillResult>(req, http)),
    ).toMatchObject({
      data: { filled: false, reason: "insecure_http", overridable: true },
    });
    const ok = await send<FillResult>({ ...req, confirmInsecure: true }, http);
    expect(ok.ok && ok.data.filled).toBe(true);
  });

  it("refuses invisible fields reported by the content script", async () => {
    const r = await send<FillResult>({
      type: "cs.fill",
      vaultId,
      recordId: githubId,
      kind: "login",
      fieldsVisible: false,
    });
    expect(r.ok && r.data).toMatchObject({ filled: false, reason: "invisible_field" });
  });

  it("refuses a card fill for a login item", async () => {
    const r = await send<FillResult>({
      type: "cs.fill",
      vaultId,
      recordId: githubId,
      kind: "card",
      fieldsVisible: true,
    });
    expect(r.ok && r.data).toMatchObject({ filled: false });
  });
});

describe("card and identity fills (audit E5b)", () => {
  const SHOP = "https://shop.test/checkout";
  let cardId: string;
  beforeEach(async () => {
    const card = buildItemFromTemplate({
      template: P.template("liso.card") as never,
      templateRef: P.templateRef("liso.card") as ItemRecord["template"],
      values: {
        cardholder: "Mona Octocat",
        cardNumber: "4111111111111111",
        cardExpiry: "2028-04",
        cardCvc: "123",
      } as never, // card roles; the helper's type only names login roles
    });
    cardId = await engine.current.put(vaultId, card);
  });
  const fillCard = (s: RuntimeSender, extra: Record<string, unknown> = {}) =>
    send<FillResult>(
      { type: "cs.fill", vaultId, recordId: cardId, kind: "card", fieldsVisible: true, ...extra },
      s,
    );

  it("asks before the first card fill on a site, then remembers the site", async () => {
    const first = await fillCard(content(SHOP));
    expect(first.ok && first.data).toEqual({
      filled: false,
      reason: "site_unconfirmed",
      overridable: true,
      title: expect.any(String),
      site: "shop.test",
    });
    const confirmed = await fillCard(content(SHOP), { confirmSite: true });
    expect(confirmed.ok && confirmed.data).toMatchObject({
      filled: true,
      values: { ccNumber: "4111111111111111", ccCsc: "123" },
    });
    // The item now carries the site, so the next fill needs no confirmation.
    const again = await fillCard(content("https://shop.test/other"));
    expect(again.ok && again.data).toMatchObject({ filled: true });
    // A different site still asks.
    const other = await fillCard(content("https://evil.test/"));
    expect(other.ok && other.data).toMatchObject({ filled: false, reason: "site_unconfirmed" });
  });

  it("never sends the security code into a subframe and refuses cross-origin card frames", async () => {
    await fillCard(content(SHOP), { confirmSite: true });
    const sub = await fillCard(content("https://shop.test/pay-frame", 2, SHOP));
    expect(sub.ok && sub.data).toMatchObject({ filled: true });
    expect(sub.ok && sub.data.filled && sub.data.values.ccCsc).toBeUndefined();
    const port = await fillCard(content("https://shop.test:8443/pay", 2, SHOP));
    expect(port.ok && port.data).toMatchObject({ filled: false, reason: "cross_origin_iframe" });
    const stripe = await fillCard(content("https://js.stripe.com/v3", 2, SHOP), {
      confirmSite: true,
    });
    expect(stripe.ok && stripe.data).toMatchObject({
      filled: false,
      reason: "cross_origin_iframe",
    });
  });

  it("refuses hidden card fields even after the site is confirmed", async () => {
    const r = await fillCard(content(SHOP), { confirmSite: true, fieldsVisible: false });
    expect(r.ok && r.data).toMatchObject({ filled: false, reason: "invisible_field" });
  });
});

describe("save / update bar flow", () => {
  it("offers an update after a submit with a new password, and applies it", async () => {
    const submit = await send<{ show: boolean }>({
      type: "cs.submitted",
      username: "octocat",
      password: "new-pass-123",
    });
    expect(submit).toEqual({ ok: true, data: { show: true } });
    // The next page on the same site (after the login redirect) shows the bar.
    const next = content("https://github.com/dashboard");
    const pending = await send({ type: "cs.pendingSave" }, next);
    expect(pending).toEqual({
      ok: true,
      data: {
        mode: "update",
        title: "github.com",
        username: "octocat",
        host: "github.com",
        kind: "login",
        crossSite: false,
      },
    });
    expect(JSON.stringify(pending)).not.toContain("new-pass-123");
    // Another tab does not see it; another site in the same tab sees it, marked as such.
    expect(await send({ type: "cs.pendingSave" }, inTab(2, "https://github.com/"))).toEqual({
      ok: true,
      data: null,
    });
    expect(await send({ type: "cs.pendingSave" }, content("https://example.org/"))).toMatchObject({
      ok: true,
      data: { host: "github.com", crossSite: true },
    });
    await send({ type: "cs.saveAction", action: "update" }, next);
    expect(engine.reveal(vaultId, githubId, "password")).toBe("new-pass-123");
  });

  it("saves a new login and remembers 'never for this site'", async () => {
    const page = content("https://gitlab.com/users/sign_in");
    await send({ type: "cs.submitted", username: "tanuki", password: "gl-pass-1" }, page);
    const r = await send<{ recordId: string | null }>(
      { type: "cs.saveAction", action: "save" },
      page,
    );
    expect(r.ok && r.data.recordId).toBeTruthy();
    expect(engine.search("tanuki").map((s) => s.title)).toEqual(["gitlab.com"]);

    const other = content("https://news.example.com/login");
    await send({ type: "cs.submitted", username: "reader", password: "pw-2222" }, other);
    await send({ type: "cs.saveAction", action: "never" }, other);
    expect((await engine.getSettings()).neverSave).toContain("example.com");
    expect(
      await send({ type: "cs.submitted", username: "reader", password: "pw-3333" }, other),
    ).toEqual({
      ok: true,
      data: { show: false },
    });
  });

  it("content script captures a submit and shows the bar on the same page", async () => {
    loadPage("classic-login.html");
    const controller = new ContentController(runtimeTransport(), window);
    controller.scan();
    (document.getElementById("login_field") as HTMLInputElement).value = "octocat";
    (document.getElementById("password") as HTMLInputElement).value = "changed-pass-9";
    const form = controller.state.logins[0];
    if (!form) throw new Error("no form");
    const before = document.documentElement.children.length;
    controller.captureSubmit(form);
    await vi.waitFor(async () => {
      const r = await send({ type: "cs.pendingSave" });
      expect(r.ok && r.data).toMatchObject({ mode: "update" });
    });
    await controller.checkPendingSave();
    // The closed-shadow save bar host, mounted as the last child of <html> (anti-clickjacking).
    expect(document.documentElement.children.length).toBe(before + 1);
  });
});

describe("save while locked", () => {
  const GITLAB = "https://gitlab.com/users/sign_in";

  it("keeps the login in memory, unlocks from the bar, then saves it", async () => {
    await engine.lock();
    const page = content(GITLAB);
    expect(
      await send({ type: "cs.submitted", username: "tanuki", password: "gl-pass-1" }, page),
    ).toEqual({ ok: true, data: { show: true } });
    // storage.session only (memory); never storage.local.
    expect(JSON.stringify(await fakeBrowser.storage.local.get(null))).not.toContain("gl-pass-1");
    const next = content("https://gitlab.com/dashboard");
    expect(await send({ type: "cs.pendingSave" }, next)).toEqual({
      ok: true,
      data: {
        mode: "locked",
        title: "gitlab.com",
        username: "tanuki",
        host: "gitlab.com",
        kind: "login",
        crossSite: false,
      },
    });
    expect(await send({ type: "cs.saveAction", action: "unlock" }, next)).toEqual({
      ok: true,
      data: { recordId: null, unlock: true },
    });
    await engine.unlock(PASSWORD);
    expect(engine.search("tanuki").map((s) => s.title)).toEqual(["gitlab.com"]);
    expect(await send({ type: "cs.pendingSave" }, next)).toEqual({ ok: true, data: null });
  });

  it("saves nothing after unlock when the password is the one already saved", async () => {
    await engine.lock();
    await send({ type: "cs.submitted", username: "octocat", password: "hunter2-SECRET" });
    await send({ type: "cs.saveAction", action: "unlock" });
    await engine.unlock(PASSWORD);
    expect(engine.search("octocat")).toHaveLength(1);
    expect(engine.reveal(vaultId, githubId, "password")).toBe("hunter2-SECRET");
    expect(await send({ type: "cs.pendingSave" })).toEqual({ ok: true, data: null });
  });

  it("respects 'never save' for the site, before and after the unlock", async () => {
    await engine.lock();
    await engine.setSettings({ neverSave: ["gitlab.com"] });
    expect(
      await send({ type: "cs.submitted", username: "t", password: "pw-1111" }, content(GITLAB)),
    ).toEqual({ ok: true, data: { show: false } });
    await engine.setSettings({ neverSave: [] });
    await send({ type: "cs.submitted", username: "t", password: "pw-2222" }, content(GITLAB));
    await send({ type: "cs.saveAction", action: "unlock" }, content(GITLAB));
    await engine.setSettings({ neverSave: ["gitlab.com"] });
    await engine.unlock(PASSWORD);
    expect(engine.search("gitlab")).toHaveLength(0);
  });

  it("an unlock from the toolbar turns the locked bar into an update", async () => {
    await engine.lock();
    await send({ type: "cs.submitted", username: "octocat", password: "new-pass-77" });
    await engine.unlock(PASSWORD);
    expect(await send({ type: "cs.pendingSave" })).toMatchObject({
      ok: true,
      data: { mode: "update", title: "github.com", username: "octocat" },
    });
    await send({ type: "cs.saveAction", action: "update" });
    expect(engine.reveal(vaultId, githubId, "password")).toBe("new-pass-77");
  });

  it("a locked change-password form without a username updates the right login after unlock", async () => {
    await engine.lock();
    const page = content("https://github.com/settings/security");
    await send(
      {
        type: "cs.submitted",
        username: "",
        password: "hunter2-SECRET",
        newPassword: "rotated-locked-1",
        kind: "change",
      },
      page,
    );
    await send({ type: "cs.saveAction", action: "unlock" }, page);
    await engine.unlock(PASSWORD);
    expect(engine.reveal(vaultId, githubId, "password")).toBe("rotated-locked-1");
    expect(engine.search("github")).toHaveLength(1);
  });

  it("locking drops a pending login", async () => {
    await send({ type: "cs.submitted", username: "octocat", password: "new-pass-88" });
    await engine.lock();
    expect(await send({ type: "cs.pendingSave" })).toEqual({ ok: true, data: null });
  });
});

describe("two-step sign-ins, redirects and change forms", () => {
  it("uses step one's username for a password-only step in the same tab and site", async () => {
    const step1 = content("https://accounts.example.com/signin/identifier");
    expect(await send({ type: "cs.stepUsername", username: "ada@example.com" }, step1)).toEqual({
      ok: true,
      data: true,
    });
    const step2 = content("https://accounts.example.com/signin/password");
    await send({ type: "cs.submitted", username: "", password: "two-step-1" }, step2);
    expect(await send({ type: "cs.pendingSave" }, step2)).toMatchObject({
      data: { username: "ada@example.com", mode: "save" },
    });
    // Another tab, or another site in this tab, does not get it.
    const other = inTab(2, "https://accounts.example.com/signin/password");
    await send({ type: "cs.submitted", username: "", password: "two-step-2" }, other);
    expect(await send({ type: "cs.pendingSave" }, other)).toMatchObject({ data: { username: "" } });
    const elsewhere = content("https://login.example.org/password");
    await send({ type: "cs.submitted", username: "", password: "two-step-3" }, elsewhere);
    expect(await send({ type: "cs.pendingSave" }, elsewhere)).toMatchObject({
      data: { username: "" },
    });
    expect(await send({ type: "cs.stepUsername", username: "  " }, step1)).toEqual({
      ok: false,
      error: "bad_request",
    });
  });

  it("shows a login after a redirect to another site (same tab only) and saves it for the original site", async () => {
    const idp = content("https://login.microsoftonline.com/common/login");
    await send({ type: "cs.submitted", username: "ada@contoso.com", password: "ms-pass-1" }, idp);
    const app = content("https://www.office.com/?auth=2");
    expect(await send({ type: "cs.pendingSave" }, app)).toEqual({
      ok: true,
      data: {
        mode: "save",
        title: "microsoftonline.com",
        username: "ada@contoso.com",
        host: "login.microsoftonline.com",
        kind: "login",
        crossSite: true,
      },
    });
    expect(await send({ type: "cs.pendingSave" }, inTab(2, "https://www.office.com/"))).toEqual({
      ok: true,
      data: null,
    });
    const frame = content("https://www.office.com/embed", 3, "https://www.office.com/");
    expect(await send({ type: "cs.pendingSave" }, frame)).toEqual({ ok: true, data: null });
    const r = await send<{ recordId: string }>({ type: "cs.saveAction", action: "save" }, app);
    const id = r.ok ? r.data.recordId : "";
    expect(engine.itemDetail(vaultId, id).urls).toEqual(["https://login.microsoftonline.com"]);
  });

  it("a change-password form without a username updates the login whose password it replaces", async () => {
    const page = content("https://github.com/settings/password");
    await send(
      {
        type: "cs.submitted",
        username: "",
        password: "hunter2-SECRET",
        newPassword: "rotated-9",
        kind: "change",
      },
      page,
    );
    expect(await send({ type: "cs.pendingSave" }, page)).toMatchObject({
      data: { mode: "update", username: "octocat", kind: "change" },
    });
    await send({ type: "cs.saveAction", action: "update" }, page);
    expect(engine.reveal(vaultId, githubId, "password")).toBe("rotated-9");
  });
});

describe("fills that reach subframes", () => {
  it("popup Fill falls back to same-site subframes when the top frame has no login form", async () => {
    vi.spyOn(fakeBrowser.tabs, "query").mockResolvedValue([{ id: 1, url: TOP }] as never);
    const calls: unknown[][] = [];
    vi.spyOn(fakeBrowser.tabs, "sendMessage").mockImplementation((async (...args: unknown[]) => {
      calls.push(args);
      return calls.length === 1 ? { handled: false } : undefined;
    }) as never);
    await send({ type: "fill.tab", vaultId, recordId: githubId }, popup());
    expect(calls).toEqual([
      [1, { type: "tab.fill", vaultId, recordId: githubId }, { frameId: 0 }],
      [1, { type: "tab.fill", vaultId, recordId: githubId, frames: "sub" }],
    ]);
  });

  it("the fill shortcut asks the top frame first, then the frame it names", async () => {
    const calls: unknown[][] = [];
    let first: unknown = { handled: false, delegate: "focused" };
    vi.spyOn(fakeBrowser.tabs, "sendMessage").mockImplementation((async (...args: unknown[]) => {
      calls.push(args);
      return calls.length === 1 ? first : undefined;
    }) as never);
    await engine.commandFill(1);
    expect(calls).toEqual([
      [1, { type: "tab.fill" }, { frameId: 0 }],
      [1, { type: "tab.fill", frames: "focused" }],
    ]);
    calls.length = 0;
    first = { handled: true };
    await engine.commandFill(1);
    expect(calls).toHaveLength(1);
    calls.length = 0;
    await engine.commandFill(1, 5);
    expect(calls).toEqual([[1, { type: "tab.fill" }, { frameId: 5 }]]);
  });
});
