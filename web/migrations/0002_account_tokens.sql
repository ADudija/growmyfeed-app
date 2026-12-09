-- One sealed refresh token per account instead of one per job: a refresh for one job must not
-- leave another job holding a dead token. The row exists only while the account has a queued or posting job.
CREATE TABLE account_tokens (
  accountRef TEXT PRIMARY KEY,
  platform TEXT NOT NULL CHECK (platform IN ('tiktok', 'instagram')),
  tokenCiphertext TEXT NOT NULL,
  keyId TEXT NOT NULL,
  rotatedCiphertext TEXT,                -- a refresh token the worker got; handed to the Mac once, then NULL
  rotatedKeyId TEXT,
  accountSecretHash TEXT NOT NULL,       -- sha256 hex of the account secret
  updatedAt INTEGER NOT NULL
);
ALTER TABLE jobs DROP COLUMN tokenCiphertext;
ALTER TABLE jobs DROP COLUMN keyId;
ALTER TABLE jobs DROP COLUMN rotatedCiphertext;
ALTER TABLE jobs DROP COLUMN rotatedKeyId;
