// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
// What the content script treats as a sign-in (save detection) and how it fills: real submits
// only (not reveal toggles, "Forgot password?" or social buttons), fetch sign-ins that remove
// the form, two-step sign-ins, revealed passwords, shadow DOM, sign-up / change forms, and the
// save bar waiting for the sign-in to look successful.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ContentController, type ContentTransport } from "../src/content/main.ts";
import { InlineMenu, SaveBar, type SaveBarView } from "../src/content/ui.ts";
import type {
  ContentMatches,
  ContentRequest,
  PendingSaveView,
  Response,
} from "../src/lib/messages.ts";
import { loadPage } from "./helpers.ts";

type Reply = unknown | ((req: ContentRequest) => unknown);

function harness(replies: Partial<Record<ContentRequest["type"], Reply>> = {}) {
  const sent: ContentRequest[] = [];
  const transport: ContentTransport = {
    async send<T>(req: ContentRequest): Promise<Response<T>> {
      sent.push(req);
      const r = replies[req.type];
      if (r === undefined) return { ok: false, error: "n/a" };
      return { ok: true, data: (typeof r === "function" ? r(req) : r) as T };
    },
    onMessage() {},
  };
  const c = new ContentController(transport, window);
  const of = <K extends ContentRequest["type"]>(type: K) =>
    sent.filter((r): r is Extract<ContentRequest, { type: K }> => r.type === type);
  return { c, sent, submitted: () => of("cs.submitted"), of };
}

/** happy-dom has no layout: every element gets a rect unless it is display:none. */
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

const $ = <T extends Element = HTMLInputElement>(sel: string, root: ParentNode = document) =>
  root.querySelector(sel) as T;

function type(el: HTMLInputElement, value: string): void {
  el.value = value;
  el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
}

function click(el: Element): void {
  el.dispatchEvent(new MouseEvent("click", { bubbles: true, composed: true, cancelable: true }));
}

function trusted<T extends Event>(e: T): T {
  Object.defineProperty(e, "isTrusted", { value: true });
  return e;
}

/** Keeps happy-dom from navigating when a test submits a form. */
function noNavigation(): void {
  document.addEventListener("submit", (e) => e.preventDefault());
}

const tick = (ms = 0) => new Promise((r) => setTimeout(r, ms));

let controllers: ContentController[] = [];
function started(h: ReturnType<typeof harness>) {
  h.c.start();
  controllers.push(h.c);
  return h;
}

beforeEach(() => {
  stubLayout();
  document.documentElement.innerHTML = "<head></head><body></body>";
});

afterEach(() => {
  for (const c of controllers) c.stop();
  controllers = [];
  vi.restoreAllMocks();
});

describe("what counts as a submit", () => {
  it("ignores reveal toggles, 'Forgot password?', social and sign-up buttons; 'Log in' captures once", async () => {
    loadPage("reveal-toggle.html");
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("#pw"), "hun");
    for (const id of ["#eye", "#forgot", "#google", "#signup"]) click($(id));
    await tick();
    expect(h.submitted()).toEqual([]);
    type($("#pw"), "hunter22");
    click($("#go"));
    click($("#go"));
    await tick();
    expect(h.submitted()).toEqual([
      { type: "cs.submitted", username: "ada@example.com", password: "hunter22", kind: "login" },
    ]);
  });

  it("captures Enter in a login field, but not while an IME is composing", () => {
    loadPage("classic-login.html");
    const h = started(harness());
    type($("#login_field"), "octocat");
    type($("#password"), "pw-123456");
    $("#password").dispatchEvent(
      new KeyboardEvent("keydown", { key: "Enter", bubbles: true, isComposing: true }),
    );
    expect(h.submitted()).toHaveLength(0);
    $("#password").dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
    expect(h.submitted()).toMatchObject([{ username: "octocat", password: "pw-123456" }]);
  });

  it("ignores a form submit triggered by a social sign-in button", () => {
    loadPage("classic-login.html");
    const form = $<HTMLFormElement>("#login");
    form.insertAdjacentHTML(
      "beforeend",
      '<button id="gh" type="submit">Sign in with GitHub</button>',
    );
    noNavigation();
    const h = started(harness());
    type($("#login_field"), "octocat");
    type($("#password"), "pw-123456");
    form.dispatchEvent(
      new SubmitEvent("submit", { bubbles: true, cancelable: true, submitter: $("#gh") }),
    );
    expect(h.submitted()).toHaveLength(0);
    form.dispatchEvent(
      new SubmitEvent("submit", { bubbles: true, cancelable: true, submitter: $("[name=commit]") }),
    );
    expect(h.submitted()).toHaveLength(1);
  });

  it("still captures a password the user revealed (type=text)", () => {
    loadPage("reveal-toggle.html");
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("#pw"), "visible-pw-1");
    $("#pw").type = "text";
    h.c.scan();
    click($("#go"));
    expect(h.submitted()).toMatchObject([{ password: "visible-pw-1" }]);
  });
});

describe("fetch sign-ins and page unloads", () => {
  const spa = () => {
    document.body.innerHTML = `<div id="app"><nav><button id="menu">Menu</button></nav>
      <div class="panel">
        <div class="f"><input name="email" autocomplete="username"></div>
        <div class="f"><input type="password" name="pw"></div>
        <div class="actions"><span role="button" id="go">➜</span><a id="forgot" href="/forgot">Forgot password?</a></div>
      </div></div>`;
  };

  it("captures once when the password field disappears after an ambiguous click", () => {
    spa();
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("[name=pw]"), "fetch-pw-1");
    click($("#go"));
    expect(h.submitted()).toHaveLength(0);
    $("#app").remove();
    h.c.scan();
    window.dispatchEvent(new Event("pagehide"));
    expect(h.submitted()).toEqual([
      { type: "cs.submitted", username: "ada@example.com", password: "fetch-pw-1", kind: "login" },
    ]);
  });

  it("uses the typed value when the page clears the field before removing it", () => {
    spa();
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("[name=pw]"), "fetch-pw-2");
    click($("#go"));
    $<HTMLInputElement>("[name=pw]").value = "";
    $(".panel").remove();
    h.c.scan();
    expect(h.submitted()).toMatchObject([{ password: "fetch-pw-2" }]);
  });

  it("does not capture when the form vanishes without a click, after Escape, or after clicks elsewhere", () => {
    spa();
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("[name=pw]"), "typed-pw-3");
    click($("#menu")); // outside the login's own area
    $(".panel").style.display = "none";
    h.c.scan();
    expect(h.submitted()).toHaveLength(0);
    $(".panel").style.display = "";
    h.c.scan();
    click($("#go"));
    document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
    $(".panel").remove();
    h.c.scan();
    expect(h.submitted()).toHaveLength(0);
  });

  it("captures on pagehide only after a click that may have submitted", () => {
    spa();
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("[name=pw]"), "typed-pw-4");
    window.dispatchEvent(new Event("pagehide"));
    expect(h.submitted()).toHaveLength(0);
    click($("#forgot"));
    window.dispatchEvent(new Event("pagehide"));
    expect(h.submitted()).toHaveLength(0);
  });

  it("captures on pagehide after an ambiguous click (JavaScript navigation)", () => {
    spa();
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("[name=pw]"), "typed-pw-5");
    click($("#go"));
    window.dispatchEvent(new Event("pagehide"));
    expect(h.submitted()).toMatchObject([{ password: "typed-pw-5" }]);
  });

  it("a page that swaps in a new input on reveal is not a submit; the new input is the password", () => {
    loadPage("reveal-toggle.html");
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("#pw"), "half");
    // An icon button elsewhere in the form (ambiguous), then the page re-renders the field.
    $("#login").insertAdjacentHTML("beforeend", '<span role="button" id="odd">★</span>');
    click($("#odd"));
    const twin = document.createElement("input");
    twin.type = "text";
    twin.name = "password";
    twin.value = "half";
    $("#pw").replaceWith(twin);
    h.c.scan();
    expect(h.submitted()).toHaveLength(0);
    h.c.scan();
    expect(h.c.state.logins[0]?.password).toBe(twin);
  });
});

describe("two-step sign-ins", () => {
  it("remembers step one's username and sends it with the password step (same page)", () => {
    loadPage("username-first.html");
    const h = started(harness());
    type($("[name=identifier]"), "ada@example.com");
    click($("button"));
    expect(h.of("cs.stepUsername")).toEqual([
      { type: "cs.stepUsername", username: "ada@example.com" },
    ]);
    document.body.innerHTML = `<form><input type="password" name="Passwd"><button type="button">Next</button></form>`;
    h.c.scan();
    type($("[name=Passwd]"), "step-two-pw");
    click($("button"));
    expect(h.submitted()).toMatchObject([{ username: "ada@example.com", password: "step-two-pw" }]);
  });

  it("uses the username a password page prints next to the field", () => {
    loadPage("password-step.html");
    noNavigation();
    const h = started(harness());
    type($("[name=passwd]"), "ms-pw-1");
    click($("form button"));
    expect(h.submitted()).toMatchObject([{ username: "ada@example.com", password: "ms-pw-1" }]);
  });

  it("leaves the username empty when the page shows none (the background fills in step one)", () => {
    document.body.innerHTML = `<form><input type="password" name="pw"><button type="button">Sign in</button></form>`;
    const h = started(harness());
    type($("[name=pw]"), "pw-only-1");
    click($("button"));
    expect(h.submitted()).toMatchObject([{ username: "", password: "pw-only-1" }]);
  });
});

describe("shadow DOM", () => {
  function shadowLogin(): ShadowRoot {
    const host = document.createElement("x-login");
    document.body.append(host);
    const root = host.attachShadow({ mode: "open" });
    root.innerHTML = `<form id="f"><input name="user" autocomplete="username">
      <input type="password" name="pw"><button type="button" id="go">Sign in</button></form>`;
    return root;
  }

  it("captures a click on a sign-in button inside an open shadow root", () => {
    const root = shadowLogin();
    const h = started(harness());
    type($("[name=user]", root), "ada");
    type($("[name=pw]", root), "shadow-pw-1");
    click($("#go", root));
    expect(h.submitted()).toMatchObject([{ username: "ada", password: "shadow-pw-1" }]);
  });

  it("captures a submit event inside a shadow root (it does not reach the document)", () => {
    const root = shadowLogin();
    root.addEventListener("submit", (e) => e.preventDefault());
    const h = started(harness());
    type($("[name=user]", root), "ada");
    type($("[name=pw]", root), "shadow-pw-2");
    $("#f", root).dispatchEvent(new SubmitEvent("submit", { bubbles: true, cancelable: true }));
    expect(h.submitted()).toMatchObject([{ password: "shadow-pw-2" }]);
  });

  it("notices a login form rendered into a shadow root later", async () => {
    const h = started(harness());
    expect(h.c.state.logins).toEqual([]);
    const root = shadowLogin();
    await vi.waitFor(() => expect(h.c.state.logins).toHaveLength(1), { timeout: 2000 });
    // Changes inside the (now observed) shadow root are seen too.
    $("#f", root).insertAdjacentHTML(
      "beforeend",
      '<input type="password" name="confirm" autocomplete="new-password">',
    );
    await vi.waitFor(() => expect(h.c.state.logins[0]?.newPasswords).toHaveLength(2), {
      timeout: 2000,
    });
  });
});

describe("sign-up and change-password forms", () => {
  it("saves the new password of a change form, and nothing when the confirmation differs", () => {
    loadPage("change-password.html");
    noNavigation();
    const h = started(harness());
    type($("[name=old_password]"), "old-pw-1");
    type($("[name=new_password]"), "new-pw-2");
    type($("[name=confirm_password]"), "new-pw-X");
    click($("button"));
    expect(h.submitted()).toHaveLength(0);
    type($("[name=confirm_password]"), "new-pw-2");
    click($("button"));
    expect(h.submitted()).toEqual([
      {
        type: "cs.submitted",
        username: "octocat",
        password: "old-pw-1",
        newPassword: "new-pw-2",
        kind: "change",
      },
    ]);
  });

  it("does not capture a change form with only the current password typed", () => {
    loadPage("change-password.html");
    noNavigation();
    const h = started(harness());
    type($("[name=old_password]"), "old-pw-1");
    click($("button"));
    expect(h.submitted()).toHaveLength(0);
  });

  it("captures a sign-up with its new password", () => {
    loadPage("signup.html");
    noNavigation();
    const h = started(harness());
    type($("[name=email]"), "ada@example.com");
    type($("[name=password]"), "brand-new-1");
    type($("[name=password_confirmation]"), "brand-new-1");
    click($("button"));
    expect(h.submitted()).toEqual([
      {
        type: "cs.submitted",
        username: "ada@example.com",
        password: "",
        newPassword: "brand-new-1",
        kind: "signup",
      },
    ]);
  });
});

describe("the save bar waits for a successful sign-in", () => {
  const view: PendingSaveView = {
    mode: "save",
    title: "example.com",
    username: "ada@example.com",
    host: "example.com",
    kind: "login",
    crossSite: false,
  };

  function spaLogin() {
    document.body.innerHTML = `<div id="app"><div class="panel">
      <input name="email" autocomplete="username"><input type="password" name="pw">
      <div role="button" id="go">Log in</div></div></div>`;
  }

  it("shows the bar once the form goes away, not while it is still there", async () => {
    spaLogin();
    const shown: SaveBarView[] = [];
    vi.spyOn(SaveBar.prototype, "show").mockImplementation((v) => void shown.push(v));
    const h = started(harness({ "cs.submitted": { show: true }, "cs.pendingSave": view }));
    type($("[name=email]"), "ada@example.com");
    type($("[name=pw]"), "spa-pw-1");
    click($("#go"));
    await tick(900);
    expect(shown).toHaveLength(0);
    $(".panel").remove();
    await vi.waitFor(() => expect(shown).toHaveLength(1), { timeout: 2000 });
    expect(shown[0]).toMatchObject({ mode: "save", host: "example.com", crossSite: false });
    expect(h.of("cs.pendingSave").length).toBeGreaterThan(0);
  });

  it("does not show it when the page re-renders the sign-in form (a failed attempt)", async () => {
    spaLogin();
    const shown: SaveBarView[] = [];
    vi.spyOn(SaveBar.prototype, "show").mockImplementation((v) => void shown.push(v));
    started(harness({ "cs.submitted": { show: true }, "cs.pendingSave": view }));
    type($("[name=email]"), "ada@example.com");
    type($("[name=pw]"), "wrong-pw-1");
    click($("#go"));
    $("#app").innerHTML = `<div class="panel"><p>Wrong password</p>
      <input name="email" autocomplete="username"><input type="password" name="pw">
      <div role="button" id="go">Log in</div></div>`;
    await tick(1300);
    expect(shown).toHaveLength(0);
  });

  it("forgets a failed attempt once the success wait runs out with the form still there", async () => {
    vi.useFakeTimers();
    try {
      spaLogin();
      const shown: SaveBarView[] = [];
      vi.spyOn(SaveBar.prototype, "show").mockImplementation((v) => void shown.push(v));
      let submitted = false;
      const h = started(
        harness({
          "cs.submitted": () => {
            submitted = true;
            return { show: true };
          },
          "cs.pendingSave": () => (submitted ? view : null),
        }),
      );
      type($("[name=email]"), "ada@example.com");
      type($("[name=pw]"), "wrong-pw-2");
      click($("#go"));
      await vi.advanceTimersByTimeAsync(5000);
      expect(h.of("cs.saveAction")).toHaveLength(0);
      await vi.advanceTimersByTimeAsync(6000);
      expect(shown).toHaveLength(0);
      expect(h.of("cs.saveAction")).toEqual([{ type: "cs.saveAction", action: "dismiss" }]);
    } finally {
      vi.useRealTimers();
    }
  });

  it("on a new page: no bar if the same site shows its sign-in form again, and it is forgotten", async () => {
    loadPage("classic-login.html");
    const shown: SaveBarView[] = [];
    vi.spyOn(SaveBar.prototype, "show").mockImplementation((v) => void shown.push(v));
    const h = started(harness({ "cs.pendingSave": view }));
    await tick(1000);
    expect(shown).toHaveLength(0);
    expect(h.of("cs.saveAction")).toEqual([{ type: "cs.saveAction", action: "dismiss" }]);
  });

  it("on a new page without a sign-in form, or on another site after a redirect, the bar shows", async () => {
    document.body.innerHTML = "<main>Welcome back</main>";
    const shown: SaveBarView[] = [];
    vi.spyOn(SaveBar.prototype, "show").mockImplementation((v) => void shown.push(v));
    started(harness({ "cs.pendingSave": view }));
    await vi.waitFor(() => expect(shown).toHaveLength(1), { timeout: 2000 });

    loadPage("classic-login.html");
    started(
      harness({
        "cs.pendingSave": { ...view, host: "login.microsoftonline.com", crossSite: true },
      }),
    );
    await vi.waitFor(() => expect(shown).toHaveLength(2), { timeout: 2000 });
    expect(shown[1]).toMatchObject({ host: "login.microsoftonline.com", crossSite: true });
  });

  it("a locked vault gets the bar in 'locked' mode", async () => {
    document.body.innerHTML = "<main>Inbox</main>";
    const shown: SaveBarView[] = [];
    vi.spyOn(SaveBar.prototype, "show").mockImplementation((v) => void shown.push(v));
    started(harness({ "cs.pendingSave": { ...view, mode: "locked" } }));
    await vi.waitFor(() => expect(shown[0]?.mode).toBe("locked"), { timeout: 2000 });
  });
});

describe("filling", () => {
  const matches: ContentMatches = {
    unlocked: true,
    allowed: true,
    inlineMenu: true,
    risk: "none",
    unicodeHost: null,
    lookalikeOf: null,
    insecure: false,
    logins: [
      {
        vaultId: "v",
        recordId: "r",
        title: "example.com",
        username: "ada",
        kind: "exactHost",
        autofill: true,
        insecure: false,
        hasTotp: false,
      },
    ],
    suggestions: [],
    cards: [],
    identities: [],
  };
  const filled = (req: ContentRequest) =>
    req.type === "cs.fill" && req.fieldsVisible
      ? { filled: true, kind: "login", values: { username: "ada", password: "pw-FILLED" } }
      : { filled: false, reason: "invisible_field", overridable: false };

  it("fills the password step and leaves a hidden username field alone", async () => {
    document.body.innerHTML = `<form><input type="text" name="u" autocomplete="username" style="display:none">
      <input type="password" name="pw"></form>`;
    const h = harness({ "cs.fill": filled });
    h.c.scan();
    const form = h.c.state.logins[0];
    if (!form) throw new Error("no form");
    expect(await h.c.fillLoginItem(null, form, "v", "r")).toBe(true);
    expect(h.of("cs.fill")).toMatchObject([{ fieldsVisible: true }]);
    expect($("[name=pw]").value).toBe("pw-FILLED");
    expect($("[name=u]").value).toBe("");
  });

  it("does not reopen the inline menu from the focus events of its own fill", async () => {
    loadPage("classic-login.html");
    const menuShows = vi.spyOn(InlineMenu.prototype, "show").mockImplementation(() => undefined);
    const h = started(harness({ "cs.fill": filled, "cs.matches": matches }));
    const pw = $("#password");
    const form = h.c.state.logins[0];
    if (!form) throw new Error("no form");
    expect(await h.c.fillLoginItem(pw, form, "v", "r")).toBe(true);
    window.dispatchEvent(trusted(new MouseEvent("pointerdown")));
    pw.dispatchEvent(trusted(new FocusEvent("focusin", { bubbles: true })));
    await tick(20);
    expect(menuShows).not.toHaveBeenCalled();
    await tick(650);
    window.dispatchEvent(trusted(new MouseEvent("pointerdown")));
    pw.dispatchEvent(trusted(new FocusEvent("focusin", { bubbles: true })));
    await vi.waitFor(() => expect(menuShows).toHaveBeenCalledTimes(1));
  });

  it("fills a login form inside a shadow root from the popup", async () => {
    const host = document.createElement("x-login");
    document.body.append(host);
    const root = host.attachShadow({ mode: "open" });
    root.innerHTML = `<input name="user" autocomplete="username"><input type="password" name="pw">`;
    const h = harness({ "cs.fill": filled });
    expect(await h.c.onTabMessage({ type: "tab.fill", vaultId: "v", recordId: "r" })).toEqual({
      handled: true,
    });
    expect($("[name=user]", root).value).toBe("ada");
    expect($("[name=pw]", root).value).toBe("pw-FILLED");
  });

  it("tells the background when the top frame has nothing to fill", async () => {
    document.body.innerHTML = "<p>No form here</p>";
    const h = harness({ "cs.matches": matches });
    expect(await h.c.onTabMessage({ type: "tab.fill", vaultId: "v", recordId: "r" })).toEqual({
      handled: false,
    });
    expect(await h.c.onTabMessage({ type: "tab.fill" })).toEqual({
      handled: false,
      delegate: "sub",
    });
    // The second round is for subframes only.
    loadPage("classic-login.html");
    expect(await h.c.onTabMessage({ type: "tab.fill", frames: "sub" })).toEqual({ handled: false });
  });
});
