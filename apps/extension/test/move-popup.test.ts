// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
// The popup offers to switch this browser once the account moved to another server.
import { beforeEach, describe, expect, it } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";
import type { StatusData } from "../src/lib/messages.ts";
import { parseRequest } from "../src/lib/messages.ts";
import { DEFAULT_SETTINGS } from "../src/lib/settings.ts";
import { startPopup } from "../src/ui/popup.ts";

function status(over: Partial<StatusData>): StatusData {
  return {
    enrolled: true,
    unlocked: true,
    lisoId: "ABCDEFGHIJKLMNOP",
    serverUrl: "https://sync.example.com",
    realtime: false,
    pending: 0,
    lastSyncAt: 0,
    pairing: false,
    totpCodes: true,
    postQuantum: true,
    ...over,
  };
}

const MOVED = { toServer: "https://api.lisovault.com", cloud: true, fromDevice: "Work laptop" };
let current: StatusData;
let followResult: { ok: true; data: StatusData } | { ok: false; error: string };
const sent: string[] = [];

beforeEach(() => {
  sent.length = 0;
  (fakeBrowser.runtime as unknown as { sendMessage: unknown }).sendMessage = async (msg: {
    type: string;
  }) => {
    sent.push(msg.type);
    switch (msg.type) {
      case "settings.get":
        return { ok: true, data: DEFAULT_SETTINGS };
      case "popup.opened":
      case "status":
        return { ok: true, data: current };
      case "move.follow":
        return followResult;
      case "passkey.list":
        return { ok: true, data: { passkeys: [], passwordFresh: false } };
      case "desktop.available":
        return { ok: true, data: false };
      case "site.matches":
        return {
          ok: true,
          data: {
            host: null,
            unicodeHost: null,
            risk: "none",
            lookalikeOf: null,
            insecure: false,
            matches: [],
            suggestions: [],
          },
        };
      default:
        return { ok: false, error: "not_in_test" };
    }
  };
});

async function open(): Promise<HTMLElement> {
  const app = document.createElement("div");
  document.body.replaceChildren(app);
  await startPopup(app);
  return app;
}

const flush = () => new Promise((r) => setTimeout(r, 0));

describe("popup: account moved", () => {
  it("shows the move and switches this browser", async () => {
    current = status({ moved: MOVED });
    followResult = { ok: true, data: status({ moved: null, serverUrl: MOVED.toServer }) };
    const app = await open();
    expect(app.textContent).toContain("Your vault moved to Liso Cloud");
    expect(app.textContent).toContain("Moved from: Work laptop");
    const btn = [...app.querySelectorAll("button")].find(
      (b) => b.textContent === "Switch this browser",
    );
    expect(btn).toBeDefined();
    btn?.click();
    for (let i = 0; i < 5; i++) await flush();
    expect(sent).toContain("move.follow");
    expect(app.textContent).not.toContain("Your vault moved");
  });

  it("names a self-hosted target and offers to set up again when switching fails", async () => {
    current = status({ moved: { toServer: "https://api.lisovault.com", cloud: false } });
    followResult = { ok: false, error: "move_failed" };
    const app = await open();
    expect(app.textContent).toContain("Your vault moved to api.lisovault.com");
    const setup = [...app.querySelectorAll("button")].find((b) => b.textContent === "Set up again");
    expect(setup?.hidden).toBe(true);
    [...app.querySelectorAll("button")]
      .find((b) => b.textContent === "Switch this browser")
      ?.click();
    for (let i = 0; i < 5; i++) await flush();
    expect(app.textContent).toContain("Could not switch this browser");
    expect(setup?.hidden).toBe(false);
  });

  it("asks to unlock first while locked", async () => {
    current = status({ unlocked: false, moved: MOVED });
    const app = await open();
    expect(app.textContent).toContain("Unlock to switch this browser");
  });

  it("move.follow is a page-only request", () => {
    expect(parseRequest({ type: "move.follow" })).toEqual({ type: "move.follow" });
  });
});
