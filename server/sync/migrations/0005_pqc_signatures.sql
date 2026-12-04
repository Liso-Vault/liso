-- Post-quantum hybrid signing keys (ML-DSA-65, FIPS 204, 1952 bytes base64url = 2603 chars)
-- and cross-signed key-binding signature (3309 bytes base64url = 4412 chars).
ALTER TABLE accounts ADD COLUMN pq_identity_pubkey TEXT;
ALTER TABLE accounts ADD COLUMN pq_recovery_auth_pubkey TEXT;
ALTER TABLE accounts ADD COLUMN pq_key_binding_sig TEXT;
CREATE UNIQUE INDEX accounts_pq_recovery_auth_idx
  ON accounts (pq_recovery_auth_pubkey)
  WHERE pq_recovery_auth_pubkey IS NOT NULL;
