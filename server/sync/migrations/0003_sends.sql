-- Zero-knowledge ephemeral encrypted links (Liso Send).
-- The decryption key lives strictly in the URL fragment (#k=...) and never reaches the server.
CREATE TABLE IF NOT EXISTS sends (
  id TEXT PRIMARY KEY,
  owner_account_id TEXT NOT NULL,
  ciphertext TEXT NOT NULL,
  has_password INTEGER NOT NULL DEFAULT 0,
  max_views INTEGER,
  views INTEGER NOT NULL DEFAULT 0,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS sends_owner ON sends (owner_account_id);
CREATE INDEX IF NOT EXISTS sends_expires ON sends (expires_at);
