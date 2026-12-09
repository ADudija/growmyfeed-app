-- Jobs can be paused (license no longer valid at run time), and the worker needs the license key then:
-- it is kept sealed (AES-GCM, context license:<job id>) only until the job is over. SQLite cannot change a CHECK, so the table is rebuilt.
CREATE TABLE jobs_new (
  id TEXT PRIMARY KEY,
  accountRef TEXT NOT NULL,
  platform TEXT NOT NULL CHECK (platform IN ('tiktok', 'instagram')),
  mode TEXT NOT NULL CHECK (mode IN ('direct', 'drafts')),
  visibility TEXT NOT NULL,
  caption TEXT NOT NULL,
  imageKeys TEXT NOT NULL,
  dueAt INTEGER NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('queued', 'posting', 'done', 'failed', 'pending', 'cancelled', 'paused')),
  secretHash TEXT NOT NULL,
  result TEXT,
  createdAt INTEGER NOT NULL,
  updatedAt INTEGER NOT NULL,
  claimedAt INTEGER,
  licenseCiphertext TEXT,
  licenseKeyId TEXT
);
INSERT INTO jobs_new (id, accountRef, platform, mode, visibility, caption, imageKeys, dueAt, state, secretHash, result, createdAt, updatedAt, claimedAt)
  SELECT id, accountRef, platform, mode, visibility, caption, imageKeys, dueAt, state, secretHash, result, createdAt, updatedAt, claimedAt FROM jobs;
DROP TABLE jobs;
ALTER TABLE jobs_new RENAME TO jobs;
CREATE INDEX jobs_due ON jobs (state, dueAt);
CREATE INDEX jobs_secret ON jobs (secretHash);
