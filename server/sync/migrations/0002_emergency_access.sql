-- Emergency access (view only). A grantor names a trusted contact on the same server; the
-- grantor's client seals each owned vault key (per epoch) to the contact, and the server keeps
-- that ciphertext until the grant is approved (early, or when wait_days pass after a request
-- without a rejection). Timers are evaluated lazily on each request; no cron.

CREATE TABLE emergency_grants (
  grant_id TEXT PRIMARY KEY,
  grantor_account_id TEXT NOT NULL,
  grantee_account_id TEXT NOT NULL,
  -- invited | accepted | confirmed | recovery_requested | recovery_approved
  status TEXT NOT NULL,
  access_type TEXT NOT NULL DEFAULT 'view',
  wait_days INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  requested_at INTEGER,
  approved_at INTEGER,
  UNIQUE (grantor_account_id, grantee_account_id)
);
CREATE INDEX emergency_grants_grantee ON emergency_grants (grantee_account_id);

-- crypto-spec §15.9: one §15.5 shared vault key entry (sealed to the contact, signed by the
-- grantor) per vault and epoch. Opaque to the server.
CREATE TABLE emergency_keys (
  grant_id TEXT NOT NULL,
  vault_id TEXT NOT NULL,
  epoch INTEGER NOT NULL,
  entry TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (grant_id, vault_id, epoch)
);
CREATE INDEX emergency_keys_vault ON emergency_keys (vault_id);
