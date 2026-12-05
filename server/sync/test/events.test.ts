import { createExecutionContext, waitOnExecutionContext } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { createSyncApp } from "../src/app.ts";
import { type ServerEvent, UnrestrictedSelfHostPolicy } from "../src/hooks/policy.ts";
import { BASE, registerBody } from "./helpers.ts";

async function register(app: ReturnType<typeof createSyncApp>) {
  const r = await registerBody();
  const ctx = createExecutionContext();
  const res = await app.fetch(
    new Request(`${BASE}/v1/accounts`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(r.body),
    }),
    { ...env, REGISTRATION_MODE: "open" },
    ctx,
  );
  await waitOnExecutionContext(ctx);
  return { res, accountId: r.accountId };
}

describe("PolicyHook.onEvent", () => {
  it("tells a deployment's policy about a new account, after the response", async () => {
    const seen: ServerEvent[] = [];
    class Counting extends UnrestrictedSelfHostPolicy {
      async onEvent(event: ServerEvent) {
        seen.push(event);
      }
    }
    const { res, accountId } = await register(createSyncApp({ policy: new Counting() }));
    expect(res.status).toBe(201);
    expect(seen).toEqual([{ kind: "account.created", accountId }]);
  });

  it("never fails the request when the hook throws", async () => {
    class Broken extends UnrestrictedSelfHostPolicy {
      async onEvent(): Promise<void> {
        throw new Error("boom");
      }
    }
    const { res } = await register(createSyncApp({ policy: new Broken() }));
    expect(res.status).toBe(201);
  });

  it("is absent on the self-host policy (records nothing)", () => {
    expect("onEvent" in new UnrestrictedSelfHostPolicy()).toBe(false);
  });
});
