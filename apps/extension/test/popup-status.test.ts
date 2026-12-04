// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
// The popup shows the post-quantum status line once an account exists.
import { beforeEach, describe, expect, it } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";
import type { StatusData } from "../src/lib/messages.ts";
import { DEFAULT_SETTINGS } from "../src/lib/settings.ts";
import { PQ_ALGORITHMS, startPopup } from "../src/ui/popup.ts";

const PQ_LINE = `Post-quantum protection: on (${PQ_ALGORITHMS})`;

function status(over: Partial<StatusData>): StatusData {
  return {
    enrolled: true,
    unlocked: false,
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

let current: StatusData;

beforeEach(() => {
  (fakeBrowser.runtime as unknown as { sendMessage: unknown }).sendMessage = async (msg: {
    type: string;
  }) => {
    switch (msg.type) {
      case "settings.get":
        return { ok: true, data: DEFAULT_SETTINGS };
      case "popup.opened":
      case "status":
        return { ok: true, data: current };
      case "passkey.list":
        return { ok: true, data: { passkeys: [], passwordFresh: false } };
      case "desktop.available":
        return { ok: true, data: false };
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

describe("popup post-quantum status", () => {
  it("shows the line on the unlock screen of an enrolled account", async () => {
    current = status({});
    const app = await open();
    const line = app.querySelector(".pq-status");
    expect(line?.textContent).toBe(PQ_LINE);
  });

  it("hides it before an account exists", async () => {
    current = status({ enrolled: false, lisoId: null, postQuantum: false });
    const app = await open();
    expect(app.querySelector(".pq-status")).toBeNull();
    expect(app.textContent).not.toContain("Post-quantum");
  });
});
