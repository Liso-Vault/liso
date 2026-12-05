import type { Env } from "../env.ts";
import type { PolicyHook } from "../hooks/policy.ts";
import { deleteEmergencyAccessFor, deleteEmergencyKeysForVault } from "../routes/emergency.ts";
import { ApiError, fail } from "./errors.ts";
import { accountStub, vaultStub } from "./http.ts";

export interface AccountDeletionOptions {
  /**
   * Delete owned vaults that still have other active members. Without it the cascade refuses
   * (409 `owner_transfer_required`) before changing anything.
   */
  force: boolean;
  /**
   * Operator deletion (a deployment's admin API, no device caller). Also wipes vaults that the
   * D1 index says the account owns but whose storage has no vault meta (partial data). The
   * user route leaves it off.
   */
  operator?: boolean;
}

export interface AccountDeletionResult {
  vaults_deleted: string[];
  /** Vaults owned by others that this account was a member of (left, others keep them). */
  vaults_left: string[];
  /** File objects removed: file rows handled by the VaultDOs plus leftovers swept from R2. */
  files_deleted: number;
  invites_declined: number;
  /** True when the D1 `accounts` row existed. */
  d1_account: boolean;
  /** True when the AccountDO held the account record or any device, vault or invite row. */
  durable_account: boolean;
}

export interface AccountDeletionPreview {
  d1_account: boolean;
  durable_account: { account: boolean; devices: number; vaults: number; invites: number };
  /** Every vault the cascade would visit (AccountDO mirror, D1 member index, D1 owner index). */
  vault_ids: string[];
  /** Vaults the D1 index lists with this account as owner. */
  owned_vault_ids: string[];
}

async function collectVaultIds(
  env: Env,
  accountId: string,
  operator: boolean,
): Promise<{ all: string[]; owned: Set<string> }> {
  const mirrored = await accountStub(env, accountId).vaultIds();
  const indexed = await env.DB.prepare(
    "SELECT vault_id FROM vault_members_index WHERE account_id = ?",
  )
    .bind(accountId)
    .all<{ vault_id: string }>();
  const owned = operator
    ? (
        await env.DB.prepare("SELECT vault_id FROM vault_index WHERE owner_account_id = ?")
          .bind(accountId)
          .all<{ vault_id: string }>()
      ).results.map((r) => r.vault_id)
    : [];
  const all = [...new Set([...mirrored, ...indexed.results.map((r) => r.vault_id), ...owned])];
  return { all, owned: new Set(owned) };
}

async function hasD1Account(env: Env, accountId: string): Promise<boolean> {
  return !!(await env.DB.prepare("SELECT 1 AS x FROM accounts WHERE account_id = ?")
    .bind(accountId)
    .first());
}

/** Deletes every R2 object left under a deleted vault's prefix; returns how many. */
export async function sweepVaultObjects(env: Env, vaultId: string): Promise<number> {
  const bucket = env.FILES;
  if (!bucket) return 0;
  let removed = 0;
  // Deleting while listing shifts pages, so re-list from the start until the prefix is empty.
  for (;;) {
    const page = await bucket.list({ prefix: `vaults/${vaultId}/`, limit: 1000 });
    const keys = page.objects.map((o) => o.key);
    if (!keys.length) return removed;
    await bucket.delete(keys);
    removed += keys.length;
  }
}

async function dropVaultIndex(env: Env, vaultId: string): Promise<void> {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM vault_index WHERE vault_id = ?").bind(vaultId),
    env.DB.prepare("DELETE FROM vault_members_index WHERE vault_id = ?").bind(vaultId),
    deleteEmergencyKeysForVault({ env }, vaultId),
  ]);
}

/** Read-only: what `deleteAccountCascade` with `operator: true` would visit. */
export async function previewAccountDeletion(
  env: Env,
  accountId: string,
): Promise<AccountDeletionPreview> {
  const [durable, d1, vaults] = await Promise.all([
    accountStub(env, accountId).deletionSummary(),
    hasD1Account(env, accountId),
    collectVaultIds(env, accountId, true),
  ]);
  return {
    d1_account: d1,
    durable_account: durable,
    vault_ids: vaults.all,
    owned_vault_ids: [...vaults.owned],
  };
}

/**
 * Account deletion cascade (PLAN §5.2), shared by `DELETE /v1/account` (authorized by the
 * account's own signature) and a deployment's operator route. Deletes owned vaults (their
 * VaultDO storage and R2 file objects), leaves vaults owned by others, declines pending
 * invites, removes the D1 rows, emergency access and the deployment's per-account rows
 * (`PolicyHook.accountDeleted`), then wipes the AccountDO. It reads no key material, so it
 * also works on storage written by older server versions and on partial data (D1 only or
 * Durable Object only).
 */
export async function deleteAccountCascade(
  env: Env,
  policy: PolicyHook,
  accountId: string,
  opts: AccountDeletionOptions,
): Promise<AccountDeletionResult> {
  const operator = opts.operator === true;
  const account = accountStub(env, accountId);
  const summary = await account.deletionSummary();
  const d1Account = await hasD1Account(env, accountId);
  const { all: vaultIds, owned } = await collectVaultIds(env, accountId, operator);

  if (!opts.force) {
    const blocked: string[] = [];
    for (const v of vaultIds) {
      if (await vaultStub(env, v).ownedWithOtherMembers(accountId)) blocked.push(v);
    }
    if (blocked.length)
      fail("owner_transfer_required", "transfer ownership of shared vaults first", {
        vaults: blocked,
      });
  }

  const deleted: string[] = [];
  const left: string[] = [];
  let files = 0;
  for (const v of vaultIds) {
    const vault = vaultStub(env, v);
    const r = await vault.removeAccount(accountId, opts.force);
    if (r.action === "deleted") {
      deleted.push(v);
      files += r.files;
    } else if (r.action === "left") {
      left.push(v);
      continue;
    } else if (operator && owned.has(v)) {
      // D1 says this account owns it but the VaultDO has no meta: wipe whatever is left.
      try {
        files += (await vault.purgeOrphan(v)).files;
        deleted.push(v);
      } catch (err) {
        // The VaultDO has meta naming another owner: the D1 row is stale, keep the vault.
        if (!(err instanceof ApiError && err.code === "conflict")) throw err;
        continue;
      }
    } else {
      continue;
    }
    await dropVaultIndex(env, v);
    files += await sweepVaultObjects(env, v);
  }

  let declined = 0;
  for (const v of await account.inviteVaultIds()) {
    try {
      await vaultStub(env, v).declineInviteFor(accountId);
      declined++;
    } catch {}
  }

  await env.DB.batch([
    env.DB.prepare("DELETE FROM vault_members_index WHERE account_id = ?").bind(accountId),
    env.DB.prepare("DELETE FROM usage_rollups WHERE account_id = ?").bind(accountId),
    env.DB.prepare("DELETE FROM sends WHERE owner_account_id = ?").bind(accountId),
    env.DB.prepare("DELETE FROM accounts WHERE account_id = ?").bind(accountId),
    // Keep the code spent (used_by stays non-NULL) but drop the link to the deleted account.
    env.DB.prepare("UPDATE registration_invites SET used_by = 'deleted' WHERE used_by = ?").bind(
      accountId,
    ),
  ]);
  await deleteEmergencyAccessFor({ env }, accountId);
  await policy.accountDeleted?.(accountId, env);
  await account.destroy();

  return {
    vaults_deleted: deleted,
    vaults_left: left,
    files_deleted: files,
    invites_declined: declined,
    d1_account: d1Account,
    durable_account:
      summary.account || summary.devices > 0 || summary.vaults > 0 || summary.invites > 0,
  };
}
