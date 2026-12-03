// @vitest-environment happy-dom
// SPDX-License-Identifier: AGPL-3.0-only
// Inline menu anti-clickjacking (audit E5b): trusted gestures only, an arming delay, ancestor
// style checks (opacity, filter, clip-path, mask, blend), top-layer and later-sibling overlays,
// and no menu on script-driven focus.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ContentController, type ContentTransport } from "../src/content/main.ts";
import {
  ARM_DELAY_MS,
  ClickGuard,
  createIsolatedHost,
  HOST_Z_INDEX,
  hostProblem,
  InlineMenu,
  isGenuineClick,
  mountHost,
} from "../src/content/ui.ts";
import { checkVisible } from "../src/content/visibility.ts";
import type { ContentRequest, Response } from "../src/lib/messages.ts";
import { loadPage } from "./helpers.ts";

const RECT = { left: 10, top: 10, width: 260, height: 120 };

function stubLayout() {
  vi.spyOn(Element.prototype, "getBoundingClientRect").mockImplementation(
    () =>
      ({
        x: RECT.left,
        y: RECT.top,
        ...RECT,
        right: RECT.left + RECT.width,
        bottom: RECT.top + RECT.height,
        toJSON() {},
      }) as DOMRect,
  );
}

/** happy-dom cannot hit-test: pretend `top` is what the browser finds at every point. */
function hitTest(top: () => Element | null) {
  (document as unknown as { elementFromPoint: unknown }).elementFromPoint = () => top();
}

/** A trusted-looking event (happy-dom events from script are untrusted, like page events). */
function trusted<T extends Event>(e: T): T {
  Object.defineProperty(e, "isTrusted", { value: true });
  return e;
}

const click = (x: number, y: number, detail = 1) =>
  trusted(new MouseEvent("click", { clientX: x, clientY: y, detail }));

let host: HTMLElement;

beforeEach(() => {
  document.documentElement.innerHTML = "<head></head><body><p>page</p></body>";
  stubLayout();
  host = createIsolatedHost(document).host;
  mountHost(host);
  hitTest(() => host);
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.useRealTimers();
});

describe("hostProblem", () => {
  it("accepts a clean host mounted last in <html>", () => {
    expect(host.parentElement).toBe(document.documentElement);
    expect(document.documentElement.lastElementChild).toBe(host);
    expect(hostProblem(host)).toBeNull();
  });

  it.each([
    ["filter", "invert(1)", "filter"],
    ["filter", "opacity(0)", "filter"],
    ["clip-path", "inset(0 0 99% 0)", "clip"],
    ["mask-image", "linear-gradient(transparent, transparent)", "mask"],
    ["mix-blend-mode", "multiply", "blend"],
    ["opacity", "0.5", "opacity"],
    ["visibility", "hidden", "visibility"],
  ])("refuses %s: %s on an ancestor (<html>)", (prop, value, problem) => {
    document.documentElement.style.setProperty(prop, value);
    expect(hostProblem(host)).toBe(problem);
    document.documentElement.style.removeProperty(prop);
  });

  it("refuses page tampering with the host's own style", () => {
    host.style.setProperty("pointer-events", "none", "important");
    expect(hostProblem(host)).toBe("pointer_events");
    host.style.setProperty("pointer-events", "auto", "important");
    host.style.setProperty("z-index", "1", "important");
    expect(hostProblem(host)).toBe("z_index");
    host.style.setProperty("z-index", HOST_Z_INDEX, "important");
    host.style.setProperty("filter", "opacity(0.01)", "important");
    expect(hostProblem(host)).toBe("filter");
  });

  it("refuses an element appended after the host (it would paint above it)", () => {
    const overlay = document.createElement("div");
    overlay.style.pointerEvents = "none";
    document.documentElement.append(overlay);
    expect(hostProblem(host)).toBe("not_last");
  });

  it("refuses a top-layer element (open dialog) over the host", () => {
    const d = document.createElement("dialog");
    d.setAttribute("open", "");
    document.body.append(d);
    expect(hostProblem(host)).toBe("top_layer");
  });

  it("refuses a host that something hit-testable covers", () => {
    const cover = document.createElement("div");
    document.body.append(cover);
    hitTest(() => cover);
    expect(hostProblem(host)).toBe("covered");
  });
});

describe("isGenuineClick", () => {
  it("needs a trusted event that lands on the host", () => {
    expect(
      isGenuineClick(new MouseEvent("click", { clientX: 50, clientY: 50, detail: 1 }), host),
    ).toBe(false);
    expect(isGenuineClick(click(50, 50), host)).toBe(true);
    expect(isGenuineClick(click(500, 500), host)).toBe(false); // outside the host
    const other = document.createElement("div");
    document.body.append(other);
    hitTest(() => other);
    expect(isGenuineClick(click(50, 50), host)).toBe(false);
  });
});

describe("ClickGuard", () => {
  function guard() {
    let t = 1_000;
    const g = new ClickGuard(host, window, () => t);
    g.attach();
    return {
      g,
      advance: (ms: number) => {
        t += ms;
      },
    };
  }
  const press = (x = 50, y = 50) =>
    host.dispatchEvent(trusted(new PointerEvent("pointerdown", { clientX: x, clientY: y })));

  it("ignores clicks until the menu has been visible for the arming delay", () => {
    const { g, advance } = guard();
    press();
    expect(g.allows(click(50, 50))).toBe(false);
    advance(ARM_DELAY_MS - 1);
    expect(g.allows(click(50, 50))).toBe(false);
    advance(1);
    press();
    expect(g.allows(click(50, 50))).toBe(true);
    g.detach();
  });

  it("requires the press to land on a clean host too", () => {
    const { g, advance } = guard();
    advance(ARM_DELAY_MS);
    // No pointerdown seen (a page can swallow it): the pointer click does not count.
    expect(g.allows(click(50, 50))).toBe(false);
    // Keyboard activation has no press and is allowed once armed.
    advance(ARM_DELAY_MS);
    expect(g.allows(click(0, 0, 0))).toBe(true);
    g.detach();
  });

  it("re-arms when a periodic check finds a problem", () => {
    const { g, advance } = guard();
    advance(ARM_DELAY_MS);
    press();
    document.documentElement.style.setProperty("opacity", "0.3");
    g.tick();
    document.documentElement.style.removeProperty("opacity");
    press();
    expect(g.allows(click(50, 50))).toBe(false);
    advance(ARM_DELAY_MS);
    press();
    expect(g.allows(click(50, 50))).toBe(true);
    g.detach();
  });

  it("re-arms and moves back to the end when the page appends after the host", async () => {
    const { g, advance } = guard();
    advance(ARM_DELAY_MS);
    document.documentElement.append(document.createElement("div"));
    await new Promise((r) => setTimeout(r, 0));
    expect(document.documentElement.lastElementChild).toBe(host);
    press();
    expect(g.allows(click(50, 50))).toBe(false);
    advance(ARM_DELAY_MS);
    press();
    expect(g.allows(click(50, 50))).toBe(true);
    g.detach();
  });
});

describe("InlineMenu", () => {
  it("mounts in <html> and starts disarmed on every new view", () => {
    host.remove();
    const anchor = document.createElement("input");
    document.body.append(anchor);
    const menu = new InlineMenu(document);
    menu.show(anchor, { kind: "message", message: "hi" });
    expect(document.documentElement.lastElementChild?.tagName).toBe("DIV");
    expect(menu.clickGuard?.armed).toBe(false);
    menu.hide();
    expect(menu.clickGuard).toBeNull();
  });
});

describe("ContentController", () => {
  it("does not open the menu when a page focuses a field from script", async () => {
    loadPage("checkout-card.html");
    host.remove();
    const sent: ContentRequest[] = [];
    const transport: ContentTransport = {
      async send<T>(req: ContentRequest): Promise<Response<T>> {
        sent.push(req);
        return { ok: false, error: "n/a" };
      },
      onMessage() {},
    };
    const c = new ContentController(transport, window);
    c.start();
    const before = document.documentElement.children.length;
    const field = document.querySelector('[name="cardnumber"]') as HTMLInputElement;
    field.dispatchEvent(new FocusEvent("focusin", { bubbles: true }));
    await new Promise((r) => setTimeout(r, 0));
    expect(sent.some((r) => r.type === "cs.matches")).toBe(false);
    expect(document.documentElement.children.length).toBe(before);
    c.stop();
  });

  it("ignores Liso's own overlay hosts when checking field visibility", () => {
    const field = document.createElement("input");
    const overlay = document.createElement("div");
    const pageCover = document.createElement("div");
    document.body.append(field, overlay, pageCover);
    Object.defineProperty(field, "getBoundingClientRect", {
      value: () => ({ left: 10, top: 10, right: 110, bottom: 40, width: 100, height: 30 }),
    });
    const prevElementsFromPoint = document.elementsFromPoint;
    document.elementsFromPoint = () => [overlay, field];
    try {
      expect(checkVisible(field, window)).toEqual({ visible: false, reason: "covered" });
      expect(checkVisible(field, window, [overlay])).toEqual({ visible: true });
      document.elementsFromPoint = () => [overlay, pageCover, field];
      expect(checkVisible(field, window, [overlay])).toEqual({
        visible: false,
        reason: "covered",
      });
    } finally {
      document.elementsFromPoint = prevElementsFromPoint;
    }
  });
});
