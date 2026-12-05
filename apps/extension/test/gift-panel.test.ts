// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
// Settings → Plan → "Have a Code?": shown only for a gift-enabled build on Liso Cloud when the
// server offers it; the panel previews, names the gift, redeems and explains each refusal.
import { describe, expect, it } from "vitest";
import type {
  GiftPreviewData,
  GiftRedeemData,
  StatusData,
  UiRequest,
} from "../src/lib/messages.ts";
import { LISO_CLOUD_URL } from "../src/lib/settings.ts";
import { ApiError } from "../src/ui/api.ts";
import { giftPreviewText, giftResultText, planSection } from "../src/ui/gift-panel.ts";

function status(over: Partial<StatusData> = {}): StatusData {
  return {
    enrolled: true,
    unlocked: true,
    lisoId: "ABCDEFGHIJKLMNOP",
    serverUrl: LISO_CLOUD_URL,
    realtime: false,
    pending: 0,
    lastSyncAt: 0,
    pairing: false,
    totpCodes: false,
    postQuantum: true,
    ...over,
  };
}

interface Fake {
  available?: boolean | Error;
  preview?: GiftPreviewData | Error;
  redeem?: GiftRedeemData | Error;
}

function fakeCall(f: Fake, log: UiRequest[] = []) {
  return async <T>(req: UiRequest): Promise<T> => {
    log.push(req);
    const pick = (v: unknown) => {
      if (v instanceof Error) throw v;
      return v as T;
    };
    switch (req.type) {
      case "gift.availability":
        return pick(f.available ?? true);
      case "gift.preview":
        return pick(f.preview ?? { valid: false });
      case "gift.redeem":
        return pick(f.redeem);
      default:
        throw new Error(`unexpected ${req.type}`);
    }
  };
}

const flush = () => new Promise((r) => setTimeout(r, 0));
const settle = async () => {
  for (let i = 0; i < 5; i++) await flush();
};

async function open(f: Fake, s = status(), log: UiRequest[] = []) {
  const section = await planSection({
    status: s,
    call: fakeCall(f, log),
    buildEnabled: true,
    debounceMs: 0,
  });
  if (!section) throw new Error("no section");
  document.body.replaceChildren(section);
  const entry = [...section.querySelectorAll("button")].find(
    (b) => b.textContent === "Have a Code?",
  );
  entry?.click();
  const input = section.querySelector("input") as HTMLInputElement;
  const confirm = section.querySelector("button[type=submit]") as HTMLButtonElement;
  const type = async (v: string) => {
    input.value = v;
    input.dispatchEvent(new Event("input"));
    await settle();
  };
  const submit = async () => {
    (section.querySelector("form") as HTMLFormElement).dispatchEvent(
      new Event("submit", { cancelable: true }),
    );
    await settle();
  };
  return { section, input, confirm, type, submit };
}

describe("visibility", () => {
  it("shows Plan → Have a Code? when enabled on Liso Cloud and available", async () => {
    const log: UiRequest[] = [];
    const s = await planSection({ status: status(), call: fakeCall({}, log), buildEnabled: true });
    expect(s?.textContent).toContain("Plan");
    expect(s?.textContent).toContain("Have a Code?");
    expect(log).toEqual([{ type: "gift.availability" }]);
  });

  it("hides for a Safari build without asking the server", async () => {
    const log: UiRequest[] = [];
    expect(
      await planSection({ status: status(), call: fakeCall({}, log), buildEnabled: false }),
    ).toBeNull();
    expect(log).toEqual([]);
  });

  it("hides off Liso Cloud, before enrolment, and when unavailable or failing", async () => {
    const call = fakeCall({});
    expect(
      await planSection({
        status: status({ serverUrl: "https://sync.example.com" }),
        call,
        buildEnabled: true,
      }),
    ).toBeNull();
    expect(
      await planSection({ status: status({ enrolled: false }), call, buildEnabled: true }),
    ).toBeNull();
    expect(
      await planSection({
        status: status(),
        call: fakeCall({ available: false }),
        buildEnabled: true,
      }),
    ).toBeNull();
    expect(
      await planSection({
        status: status(),
        call: fakeCall({ available: new ApiError("network") }),
        buildEnabled: true,
      }),
    ).toBeNull();
  });
});

describe("texts", () => {
  it("previews each plan", () => {
    expect(giftPreviewText({ plan: "pro", months: 3 })).toBe("3 months of Liso Premium");
    expect(giftPreviewText({ plan: "pro", months: 1 })).toBe("1 month of Liso Premium");
    expect(giftPreviewText({ plan: "pro", months: 24 })).toBe("2 years of Liso Premium");
    expect(giftPreviewText({ plan: "families", months: 12 })).toBe(
      "1 year of Liso Families (you and 5 others)",
    );
    expect(giftPreviewText({ plan: "lifetime", months: null })).toBe("Liso Lifetime");
  });

  it("states the result", () => {
    const end = Date.UTC(2027, 2, 4);
    expect(giftResultText({ plan: "pro", endsAt: end })).toBe(
      `Liso Premium until ${new Date(end).toLocaleDateString()}`,
    );
    expect(giftResultText({ plan: "lifetime", endsAt: null })).toBe(
      "Liso Lifetime. Yours for life.",
    );
  });
});

describe("panel", () => {
  it("normalizes a pasted link, previews, names the gift and shows the result", async () => {
    const log: UiRequest[] = [];
    const end = Date.UTC(2027, 2, 4);
    const p = await open(
      {
        preview: { valid: true, plan: "pro", months: 3 },
        redeem: { plan: "pro", months: 3, endsAt: end, alsoSubscribed: null },
      },
      status(),
      log,
    );
    expect(p.confirm.disabled).toBe(true);
    await p.type("liso-7k3");
    expect(p.input.value).toBe("liso-7k3");
    expect(log.some((r) => r.type === "gift.preview")).toBe(false);

    await p.type("https://lisovault.com/g/liso-7k3qx-m9tz4");
    expect(p.input.value).toBe("LISO-7K3QX-M9TZ4");
    expect(log.at(-1)).toEqual({ type: "gift.preview", code: "LISO-7K3QX-M9TZ4" });
    expect(p.section.textContent).toContain("3 months of Liso Premium");
    expect(p.confirm.disabled).toBe(false);
    expect(p.confirm.textContent).toBe("Redeem 3 months of Liso Premium");

    await p.submit();
    expect(log.at(-1)).toEqual({ type: "gift.redeem", code: "LISO-7K3QX-M9TZ4" });
    expect(p.section.textContent).toContain("Gift redeemed. Enjoy!");
    expect(p.section.textContent).toContain(
      `Liso Premium until ${new Date(end).toLocaleDateString()}`,
    );
    expect(p.section.querySelector("input")).toBeNull();
  });

  it("Lifetime result says yours for life and mentions a paid subscription", async () => {
    const p = await open({
      preview: { valid: true, plan: "lifetime", months: null },
      redeem: { plan: "lifetime", months: null, endsAt: null, alsoSubscribed: "dodo" },
    });
    await p.type("LISO-7K3QX-M9TZ4");
    expect(p.confirm.textContent).toBe("Redeem Liso Lifetime");
    await p.submit();
    expect(p.section.textContent).toContain("Liso Lifetime. Yours for life.");
    expect(p.section.textContent).toContain("You also have a paid subscription.");
  });

  it("an invalid preview explains and keeps the button off", async () => {
    const p = await open({ preview: { valid: false } });
    await p.type("LISO-7K3QX-M9TZ4");
    expect(p.section.textContent).toContain("That code isn't valid.");
    expect(p.confirm.disabled).toBe(true);
  });

  it("while locked, previews but asks to unlock before redeeming", async () => {
    const p = await open(
      { preview: { valid: true, plan: "pro", months: 1 } },
      status({ unlocked: false }),
    );
    await p.type("LISO-7K3QX-M9TZ4");
    expect(p.section.textContent).toContain("1 month of Liso Premium");
    expect(p.section.textContent).toContain("Unlock Liso to redeem this code.");
    expect(p.confirm.disabled).toBe(true);
  });

  it.each([
    ["gift_invalid", "That code isn't valid. Check it and try again."],
    ["gift_already_redeemed", "This account has already redeemed a gift code."],
    ["gift_not_needed", "Your current plan already covers this gift, so there's nothing to add."],
    ["gift_unavailable", "Gift codes aren't available right now."],
    ["rate_limited", "Too many tries. Wait a while and try again."],
  ])("redeem refusal %s → one friendly line", async (code, text) => {
    const p = await open({
      preview: { valid: true, plan: "pro", months: 3 },
      redeem: new ApiError(code),
    });
    await p.type("LISO-7K3QX-M9TZ4");
    await p.submit();
    expect((p.section.querySelector("[role=alert]") as HTMLElement).textContent).toBe(text);
    expect(p.confirm.disabled).toBe(false);
    expect(p.confirm.textContent).toBe("Redeem 3 months of Liso Premium");
  });

  it("a preview refusal (rate limit) is explained too", async () => {
    const p = await open({ preview: new ApiError("rate_limited") });
    await p.type("LISO-7K3QX-M9TZ4");
    expect((p.section.querySelector("[role=alert]") as HTMLElement).textContent).toBe(
      "Too many tries. Wait a while and try again.",
    );
  });
});
