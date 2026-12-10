// SPDX-License-Identifier: AGPL-3.0-only
import { planCredentialSave } from "@liso/sync-ts";
import { describe, expect, it } from "vitest";
import {
  confirmMismatch,
  decideSave,
  effectivePassword,
  type SaveInput,
} from "../src/lib/save-decision.ts";
import { login, packs } from "./helpers.ts";

const P = packs();
const items = [login(P, "octocat", "old-pw", "https://github.com")];
const plan = (username: string, password: string, pageUrl = "https://github.com/login") =>
  planCredentialSave(items, { pageUrl, username, password }, P.domains);

const base = (over: Partial<SaveInput> = {}): SaveInput => ({
  unlocked: true,
  offerSave: true,
  neverSave: [],
  frameUrl: "https://github.com/login",
  topUrl: "https://github.com/login",
  frameId: 0,
  submitted: { username: "octocat", password: "new-pw" },
  plan: plan("octocat", "new-pw"),
  ...over,
});

describe("save / update bar decision", () => {
  it("offers an update when the password for a known username changed", () => {
    const d = decideSave(base());
    expect(d).toMatchObject({ show: true, mode: "update", title: "github.com" });
  });

  it("stays quiet when the password is unchanged", () => {
    expect(
      decideSave(
        base({
          submitted: { username: "octocat", password: "old-pw" },
          plan: plan("octocat", "old-pw"),
        }),
      ),
    ).toEqual({
      show: false,
      reason: "unchanged",
    });
  });

  it("offers to save a new username or a new site", () => {
    expect(
      decideSave(
        base({
          submitted: { username: "hubot", password: "x1y2z3" },
          plan: plan("hubot", "x1y2z3"),
        }),
      ),
    ).toEqual({
      show: true,
      mode: "save",
    });
    const other = "https://gitlab.com/users/sign_in";
    expect(
      decideSave(base({ frameUrl: other, topUrl: other, plan: plan("octocat", "new-pw", other) })),
    ).toEqual({ show: true, mode: "save" });
  });

  it("uses the new password on sign-up / change forms", () => {
    const s = { username: "octocat", password: "old-pw", newPassword: "brand-new" };
    expect(effectivePassword(s)).toBe("brand-new");
    expect(effectivePassword({ username: "a", password: "p", newPassword: "  " })).toBe("p");
  });

  it.each([
    [{ offerSave: false }, "disabled"],
    [{ frameUrl: "file:///x" }, "not_http"],
    [{ frameId: 4, frameUrl: "https://ads.example/frame" }, "cross_origin_iframe"],
    [{ submitted: { username: "octocat", password: "" } }, "no_password"],
    [{ neverSave: ["github.com"] }, "never_site"],
    [{ unlocked: false, plan: null, neverSave: ["github.com"] }, "never_site"],
    [{ unlocked: false, plan: null, offerSave: false }, "disabled"],
  ] as [Partial<SaveInput>, string][])("does not show for %o (%s)", (over, reason) => {
    expect(decideSave(base(over))).toEqual({ show: false, reason });
  });

  it("keeps a login submitted while locked (new vs update is decided after unlock)", () => {
    expect(decideSave(base({ unlocked: false, plan: null }))).toEqual({
      show: true,
      mode: "locked",
    });
    expect(
      decideSave(base({ unlocked: false, plan: null, submitted: { username: "a", password: "" } })),
    ).toEqual({ show: false, reason: "no_password" });
  });

  it("spots a sign-up / change confirmation that differs from the new password", () => {
    expect(confirmMismatch(["new-pw", "new-pw"])).toBe(false);
    expect(confirmMismatch(["new-pw", "new-pX"])).toBe(true);
    expect(confirmMismatch(["new-pw"])).toBe(false);
    expect(confirmMismatch(["new-pw", ""])).toBe(false);
    expect(confirmMismatch([])).toBe(false);
  });

  it("an unreviewed suggestion is not 'this site' for updates", () => {
    // gitlab is not equivalent to github: saving there is a new item, never an update.
    const p = plan("octocat", "new-pw", "https://gitlab.com/");
    expect(p.kind).toBe("new");
  });
});
