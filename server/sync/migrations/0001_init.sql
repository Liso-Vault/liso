-- Liso sync server: D1 holds global indexes only (PLAN §6.1). Vault contents, members and
-- key epochs are authoritative in VaultDO; accounts, devices and sessions in AccountDO.

CREATE TABLE accounts (
  account_id TEXT PRIMARY KEY,
  liso_id TEXT NOT NULL UNIQUE,
  recovery_auth_pubkey TEXT NOT NULL UNIQUE,
  identity_pubkey TEXT NOT NULL,
  sharing_pubkey TEXT NOT NULL,
  is_admin INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);

CREATE TABLE vault_index (
  vault_id TEXT PRIMARY KEY,
  owner_account_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX vault_index_owner ON vault_index (owner_account_id);

-- Copy of active memberships for "list my vaults" and admin queries (VaultDO is authoritative).
CREATE TABLE vault_members_index (
  vault_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  role TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (vault_id, account_id)
);
CREATE INDEX vault_members_account ON vault_members_index (account_id);

-- One-time registration invite codes (stored hashed) minted by the admin.
CREATE TABLE registration_invites (
  code_hash TEXT PRIMARY KEY,
  created_by TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  used_by TEXT,
  used_at INTEGER
);

-- Server-wide singletons, e.g. admin_account_id (set once by the setup code).
CREATE TABLE server_state (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE usage_rollups (
  account_id TEXT NOT NULL,
  day TEXT NOT NULL,
  record_bytes INTEGER NOT NULL DEFAULT 0,
  file_bytes INTEGER NOT NULL DEFAULT 0,
  mutations INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (account_id, day)
);
