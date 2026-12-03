// SPDX-License-Identifier: Apache-2.0
import type { LisoVault } from "../engine.js";
import { syncFail } from "../errors.js";
import type { PackRegistry } from "../packs/loader.js";
import {
  buildItemFromTemplate,
  planCredentialSave,
  type SavePlan,
  withNewPassword,
} from "./credentials.js";

export const LOGIN_TEMPLATE_ID = "liso.login";

/**
 * Save/update flow for a submitted login form: updates the matching item's password (keeping
 * the old one in `password_history`), or creates a new login item in `vaultId`. Returns the
 * plan that ran and the record id (null when nothing changed).
 */
export async function saveLogin(
  vault: LisoVault,
  packs: PackRegistry,
  input: { vaultId: string; pageUrl: string; username: string; password: string; title?: string },
): Promise<{ plan: SavePlan; recordId: string | null }> {
  const templates = (id: string) => packs.template(id);
  const plan = planCredentialSave(vault.items(), input, packs.domains, { templates });
  if (plan.kind === "unchanged") return { plan, recordId: null };
  if (plan.kind === "update") {
    const template = packs.template(plan.record.payload.template.template_id);
    const item = withNewPassword(plan.record.payload, input.password, template ? { template } : {});
    return { plan, recordId: await vault.put(plan.record.vaultId, item) };
  }
  const template =
    packs.template(LOGIN_TEMPLATE_ID) ?? syncFail("not_found", "login template not loaded");
  const ref =
    packs.templateRef(LOGIN_TEMPLATE_ID) ?? syncFail("not_found", "login template not loaded");
  const item = buildItemFromTemplate({
    template,
    templateRef: ref,
    values: { username: input.username, password: input.password, url: input.pageUrl },
    url: input.pageUrl,
    ...(input.title ? { title: input.title } : {}),
  });
  return { plan, recordId: await vault.put(input.vaultId, item) };
}
