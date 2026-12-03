// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { detectLoginForms } from "../src/content/form-detect.ts";
import { ContentController, type ContentTransport } from "../src/content/main.ts";
import { hostIsVisible, isGenuineClick } from "../src/content/ui.ts";
import { checkVisible } from "../src/content/visibility.ts";
import { decideFill, type FillContext } from "../src/lib/fill-policy.ts";
import type { ContentRequest, Response } from "../src/lib/messages.ts";
import { loadPage } from "./helpers.ts";

/** happy-dom has no layout: give elements a rect (overridable with data-rect="l,t,w,h"). */
function stubLayout() {
  vi.spyOn(Element.prototype, "getBoundingClientRect").mockImplementation(function (this: Element) {
    const [l, tp, w, hh] = (this.getAttribute("data-rect") ?? "10,10,200,30")
      .split(",")
      .map(Number);
    return {
      x: l,
      y: tp,
      left: l,
      top: tp,
      width: w,
      height: hh,
      right: (l ?? 0) + (w ?? 0),
      bottom: (tp ?? 0) + (hh ?? 0),
      toJSON() {},
    } as DOMRect;
  });
}

const base: FillContext = {
  kind: "login",
  unlocked: true,
  frameUrl: "https://github.com/login",
  topUrl: "https://github.com/login",
  frameId: 0,
  match: { kind: "exactHost", autofill: true, insecure: false },
  assessment: { risk: "none" },
  fieldsVisible: true,
};

describe("decideFill (refusal cases)", () => {
  it("allows a visible, matching, top-frame https fill", () => {
    expect(decideFill(base)).toEqual({ ok: true });
  });

  it("refuses when locked", () => {
    expect(decideFill({ ...base, unlocked: false })).toMatchObject({ ok: false, reason: "locked" });
  });

  it("refuses invisible fields (not overridable)", () => {
    expect(decideFill({ ...base, fieldsVisible: false })).toEqual({
      ok: false,
      reason: "invisible_field",
      overridable: false,
    });
  });

  it("refuses cross-origin iframes, allows same-host iframes", () => {
    const iframe = { ...base, frameId: 7, frameUrl: "https://evil.example/login" };
    expect(decideFill(iframe)).toMatchObject({
      ok: false,
      reason: "cross_origin_iframe",
      overridable: false,
    });
    // Same eTLD+1 but a different host is still cross-origin for this rule.
    expect(decideFill({ ...base, frameId: 3, frameUrl: "https://auth.github.com/" })).toMatchObject(
      {
        reason: "cross_origin_iframe",
      },
    );
    expect(decideFill({ ...base, frameId: 3, frameUrl: "https://github.com/embedded" })).toEqual({
      ok: true,
    });
    expect(decideFill({ ...base, frameId: 3, topUrl: undefined })).toMatchObject({
      reason: "cross_origin_iframe",
    });
  });

  it("refuses when the page's eTLD+1 does not match the item", () => {
    expect(decideFill({ ...base, match: null })).toMatchObject({
      ok: false,
      reason: "site_mismatch",
    });
  });

  it("refuses unconfirmed suggestions", () => {
    const d = decideFill({
      ...base,
      match: { kind: "suggestion", autofill: false, insecure: false },
    });
    expect(d).toMatchObject({ ok: false, reason: "suggestion_unconfirmed", overridable: false });
  });

  it("asks before filling on http, fills after confirmation", () => {
    const http = {
      ...base,
      frameUrl: "http://github.com/login",
      topUrl: "http://github.com/login",
    };
    expect(decideFill(http)).toEqual({ ok: false, reason: "insecure_http", overridable: true });
    expect(decideFill({ ...http, confirmInsecure: true })).toEqual({ ok: true });
  });

  it("asks before filling on a homograph host", () => {
    const d = decideFill({ ...base, assessment: { risk: "homograph" } });
    expect(d).toEqual({ ok: false, reason: "homograph", overridable: true });
    expect(
      decideFill({ ...base, assessment: { risk: "homograph" }, confirmHomograph: true }),
    ).toEqual({ ok: true });
  });

  it("refuses non-web frames", () => {
    expect(decideFill({ ...base, frameUrl: "file:///tmp/x.html" })).toMatchObject({
      reason: "not_http",
    });
    expect(decideFill({ ...base, frameUrl: "data:text/html,hi" })).toMatchObject({
      reason: "not_http",
    });
  });

  it("cards and identities need an associated or confirmed site and keep the frame and http rules", () => {
    const card = { ...base, kind: "card" as const, match: null, siteAssociated: true };
    expect(decideFill(card)).toEqual({ ok: true });
    for (const kind of ["card", "identity"] as const) {
      const fresh = { ...base, kind, match: null };
      expect(decideFill(fresh)).toEqual({
        ok: false,
        reason: "site_unconfirmed",
        overridable: true,
      });
      expect(decideFill({ ...fresh, confirmSite: true })).toEqual({ ok: true });
    }
    // Same host but another scheme or port: logins allow it, cards do not.
    const sub = { frameId: 2, topUrl: "https://shop.test/", frameUrl: "https://shop.test:8443/" };
    expect(decideFill({ ...card, ...sub })).toMatchObject({ reason: "cross_origin_iframe" });
    expect(
      decideFill({
        ...card,
        frameId: 2,
        topUrl: "https://shop.test/",
        frameUrl: "https://shop.test/pay",
      }),
    ).toEqual({ ok: true });
    expect(decideFill({ ...card, frameId: 2, frameUrl: "https://js.stripe.com/v3" })).toMatchObject(
      {
        reason: "cross_origin_iframe",
      },
    );
    expect(
      decideFill({ ...card, frameUrl: "http://shop.test/", topUrl: "http://shop.test/" }),
    ).toMatchObject({
      reason: "insecure_http",
    });
  });
});

describe("visibility / anti-clickjacking", () => {
  beforeEach(stubLayout);
  afterEach(() => vi.restoreAllMocks());

  const field = (html: string) => {
    document.body.innerHTML = html;
    return document.getElementById("f") as HTMLInputElement;
  };

  it("accepts a normal field", () => {
    expect(checkVisible(field('<input id="f">'))).toEqual({ visible: true });
  });

  it.each([
    ['<input id="f" style="opacity:0">', "opacity"],
    ['<div style="opacity:0.1"><input id="f"></div>', "opacity"],
    ['<input id="f" style="display:none">', "display"],
    ['<div style="display:none"><input id="f"></div>', "display"],
    ['<input id="f" style="visibility:hidden">', "visibility"],
    ['<input id="f" data-rect="10,10,1,1">', "size"],
    ['<input id="f" data-rect="-9999,10,200,30">', "offscreen"],
    ['<input id="f" style="position:absolute;clip:rect(0px, 0px, 0px, 0px)">', "clipped"],
    ['<input id="f" style="clip-path:inset(50%)">', "clipped"],
  ])("refuses %s (%s)", (html, reason) => {
    expect(checkVisible(field(html))).toEqual({ visible: false, reason });
  });

  it("refuses a field covered by another element", () => {
    const f = field('<input id="f"><div id="cover"></div>');
    const cover = document.getElementById("cover") as HTMLElement;
    (document as unknown as { elementFromPoint: unknown }).elementFromPoint = () => cover;
    expect(checkVisible(f)).toEqual({ visible: false, reason: "covered" });
    (document as unknown as { elementFromPoint: unknown }).elementFromPoint = () => f;
    expect(checkVisible(f)).toEqual({ visible: true });
  });

  it("ignores untrusted or hidden-host clicks on the inline menu", () => {
    const host = document.createElement("div");
    document.body.append(host);
    (document as unknown as { elementFromPoint: unknown }).elementFromPoint = () => host;
    expect(isGenuineClick(new MouseEvent("click"), host)).toBe(false); // isTrusted false
    host.style.opacity = "0.05";
    expect(hostIsVisible(host)).toBe(false);
    host.style.opacity = "1";
    expect(hostIsVisible(host)).toBe(true);
  });
});

describe("content script refuses hidden password harvesting", () => {
  beforeEach(stubLayout);
  afterEach(() => vi.restoreAllMocks());

  it("reports fieldsVisible=false for an invisible password field and does not fill", async () => {
    loadPage("hidden-password-harvest.html");
    const sent: ContentRequest[] = [];
    const transport: ContentTransport = {
      async send<T>(req: ContentRequest): Promise<Response<T>> {
        sent.push(req);
        if (req.type === "cs.fill")
          return {
            ok: true,
            data: (req.fieldsVisible
              ? { filled: true, kind: "login", values: { username: "u", password: "SECRET" } }
              : { filled: false, reason: "invisible_field", overridable: false }) as T,
          };
        return { ok: false, error: "n/a" };
      },
      onMessage() {},
    };
    const c = new ContentController(transport, window);
    c.scan();
    const [form] = detectLoginForms(document);
    expect(form?.password).not.toBeNull();
    const ok = await c.fillLoginItem(null, form as NonNullable<typeof form>, "v", "r");
    expect(ok).toBe(false);
    const fill = sent.find((r) => r.type === "cs.fill");
    expect(fill).toMatchObject({ fieldsVisible: false });
    expect((document.querySelector('[name="pw"]') as HTMLInputElement).value).toBe("");
  });
});
