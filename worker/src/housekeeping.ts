// Stuck jobs and clean-up, run before the due jobs on every cron tick.

import { deleteImages, finishJob, JobsEnv, releaseAccount, Row } from "../../web/functions/_lib/jobs";

export const STUCK_AFTER_MS = 15 * 60 * 1000;
export const ROTATED_ONLY_KEEP_MS = 30 * 24 * 3600 * 1000;
export const IMAGES_KEEP_MS = 2 * 24 * 3600 * 1000;
export const PAUSED_KEEP_MS = 30 * 24 * 3600 * 1000;
export const INTERRUPTED_NOTE = "Interrupted. Check TikTok before trying again.";
export const IG_INTERRUPTED_NOTE = "Interrupted. Check Instagram before trying again.";
const BATCH = 50;

/// A job that has been posting for too long: the worker stopped halfway. The post may or may not exist, so it is
/// never run again; the user is asked to check TikTok.
export async function settleStuck(env: JobsEnv, now: number): Promise<number> {
  const rows = await env.DB!
    .prepare("SELECT * FROM jobs WHERE state = 'posting' AND claimedAt IS NOT NULL AND claimedAt < ? LIMIT ?")
    .bind(now - STUCK_AFTER_MS, BATCH)
    .all<Row>();
  let n = 0;
  for (const row of rows.results) if (await finishJob(env, row, "pending", { note: row.platform === "instagram" ? IG_INTERRUPTED_NOTE : INTERRUPTED_NOTE }, now)) n++;
  return n;
}

export async function housekeeping(env: JobsEnv, now: number): Promise<void> {
  const db = env.DB!;
  // A token kept only for the Mac to collect, and never collected.
  await db
    .prepare("DELETE FROM account_tokens WHERE tokenCiphertext IS NULL AND rotatedCiphertext IS NOT NULL AND updatedAt < ?")
    .bind(now - ROTATED_ONLY_KEEP_MS)
    .run();
  // Paused jobs (license no longer valid) are cancelled 30 days after they were due; their token goes with them.
  const paused = await db
    .prepare("SELECT * FROM jobs WHERE state = 'paused' AND dueAt < ?1 LIMIT ?2")
    .bind(now - PAUSED_KEEP_MS, BATCH)
    .all<Row>();
  for (const row of paused.results) {
    const r = await db
      .prepare("UPDATE jobs SET state = 'cancelled', licenseCiphertext = NULL, licenseKeyId = NULL, updatedAt = ? WHERE id = ? AND state = 'paused'")
      .bind(now, row.id)
      .run();
    if (r.meta.changes !== 1) continue;
    await deleteImages(env, row);
    await releaseAccount(db, row.accountRef);
  }
  // Pictures of jobs that ended more than 2 days ago (pending ones keep theirs until then).
  const old = await db
    .prepare("SELECT * FROM jobs WHERE state IN ('done', 'failed', 'pending', 'cancelled') AND imageKeys != '[]' AND updatedAt < ? LIMIT ?")
    .bind(now - IMAGES_KEEP_MS, BATCH)
    .all<Row>();
  for (const row of old.results) {
    await deleteImages(env, row);
    await db.prepare("UPDATE jobs SET imageKeys = '[]' WHERE id = ?").bind(row.id).run();
  }
}
