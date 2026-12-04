-- Post-quantum only (2.1.0): drop the classical X25519 sharing_pubkey column and require all
-- post-quantum account keys and key-binding signatures.
CREATE TABLE accounts_new (
  account_id TEXT PRIMARY KEY,
  liso_id TEXT NOT NULL UNIQUE,
  recovery_auth_pubkey TEXT NOT NULL UNIQUE,
  identity_pubkey TEXT NOT NULL,
  pq_sharing_pubkey TEXT NOT NULL,
  pq_identity_pubkey TEXT NOT NULL,
  pq_recovery_auth_pubkey TEXT NOT NULL,
  key_binding_sig TEXT NOT NULL,
  pq_key_binding_sig TEXT NOT NULL,
  is_admin INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);

INSERT INTO accounts_new (
  account_id,
  liso_id,
  recovery_auth_pubkey,
  identity_pubkey,
  pq_sharing_pubkey,
  pq_identity_pubkey,
  pq_recovery_auth_pubkey,
  key_binding_sig,
  pq_key_binding_sig,
  is_admin,
  created_at
)
SELECT
  account_id,
  liso_id,
  recovery_auth_pubkey,
  identity_pubkey,
  pq_sharing_pubkey,
  pq_identity_pubkey,
  pq_recovery_auth_pubkey,
  key_binding_sig,
  pq_key_binding_sig,
  is_admin,
  created_at
FROM accounts
WHERE pq_sharing_pubkey IS NOT NULL
  AND pq_identity_pubkey IS NOT NULL
  AND pq_recovery_auth_pubkey IS NOT NULL
  AND key_binding_sig IS NOT NULL
  AND pq_key_binding_sig IS NOT NULL;

DROP TABLE accounts;
ALTER TABLE accounts_new RENAME TO accounts;

CREATE UNIQUE INDEX accounts_pq_recovery_auth_idx
  ON accounts (pq_recovery_auth_pubkey);
