import {
  ApprovalAnswerRequest,
  ApprovalCreateRequest,
  ApprovalId,
  type ApprovalListResponse,
  type ApprovalResponse,
  type ApprovalWaitResponse,
  DeviceId,
  LIMITS,
  type OkResponse,
  PushRegistrationRequest,
} from "@liso/contracts";
import type { Hono } from "hono";
import { fail } from "../lib/errors.ts";
import {
  type AppEnv,
  accountStub,
  type Ctx,
  param,
  parseJson,
  rateLimit,
  requireAuth,
} from "../lib/http.ts";

/** Approval bodies are small: an 8 KiB ciphertext, or a statement with two signatures. */
const APPROVAL_BODY_LIMIT = 64 * 1024;

function waitTimeout(c: Ctx): number {
  const raw = c.req.query("timeout");
  if (raw === undefined || raw === "") return LIMITS.approvalWaitSeconds;
  if (!/^\d{1,4}$/.test(raw)) fail("validation_failed", "timeout must be whole seconds");
  return Math.min(Number(raw), LIMITS.approvalWaitSeconds);
}

/**
 * Agent approvals relay (crypto-spec §15.11, approvals plan §6.4). The server stores the sealed
 * request, wakes the account's registered devices, checks the answering device's hybrid
 * signature and hands the first valid answer to the requester. It can't read requests or forge
 * answers; the CLI verifies the answer again against the signed device list.
 */
export function registerApprovalRoutes(app: Hono<AppEnv>): void {
  app.post("/v1/approvals", async (c) => {
    const caller = await requireAuth(c);
    await rateLimit(c, "approval", caller.accountId);
    const req = await parseJson(c, ApprovalCreateRequest, APPROVAL_BODY_LIMIT);
    const approval = await accountStub(c.env, caller.accountId).createApproval(caller, req);
    return c.json({ approval } satisfies ApprovalResponse, 201);
  });

  app.get("/v1/approvals", async (c) => {
    const caller = await requireAuth(c);
    const state = c.req.query("state") ?? "pending";
    if (state !== "pending") fail("validation_failed", "state must be pending");
    const approvals = await accountStub(c.env, caller.accountId).listPendingApprovals(caller);
    return c.json({ approvals } satisfies ApprovalListResponse);
  });

  app.get("/v1/approvals/:approval_id", async (c) => {
    const caller = await requireAuth(c);
    const id = param(c, "approval_id", ApprovalId);
    const approval = await accountStub(c.env, caller.accountId).getApprovalInfo(caller, id);
    return c.json({ approval } satisfies ApprovalResponse);
  });

  app.post("/v1/approvals/:approval_id/answer", async (c) => {
    const caller = await requireAuth(c);
    const id = param(c, "approval_id", ApprovalId);
    const req = await parseJson(c, ApprovalAnswerRequest, APPROVAL_BODY_LIMIT);
    const approval = await accountStub(c.env, caller.accountId).answerApproval(caller, id, req);
    return c.json({ approval } satisfies ApprovalResponse);
  });

  app.get("/v1/approvals/:approval_id/wait", async (c) => {
    const caller = await requireAuth(c);
    const id = param(c, "approval_id", ApprovalId);
    const timeout = waitTimeout(c);
    const out = await accountStub(c.env, caller.accountId).waitApproval(caller, id, timeout);
    return c.json(out satisfies ApprovalWaitResponse);
  });

  app.delete("/v1/approvals/:approval_id", async (c) => {
    const caller = await requireAuth(c);
    const id = param(c, "approval_id", ApprovalId);
    await accountStub(c.env, caller.accountId).cancelApproval(caller, id);
    return c.json({ ok: true } satisfies OkResponse);
  });

  app.put("/v1/devices/:device_id/push", async (c) => {
    const caller = await requireAuth(c);
    const deviceId = param(c, "device_id", DeviceId);
    if (deviceId !== caller.deviceId) fail("forbidden", "a device registers only itself");
    const req = await parseJson(c, PushRegistrationRequest, APPROVAL_BODY_LIMIT);
    await accountStub(c.env, caller.accountId).putPushRegistration(caller, req);
    return c.json({ ok: true } satisfies OkResponse);
  });

  app.delete("/v1/devices/:device_id/push", async (c) => {
    const caller = await requireAuth(c);
    const deviceId = param(c, "device_id", DeviceId);
    if (deviceId !== caller.deviceId) fail("forbidden", "a device removes only its own");
    await accountStub(c.env, caller.accountId).deletePushRegistration(caller);
    return c.json({ ok: true } satisfies OkResponse);
  });
}
