// SPDX-License-Identifier: AGPL-3.0-only
/** Whether to show the "save / update login" bar after a form submit, and in which mode. */
import type { SavePlan } from "@liso/sync-ts";
import { parsePage } from "./url.ts";

export interface SubmittedLogin {
  username: string;
  password: string;
  /** Sign-up / change-password forms: the new password the user chose. */
  newPassword?: string;
}

export interface SaveInput {
  unlocked: boolean;
  offerSave: boolean;
  /** eTLD+1s (or hosts) the user said "never save" for. */
  neverSave: readonly string[];
  frameUrl: string | undefined;
  topUrl: string | undefined;
  frameId: number;
  submitted: SubmittedLogin;
  /** `planCredentialSave` for the effective password (null when locked). */
  plan: SavePlan | null;
}

/** A submitted sign-up / change form whose confirmation differs from the new password. */
export function confirmMismatch(newPasswords: readonly string[]): boolean {
  const [fresh, confirm] = newPasswords;
  return !!fresh && confirm !== undefined && confirm !== "" && confirm !== fresh;
}

export type SaveDecision =
  | {
      show: false;
      reason:
        | "disabled"
        | "not_http"
        | "cross_origin_iframe"
        | "no_password"
        | "never_site"
        | "unchanged";
    }
  | { show: true; mode: "save" }
  /** Locked: keep the login (memory only, short TTL) and offer to unlock; plan after unlock. */
  | { show: true; mode: "locked" }
  | { show: true; mode: "update"; vaultId: string; recordId: string; title: string };

/** The password a submit should store (the new one on sign-up / change forms). */
export function effectivePassword(s: SubmittedLogin): string {
  return s.newPassword?.trim() ? s.newPassword : s.password;
}

export function decideSave(input: SaveInput): SaveDecision {
  if (!input.offerSave) return { show: false, reason: "disabled" };
  const frame = parsePage(input.frameUrl);
  if (!frame) return { show: false, reason: "not_http" };
  if (input.frameId !== 0) {
    const top = parsePage(input.topUrl);
    if (!top || top.host !== frame.host) return { show: false, reason: "cross_origin_iframe" };
  }
  const pw = effectivePassword(input.submitted);
  if (!pw || pw.length < 3) return { show: false, reason: "no_password" };
  const site = frame.site ?? frame.host;
  if (input.neverSave.some((s) => s === site || s === frame.host))
    return { show: false, reason: "never_site" };
  if (!input.unlocked || !input.plan) return { show: true, mode: "locked" };
  switch (input.plan.kind) {
    case "unchanged":
      return { show: false, reason: "unchanged" };
    case "update":
      return {
        show: true,
        mode: "update",
        vaultId: input.plan.record.vaultId,
        recordId: input.plan.record.recordId,
        title: input.plan.record.payload.title,
      };
    default:
      return { show: true, mode: "save" };
  }
}
