// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
import { describe, expect, it } from "vitest";
import { fillLogin, fillSlotted, setValue } from "../src/content/fill.ts";
import {
  type ControlRole,
  classifyControl,
  classifyField,
  detectLoginForms,
  detectSlottedFields,
  isPasswordField,
  type LoginFormKind,
  stepUsername,
} from "../src/content/form-detect.ts";
import { loadPage } from "./helpers.ts";

const name = (el: Element | null | undefined) => (el as HTMLInputElement | null)?.name ?? null;

describe("login form detection (fixture pages)", () => {
  it("classic username + password form with a search box in the header", () => {
    const [f, ...rest] = detectLoginForms(loadPage("classic-login.html"));
    expect(rest).toHaveLength(0);
    expect(f?.kind).toBe("login");
    expect(name(f?.username)).toBe("login");
    expect(name(f?.password)).toBe("password");
  });

  it("email + password without autocomplete hints; skips the city and search fields", () => {
    const forms = detectLoginForms(loadPage("email-login-no-autocomplete.html"));
    expect(forms).toHaveLength(1);
    expect(name(forms[0]?.username)).toBe("user[email]");
    expect(name(forms[0]?.password)).toBe("user[password]");
  });

  it("username-first step (identifier, then password on the next page)", () => {
    const [f] = detectLoginForms(loadPage("username-first.html"));
    expect(f?.kind).toBe("username");
    expect(name(f?.username)).toBe("identifier");
    expect(f?.password).toBeNull();
  });

  it("sign-up form: new password + confirmation, no current password", () => {
    const [f] = detectLoginForms(loadPage("signup.html"));
    expect(f?.kind).toBe("signup");
    expect(f?.password).toBeNull();
    expect(f?.newPasswords.map(name)).toEqual(["password", "password_confirmation"]);
    expect(name(f?.username)).toBe("email");
  });

  it("change-password form: current + new + confirm", () => {
    const [f] = detectLoginForms(loadPage("change-password.html"));
    expect(f?.kind).toBe("change");
    expect(name(f?.password)).toBe("old_password");
    expect(f?.newPasswords.map(name)).toEqual(["new_password", "confirm_password"]);
  });

  it("form-less single-page-app login", () => {
    const [f] = detectLoginForms(loadPage("spa-formless.html"));
    expect(f?.form).toBeNull();
    expect(name(f?.username)).toBe("session[username_or_email]");
    expect(name(f?.password)).toBe("session[password]");
  });

  it("finds nothing on a newsletter / search page", () => {
    const doc = loadPage("newsletter-only.html");
    expect(detectLoginForms(doc)).toEqual([]);
    expect(detectSlottedFields(doc)).toEqual({ cards: [], identity: [] });
  });

  it("fills username and password with input/change events", () => {
    const [f] = detectLoginForms(loadPage("classic-login.html"));
    const seen: string[] = [];
    f?.password?.addEventListener("input", () => seen.push("input"));
    f?.password?.addEventListener("change", () => seen.push("change"));
    const done = f ? fillLogin(f, { username: "octocat", password: "s3cret" }) : [];
    expect(done).toEqual(["username", "password"]);
    expect(f?.username?.value).toBe("octocat");
    expect(f?.password?.value).toBe("s3cret");
    expect(seen).toEqual(["input", "change"]);
  });
});

describe("card and identity detection", () => {
  it("detects a checkout card form and fills selects", () => {
    const { cards, identity } = detectSlottedFields(loadPage("checkout-card.html"));
    expect(cards.map((f) => f.slot)).toEqual([
      "ccName",
      "ccNumber",
      "ccExpMonth",
      "ccExpYear",
      "ccCsc",
    ]);
    expect(identity).toEqual([]);
    fillSlotted(cards, {
      ccName: "Ada Lovelace",
      ccNumber: "4242424242424242",
      ccExpMonth: "07",
      ccExpYear: "2028",
      ccCsc: "123",
    });
    const sel = (n: string) => (document.querySelector(`[name="${n}"]`) as HTMLSelectElement).value;
    expect(sel("exp-month")).toBe("07");
    expect(sel("exp-year")).toBe("2028");
    expect((document.querySelector('[name="cardnumber"]') as HTMLInputElement).value).toBe(
      "4242424242424242",
    );
  });

  it("detects an address form (and not the footer newsletter box)", () => {
    const { identity } = detectSlottedFields(loadPage("address-form.html"));
    expect(identity.map((f) => f.slot)).toEqual([
      "givenName",
      "familyName",
      "street1",
      "city",
      "zip",
      "tel",
      "email",
      "email",
    ]);
  });

  it("never classifies login, password or one-time-code fields", () => {
    document.body.innerHTML = `
      <input id="a" autocomplete="username" name="email">
      <input id="b" type="password" name="cc-number">
      <input id="c" autocomplete="one-time-code" name="code">`;
    for (const id of ["a", "b", "c"])
      expect(classifyField(document.getElementById(id) as HTMLInputElement)).toBeNull();
  });

  it("classifies autocomplete=cc-csc even when named security_code", () => {
    document.body.innerHTML = `<input id="csc" autocomplete="cc-csc" name="security_code">`;
    expect(classifyField(document.getElementById("csc") as HTMLInputElement)).toBe("ccCsc");
  });
});

describe("revealed and masked password fields", () => {
  it("keeps a password field after a 'show password' toggle makes it type=text", () => {
    loadPage("reveal-toggle.html");
    const pw = document.getElementById("pw") as HTMLInputElement;
    expect(detectLoginForms(document)[0]?.password).toBe(pw);
    pw.type = "text";
    expect(isPasswordField(pw)).toBe(true);
    const [f, ...rest] = detectLoginForms(document);
    expect(rest).toHaveLength(0);
    expect(f?.kind).toBe("login");
    expect(f?.password).toBe(pw);
    expect(name(f?.username)).toBe("email");
  });

  it("does not keep it once the page turns the field into a username field", () => {
    loadPage("reveal-toggle.html");
    const pw = document.getElementById("pw") as HTMLInputElement;
    expect(isPasswordField(pw)).toBe(true);
    pw.type = "text";
    pw.setAttribute("autocomplete", "username");
    expect(isPasswordField(pw)).toBe(false);
  });

  it("treats a text input never seen as a password as a text input", () => {
    document.body.innerHTML = `<form><input type="text" name="password_hint" id="h"></form>`;
    expect(isPasswordField(document.getElementById("h") as HTMLInputElement)).toBe(false);
  });
});

describe("shadow DOM", () => {
  /** A web component with an open shadow root holding `html`. */
  function component(html: string, parent: Element = document.body): ShadowRoot {
    const host = document.createElement("x-login");
    parent.append(host);
    const root = host.attachShadow({ mode: "open" });
    root.innerHTML = html;
    return root;
  }

  it("finds a login form inside an open shadow root", () => {
    document.body.innerHTML = "<header><input type=search name=q></header>";
    const root = component(`<form id="f">
        <input type="email" name="email" autocomplete="username">
        <input type="password" name="pw">
        <button>Sign in</button></form>`);
    const [f, ...rest] = detectLoginForms(document);
    expect(rest).toHaveLength(0);
    expect(f?.form).toBe(root.getElementById("f"));
    expect(name(f?.username)).toBe("email");
    expect(name(f?.password)).toBe("pw");
  });

  it("groups fields that each live in their own component inside a light-DOM form", () => {
    document.body.innerHTML = `<form id="outer"><div id="u"></div><div id="p"></div><button>Log in</button></form>`;
    const outer = document.getElementById("outer") as HTMLFormElement;
    component(
      `<input type="text" name="user" autocomplete="username">`,
      document.getElementById("u") as Element,
    );
    component(`<input type="password" name="pass">`, document.getElementById("p") as Element);
    const [f, ...rest] = detectLoginForms(document);
    expect(rest).toHaveLength(0);
    expect(f?.form).toBe(outer);
    expect(name(f?.username)).toBe("user");
    expect(name(f?.password)).toBe("pass");
  });

  it("finds nested shadow roots and fills them", () => {
    document.body.innerHTML = "";
    const outer = component(`<div id="slot"></div>`);
    component(
      `<input type="text" name="login" autocomplete="username"><input type="password" name="secret">`,
      outer.getElementById("slot") as Element,
    );
    const [f] = detectLoginForms(document);
    expect(f?.form).toBeNull();
    expect(name(f?.password)).toBe("secret");
    expect(f ? fillLogin(f, { username: "ada", password: "pw-1" }) : []).toEqual([
      "username",
      "password",
    ]);
    expect(f?.password?.value).toBe("pw-1");
  });
});

describe("password step of a two-step sign-in", () => {
  it("reads the username a page prints next to the password field, not a support address", () => {
    const [f] = detectLoginForms(loadPage("password-step.html"));
    expect(f?.kind).toBe("login");
    expect(f?.username).toBeNull();
    expect(f && stepUsername(f)).toBe("ada@example.com");
  });

  it("reads a hidden username input", () => {
    document.body.innerHTML = `<form>
      <input type="hidden" name="flow_token" value="AbCdEfGhIjKlMnOpQrStUvWxYz0123456789">
      <input type="hidden" name="username" autocomplete="username" value="ada">
      <input type="password" name="pw"></form>`;
    const [f] = detectLoginForms(document);
    expect(f && stepUsername(f)).toBe("ada");
  });

  it("reads a read-only email input and ignores tokens and masked addresses", () => {
    document.body.innerHTML = `<form>
      <input type="hidden" name="login_challenge" value="AbCdEfGhIjKlMnOpQrStUvWxYz0123456789">
      <span id="user-email">a***@example.com</span>
      <input type="email" name="email" readonly value="ada@example.com">
      <input type="password" name="pw"></form>`;
    const [f] = detectLoginForms(document);
    expect(f?.username).toBeNull();
    expect(f && stepUsername(f)).toBe("ada@example.com");
    (document.querySelector("[name=email]") as HTMLInputElement).remove();
    expect(f && stepUsername(f)).toBeNull();
  });
});

describe("submit controls", () => {
  const role = (html: string, kind: LoginFormKind = "login"): ControlRole => {
    document.body.innerHTML = `<form><input type="text" name="u"><div class="w"><input type="password" name="p">${html}</div></form>`;
    return classifyControl(document.getElementById("c") as Element, kind);
  };

  it.each([
    ['<button id="c" type="button">Show</button>', "toggle"],
    ['<button id="c" type="button" aria-label="Show password"><svg></svg></button>', "toggle"],
    ['<button id="c" type="button" aria-pressed="false"><svg></svg></button>', "toggle"],
    ['<button id="c" type="button"><svg></svg></button>', "toggle"],
    ['<button id="c" type="button">Passwort anzeigen</button>', "toggle"],
    ['<button id="c" type="button">Forgot password?</button>', "away"],
    ['<button id="c" type="button">Sign in with Google</button>', "away"],
    ['<button id="c" type="button">Continuar con Apple</button>', "away"],
    ['<button id="c" type="button">Create account</button>', "away"],
    ['<a id="c" href="/reset">Reset password</a>', "away"],
    ['<button id="c" type="button">Cancel</button>', "away"],
    ['<button id="c" type="button">Sign in</button>', "submit"],
    ['<div id="c" role="button">Log in</div>', "submit"],
    ['<button id="c" type="button">Next</button>', "submit"],
    ['<button id="c" type="button">Continue</button>', "submit"],
    ['<input id="c" type="submit" value="Anmelden">', "submit"],
    ['<button id="c" type="button">ログイン</button>', "submit"],
    ['<button id="c" type="button">登录</button>', "submit"],
    ['<button id="c" type="button">Iniciar sesión</button>', "submit"],
    ['<button id="c" type="button">Weiter</button>', "submit"],
    ['<button id="c" type="button">Remind me later</button>', "unknown"],
  ] as [string, ControlRole][])("login form: %s is %s", (html, expected) => {
    expect(role(html)).toBe(expected);
  });

  it("depends on the form: sign-up and change-password forms", () => {
    expect(role('<button id="c">Create account</button>', "signup")).toBe("submit");
    expect(role('<button id="c">Sign in</button>', "signup")).toBe("away");
    expect(role('<button id="c">Reset password</button>', "change")).toBe("submit");
    expect(role('<button id="c">Save</button>', "change")).toBe("submit");
    expect(role('<button id="c">Speichern</button>', "change")).toBe("submit");
  });

  it("an icon-only submit button at form level is not mistaken for a reveal toggle", () => {
    document.body.innerHTML = `<form><input type="text" name="u"><input type="password" name="p">
      <button id="c" type="submit"><svg></svg></button></form>`;
    expect(classifyControl(document.getElementById("c") as Element, "login")).toBe("unknown");
  });
});

describe("controlled inputs (React)", () => {
  it("writes through the native setter so React's value tracker sees a change", () => {
    document.body.innerHTML = `<input id="f">`;
    const el = document.getElementById("f") as HTMLInputElement;
    // React installs an own `value` property on the node; writing through it hides the change.
    const proto = Object.getPrototypeOf(el) as HTMLInputElement;
    const native =
      Object.getOwnPropertyDescriptor(Object.getPrototypeOf(proto), "value") ??
      Object.getOwnPropertyDescriptor(proto, "value");
    let tracked = "";
    Object.defineProperty(el, "value", {
      configurable: true,
      get() {
        return native?.get?.call(this) as string;
      },
      set(v: string) {
        tracked = v;
        native?.set?.call(this, v);
      },
    });
    const events: string[] = [];
    el.addEventListener("input", (e) => events.push(`${e.type}:${e.constructor.name}`));
    expect(setValue(el, "s3cret")).toBe(true);
    expect(tracked).toBe("");
    expect(el.value).toBe("s3cret");
    expect(events).toEqual(["input:InputEvent"]);
  });

  it("fills only the fields the caller allows (a hidden username field is skipped)", () => {
    document.body.innerHTML = `<form><input type="text" name="u" autocomplete="username" style="display:none">
      <input type="password" name="p"></form>`;
    const [f] = detectLoginForms(document);
    expect(name(f?.username)).toBe("u");
    const done = f
      ? fillLogin(f, { username: "ada", password: "pw" }, (el) => el.type === "password")
      : [];
    expect(done).toEqual(["password"]);
    expect(f?.username?.value).toBe("");
  });
});
