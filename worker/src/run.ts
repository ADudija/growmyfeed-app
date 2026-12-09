// The every-minute run: pick due TikTok and Instagram jobs, claim each one, refresh each account's token once, post, record.
// Nothing here logs tokens, license keys or captions.

import { cacheCounters, CounterStore, Env, licenseOK } from "../../web/functions/_lib/core";
import { open } from "../../web/functions/_lib/envelope";
import { deleteImages, deriveRef, finishJob, readAccountToken, refreshAccount, releaseAccount, Row, sha256Hex } from "../../web/functions/_lib/jobs";
import { housekeeping, settleStuck } from "./housekeeping";
import { IG_CALL_TIMEOUT_MS, postCarousel } from "./instagram";
import { CALL_TIMEOUT_MS, postPhotos, realTiming, Timing } from "./tiktok";

export interface WorkerEnv extends Env {
  /// Where TikTok fetches the pictures from. Must be the URL prefix verified in the TikTok portal.
  PUBLIC_ORIGIN?: string;
  /// At most this many jobs per run (default 5).
  MAX_JOBS_PER_RUN?: string;
}

export interface RunDeps {
  now?: () => number;
  timing?: Timing;
  counters?: CounterStore;
}

export const DEFAULT_MAX_JOBS = 5;
/// A paused job is looked at again at most this often.
export const PAUSED_RECHECK_MS = 5 * 60 * 1000;
export const UNKNOWN_NOTE = "Something went wrong while posting. Check TikTok before trying again.";
export const IG_UNKNOWN_NOTE = "Something went wrong while posting. Check Instagram before trying again.";
export const SIGNED_OUT_NOTE = "GrowMyFeed lost its access to this TikTok account. Open GrowMyFeed and connect it again.";
export const UNREACHABLE_NOTE = "Couldn't reach TikTok, nothing was posted.";
export const IG_SIGNED_OUT_NOTE = "GrowMyFeed lost its access to this Instagram account. Open GrowMyFeed and connect it again.";
export const IG_UNREACHABLE_NOTE = "Couldn't reach Instagram, nothing was posted.";
/// An Instagram token lasts 60 days and can be refreshed once it is a day old: the worker refreshes at 53 days (7 left).
export const IG_REFRESH_AFTER_MS = 53 * 24 * 3600 * 1000;
export const LATE_NOTE = "Not posted: your licence wasn't active at the scheduled time.";
/// A paused job whose license comes back later than this after its due time is cancelled instead of posted.
export const LATE_AFTER_MS = 60 * 60 * 1000;
/// Paused jobs looked at per run, so they can never crowd out queued ones.
export const PAUSED_PER_RUN = 3;

interface Fresh {
  accessToken: string;
  refreshToken: string;
  /// Instagram: the account's user id as Instagram reports it for this token.
  userId?: string;
}

/// TikTok refused the token (sign in again) versus could not be asked (nothing known, nothing posted).
class RefreshError extends Error {
  constructor(readonly refused: boolean) { super("refresh failed"); }
}

async function tiktokRefresh(env: WorkerEnv, refreshToken: string, expect: { ref: string; licenseHash: string }): Promise<Fresh> {
  let res: Response;
  try {
    res = await fetch("https://open.tiktokapis.com/v2/oauth/token/", {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded", "Cache-Control": "no-cache" },
      body: new URLSearchParams({ client_key: env.TIKTOK_CLIENT_KEY!, client_secret: env.TIKTOK_CLIENT_SECRET!, grant_type: "refresh_token", refresh_token: refreshToken }).toString(),
      signal: AbortSignal.timeout(CALL_TIMEOUT_MS),
    });
  } catch {
    throw new RefreshError(false);
  }
  if (res.status >= 500) throw new RefreshError(false);
  const j = (await res.json().catch(() => ({}))) as { access_token?: unknown; refresh_token?: unknown; open_id?: unknown };
  if (!res.ok || typeof j.access_token !== "string" || typeof j.refresh_token !== "string") throw new RefreshError(true);
  // The sealed refresh token must belong to the account the job names.
  if (typeof j.open_id !== "string" || (await deriveRef(env.SCHEDULE_REF_KEY ?? "", expect.licenseHash, "tiktok", j.open_id)) !== expect.ref) {
    throw new RefreshError(true);
  }
  return { accessToken: j.access_token, refreshToken: j.refresh_token };
}

/// The long-lived Instagram token is its own refresh token. Instagram's docs do not promise the old token stays valid after a
/// refresh, so a refreshed token is stored as the account's usable token and also offered to the Mac through /rotated (the Mac
/// should adopt it when present). The sealed copy is only rewritten
/// when it is refreshed (53+ days old). Either way /me must name the account the job belongs to.
async function instagramFresh(env: WorkerEnv, accountRef: string, expect: { ref: string; licenseHash: string }, now: number): Promise<Fresh | null> {
  const held = await readAccountToken(env, accountRef);
  if (!held) return null;
  const refreshIt = async (token: string): Promise<Fresh> => {
    let res: Response;
    try {
      res = await fetch("https://graph.instagram.com/refresh_access_token?" + new URLSearchParams({ grant_type: "ig_refresh_token", access_token: token }).toString(), { signal: AbortSignal.timeout(IG_CALL_TIMEOUT_MS) });
    } catch {
      throw new RefreshError(false);
    }
    if (res.status >= 500) throw new RefreshError(false);
    const j = (await res.json().catch(() => ({}))) as { access_token?: unknown };
    if (!res.ok || typeof j.access_token !== "string") throw new RefreshError(true);
    return { accessToken: j.access_token, refreshToken: j.access_token };
  };
  let fresh: Fresh | null;
  if (now - held.updatedAt >= IG_REFRESH_AFTER_MS) fresh = await refreshAccount(env, accountRef, refreshIt, now);
  else fresh = { accessToken: held.token, refreshToken: held.token };
  if (!fresh) return null;
  let me: Response;
  try {
    me = await fetch("https://graph.instagram.com/me?" + new URLSearchParams({ fields: "user_id" }).toString(), {
      headers: { Authorization: `Bearer ${fresh.accessToken}` }, signal: AbortSignal.timeout(IG_CALL_TIMEOUT_MS),
    });
  } catch {
    throw new RefreshError(false);
  }
  if (me.status >= 500) throw new RefreshError(false);
  const j = (await me.json().catch(() => ({}))) as { user_id?: unknown; id?: unknown };
  const id = j.user_id !== undefined ? String(j.user_id) : j.id !== undefined ? String(j.id) : "";
  if (!me.ok || !id || (await deriveRef(env.SCHEDULE_REF_KEY ?? "", expect.licenseHash, "instagram", id)) !== expect.ref) throw new RefreshError(true);
  return { ...fresh, userId: id };
}

async function pause(env: WorkerEnv, row: Row, now: number): Promise<void> {
  await env.DB!.prepare("UPDATE jobs SET state = 'paused', updatedAt = ? WHERE id = ? AND state IN ('queued', 'paused')").bind(now, row.id).run();
}

/// A paused job must not post long after its time: cancel it, say why, and end custody.
async function cancelLate(env: WorkerEnv, row: Row, now: number): Promise<void> {
  const r = await env.DB!
    .prepare("UPDATE jobs SET state = 'cancelled', result = ?, licenseCiphertext = NULL, licenseKeyId = NULL, updatedAt = ? WHERE id = ? AND state = 'paused'")
    .bind(JSON.stringify({ note: LATE_NOTE }), now, row.id)
    .run();
  if (r.meta.changes !== 1) return;
  await deleteImages(env, row);
  await releaseAccount(env.DB!, row.accountRef);
}

async function claim(env: WorkerEnv, row: Row, now: number): Promise<boolean> {
  const r = await env.DB!
    .prepare("UPDATE jobs SET state = 'posting', claimedAt = ?1, updatedAt = ?1 WHERE id = ?2 AND state IN ('queued', 'paused')")
    .bind(now, row.id)
    .run();
  return r.meta.changes === 1;
}

type Refreshes = Map<string, Promise<Fresh | null>>;

async function runJob(env: WorkerEnv, row: Row, refreshes: Refreshes, deps: Required<RunDeps>): Promise<void> {
  const now = deps.now();
  let licenseKey: string | null = null;
  if (row.licenseCiphertext && row.licenseKeyId) {
    try {
      licenseKey = await open(env, row.licenseCiphertext, row.licenseKeyId, "license:" + row.id);
    } catch {
      licenseKey = null;
    }
  }
  // Not valid any more (or not checkable): the job waits, it does not run.
  // Each job has its own "address" for the wrong-key counter, so rechecks of paused jobs never use up anyone else's allowance.
  if (!licenseKey || (await licenseOK(env, licenseKey, deps.counters, "worker:" + row.id, now, null, false)) !== true) return pause(env, row, now);
  if (row.state === "paused" && now > row.dueAt + LATE_AFTER_MS) return cancelLate(env, row, now);
  if (!(await claim(env, row, now))) return; // the Mac took it, or it was cancelled

  try {
    const licenseHash = await sha256Hex(licenseKey.toUpperCase());
    if (!refreshes.has(row.accountRef)) {
      const expect = { ref: row.accountRef, licenseHash };
      refreshes.set(row.accountRef, row.platform === "instagram"
        ? instagramFresh(env, row.accountRef, expect, deps.now())
        : refreshAccount(env, row.accountRef, (t) => tiktokRefresh(env, t, expect), deps.now()));
    }
    // Either way nothing was sent to the platform's posting API, so nothing was posted.
    const ig = row.platform === "instagram";
    let fresh: Fresh | null;
    let note = ig ? IG_SIGNED_OUT_NOTE : SIGNED_OUT_NOTE;
    try {
      fresh = await refreshes.get(row.accountRef)!;
    } catch (e) {
      fresh = null;
      if (e instanceof RefreshError && !e.refused) note = ig ? IG_UNREACHABLE_NOTE : UNREACHABLE_NOTE;
    }
    if (!fresh) {
      await finishJob(env, row, "failed", { note }, deps.now());
      return;
    }
    const origin = (env.PUBLIC_ORIGIN ?? "https://growmyfeed-auth.pages.dev").replace(/\/+$/, "");
    const urls = (JSON.parse(row.imageKeys) as string[]).map((k) => `${origin}/i/${k}`);
    const out = ig
      ? await postCarousel(fresh.accessToken, fresh.userId ?? "me", row.caption, urls, deps.timing)
      : await postPhotos(fresh.accessToken, row.caption.split("\n")[0], row.caption, urls, row.mode as "direct" | "drafts", row.visibility, deps.timing);
    await finishJob(env, row, out.state, { note: out.note, ...(out.publishId ? { publishId: out.publishId } : {}), ...(out.inbox ? { inbox: true } : {}) }, deps.now());
  } catch {
    // Whatever happened, a post may exist: never run it again.
    await finishJob(env, row, "pending", { note: row.platform === "instagram" ? IG_UNKNOWN_NOTE : UNKNOWN_NOTE }, deps.now()).catch(() => false);
  }
}

/// One cron tick. Returns how many jobs it picked up.
export async function runScheduled(env: WorkerEnv, deps: RunDeps = {}): Promise<number> {
  if (!env.DB) return 0;
  const d: Required<RunDeps> = { now: deps.now ?? Date.now, timing: deps.timing ?? realTiming, counters: deps.counters ?? cacheCounters };
  const now = d.now();
  await settleStuck(env, now).catch(() => 0);
  await housekeeping(env, now).catch(() => {});
  const max = Math.max(1, Math.min(20, Number(env.MAX_JOBS_PER_RUN) || DEFAULT_MAX_JOBS));
  const queued = await env.DB
    .prepare("SELECT * FROM jobs WHERE platform IN ('tiktok', 'instagram') AND state = 'queued' AND dueAt <= ?1 ORDER BY dueAt LIMIT ?2")
    .bind(now, max)
    .all<Row>();
  // Paused rechecks have a small budget of their own; the least recently looked at come first.
  const paused = await env.DB
    .prepare("SELECT * FROM jobs WHERE platform IN ('tiktok', 'instagram') AND state = 'paused' AND dueAt <= ?1 AND updatedAt <= ?2 ORDER BY updatedAt LIMIT ?3")
    .bind(now, now - PAUSED_RECHECK_MS, PAUSED_PER_RUN)
    .all<Row>();
  const rows = [...queued.results, ...paused.results];
  const refreshes: Refreshes = new Map();
  await Promise.all(rows.map((row) => runJob(env, row, refreshes, d).catch(() => {})));
  return rows.length;
}
