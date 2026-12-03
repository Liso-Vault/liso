// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
import { describe, expect, it } from "vitest";
import { fillLogin, fillSlotted } from "../src/content/fill.ts";
import {
  classifyField,
  detectLoginForms,
  detectSlottedFields,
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
