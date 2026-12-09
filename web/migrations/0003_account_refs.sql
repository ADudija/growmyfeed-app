-- A token row may outlive its jobs only to hand a rotated token to the Mac, so the usable token becomes optional.
CREATE TABLE account_tokens_new (
  accountRef TEXT PRIMARY KEY,           -- HMAC of license + platform + the platform's user id, derived by the server
  platform TEXT NOT NULL CHECK (platform IN ('tiktok', 'instagram')),
  tokenCiphertext TEXT,
  keyId TEXT,
  rotatedCiphertext TEXT,
  rotatedKeyId TEXT,
  accountSecretHash TEXT NOT NULL,
  updatedAt INTEGER NOT NULL
);
INSERT INTO account_tokens_new SELECT accountRef, platform, tokenCiphertext, keyId, rotatedCiphertext, rotatedKeyId, accountSecretHash, updatedAt FROM account_tokens;
DROP TABLE account_tokens;
ALTER TABLE account_tokens_new RENAME TO account_tokens;
-- When a job went queued to posting (epoch ms). The worker decides when a long-posting job counts as stuck.
ALTER TABLE jobs ADD COLUMN claimedAt INTEGER;
