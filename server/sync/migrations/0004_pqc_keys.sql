-- Post-quantum hybrid sharing key (X-Wing, 1216 bytes base64url = 1622 chars) and
-- Ed25519 key-binding signature (64 bytes base64url = 86 chars) over KeyBindingStatement.
-- Nullable for backwards compatibility with pre-2.1.0 accounts until upgraded via PUT /v1/account/keys.
ALTER TABLE accounts ADD COLUMN pq_sharing_pubkey TEXT;
ALTER TABLE accounts ADD COLUMN key_binding_sig TEXT;
