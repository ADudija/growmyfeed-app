-- Scheduled posts. tokenCiphertext is AES-GCM (see _lib/envelope.ts), never plain text.
CREATE TABLE jobs (
  id TEXT PRIMARY KEY,
  accountRef TEXT NOT NULL,
  platform TEXT NOT NULL CHECK (platform IN ('tiktok', 'instagram')),
  mode TEXT NOT NULL CHECK (mode IN ('direct', 'drafts')),
  visibility TEXT NOT NULL,
  caption TEXT NOT NULL,
  imageKeys TEXT NOT NULL,               -- JSON array of R2 keys under scheduled/<id>/
  dueAt INTEGER NOT NULL,                -- epoch milliseconds
  state TEXT NOT NULL CHECK (state IN ('queued', 'posting', 'done', 'failed', 'pending', 'cancelled')),
  secretHash TEXT NOT NULL,              -- sha256 hex of the job secret
  tokenCiphertext TEXT,                  -- NULL once the job is over
  keyId TEXT,                            -- which SCHEDULE_KEY_<id> sealed tokenCiphertext
  rotatedCiphertext TEXT,                -- a refresh token the worker got; handed to the Mac once, then NULL
  rotatedKeyId TEXT,
  result TEXT,
  createdAt INTEGER NOT NULL,
  updatedAt INTEGER NOT NULL
);
CREATE INDEX jobs_due ON jobs (state, dueAt);
CREATE INDEX jobs_secret ON jobs (secretHash);
