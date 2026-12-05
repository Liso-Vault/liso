-- Accounts that moved to another server (POST /v1/account/moved). The signed notice is kept
-- after the account is deleted so its other devices, and restores with an old Emergency Kit,
-- learn where it went. Rows expire one year after the move. The notice is only revealed to a
-- caller that signs with one of the keys kept here (the account's devices or recovery key), so
-- an account id alone tells nothing (audit S4b).
CREATE TABLE IF NOT EXISTS moved_accounts (
  account_id TEXT PRIMARY KEY,
  recovery_auth_pubkey TEXT NOT NULL,
  pq_recovery_auth_pubkey TEXT NOT NULL,
  notice TEXT NOT NULL,
  devices TEXT NOT NULL DEFAULT '[]',
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS moved_accounts_recovery ON moved_accounts (recovery_auth_pubkey);
CREATE INDEX IF NOT EXISTS moved_accounts_expires ON moved_accounts (expires_at);
