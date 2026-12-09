// Scheduled posts: job storage in D1. One sealed (AES-GCM) refresh token per account lives in
// account_tokens, only while the account has a queued or posting job; jobs hold no token.
// The account reference is derived here (HMAC of license + platform + the platform's own user id),
// never chosen by the client. Nothing here logs tokens, secrets or captions. The caller checks the license first.

import { activeKeyId, KeyEnv, open, reseal, seal } from "./envelope";
import type { CounterStore } from "./core";
import { burstLimited, LimitEnv, readLimited } from "./limits";

export interface JobsEnv extends KeyEnv, LimitEnv {
  DB?: D1Database;
  POSTS: R2Bucket;
  /// Secret for deriving account references.
  SCHEDULE_REF_KEY?: string;
  /// Protects POST /admin/rotate-keys.
  ADMIN_SECRET?: string;
}

export const MAX_SCHEDULE_AHEAD_MS = 30 * 24 * 3600 * 1000;
export const MAX_SCHEDULE_PAST_MS = 5 * 60 * 1000;
export const MAX_IMAGES = 35;
export const MAX_INSTAGRAM_IMAGES = 20;
export const MAX_CAPTION = 2200;
export const SCHEDULED_UPLOADS_PER_HOUR = 120;
const MAX_UPLOAD_BYTES = 8 * 1024 * 1024;
const VISIBILITIES = ["PUBLIC_TO_EVERYONE", "MUTUAL_FOLLOW_FRIENDS", "SELF_ONLY"];

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const JOB_PATH = new RegExp(`^/jobs/(${UUID})(?:/(claim|done))?$`);
const JOB_IMAGE_PATH = new RegExp(`^/jobs/(${UUID})/images/(${UUID})\\.jpg$`);
const ACCOUNT_PATH = /^\/accounts\/([^/]{1,512})\/rotated$/;

export type Result = "done" | "failed" | "pending";

export interface Row {
  id: string;
  accountRef: string;
  platform: string;
  mode: string;
  visibility: string;
  caption: string;
  imageKeys: string;
  dueAt: number;
  state: string;
  secretHash: string;
  /// When the job went queued to posting (epoch ms). The worker decides when a long-posting job is stuck.
  claimedAt: number | null;
  result: string | null;
  createdAt: number;
  updatedAt: number;
  /// The license key, sealed (context license:<id>), so the worker can check it again at run time. NULL once the job is over.
  licenseCiphertext: string | null;
  licenseKeyId: string | null;
}

interface AccountRow {
  accountRef: string;
  platform: string;
  /// NULL once no job waits but a rotated token is still to be collected.
  tokenCiphertext: string | null;
  keyId: string | null;
  rotatedCiphertext: string | null;
  rotatedKeyId: string | null;
  accountSecretHash: string;
  /// When the sealed token was last written (a sign-in from the Mac, a refresh).
  updatedAt: number;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

function fail(status: number, message: string): Response {
  return json({ error: message }, status);
}

async function readJSON(req: Request): Promise<Record<string, unknown> | null> {
  try {
    const v = await req.json();
    return v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

function str(v: unknown, max = 2048): string | null {
  return typeof v === "string" && v.length > 0 && v.length <= max ? v : null;
}

export async function sha256Hex(text: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// Compares two strings without stopping at the first difference.
export function safeEqual(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

function newSecret(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/// HMAC-SHA256(SCHEDULE_REF_KEY, licenseHash:platform:openId), hex. Two licenses never share a reference.
export async function deriveRef(secret: string, licenseHash: string, platform: string, openId: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${licenseHash}:${platform}:${openId}`)));
  return [...mac].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// Asks the platform whose token this is. Null: the platform refused it. Throws when the platform is unreachable.
async function verifyAccount(platform: string, accessToken: string): Promise<string | null> {
  if (platform === "tiktok") {
    const res = await fetch("https://open.tiktokapis.com/v2/user/info/?fields=open_id", { headers: { Authorization: `Bearer ${accessToken}` } });
    if (!res.ok) return null;
    const j = (await res.json().catch(() => ({}))) as { data?: { user?: { open_id?: unknown } } };
    return str(j.data?.user?.open_id, 256);
  }
  const res = await fetch("https://graph.instagram.com/me?" + new URLSearchParams({ fields: "user_id" }), { headers: { Authorization: `Bearer ${accessToken}` } });
  if (!res.ok) return null;
  const j = (await res.json().catch(() => ({}))) as { user_id?: unknown; id?: unknown };
  return str(j.user_id !== undefined ? String(j.user_id) : j.id !== undefined ? String(j.id) : null, 256);
}

async function loadRow(db: D1Database, id: string): Promise<Row | null> {
  return db.prepare("SELECT * FROM jobs WHERE id = ?").bind(id).first<Row>();
}

async function loadAccount(db: D1Database, ref: string): Promise<AccountRow | null> {
  return db.prepare("SELECT * FROM account_tokens WHERE accountRef = ?").bind(ref).first<AccountRow>();
}

/// The job, if the request carries its secret. Wrong secret and missing job look the same.
async function ownedRow(req: Request, db: D1Database, id: string): Promise<Row | null> {
  const secret = str(req.headers.get("X-Job-Secret"), 256);
  if (!secret) return null;
  const row = await loadRow(db, id);
  const hash = await sha256Hex(secret);
  // Compare against a real hash even when the row is missing, so timing does not tell them apart.
  const ok = safeEqual(hash, row?.secretHash ?? "0".repeat(64));
  return row && ok ? row : null;
}

async function accountSecretOK(req: Request, acct: AccountRow | null): Promise<boolean> {
  const secret = str(req.headers.get("X-Account-Secret"), 256);
  if (!secret) return false;
  const same = safeEqual(await sha256Hex(secret), acct?.accountSecretHash ?? "0".repeat(64));
  return same && acct !== null;
}

function publicView(row: Row) {
  return {
    id: row.id, accountRef: row.accountRef, platform: row.platform, mode: row.mode, visibility: row.visibility,
    caption: row.caption, imageKeys: JSON.parse(row.imageKeys) as string[], dueAt: row.dueAt, state: row.state,
    result: row.result === null ? null : (JSON.parse(row.result) as unknown), createdAt: row.createdAt, updatedAt: row.updatedAt,
  };
}

export async function deleteImages(env: JobsEnv, row: Row): Promise<void> {
  const keys = JSON.parse(row.imageKeys) as string[];
  await Promise.all(keys.map((k) => env.POSTS.delete(k).catch(() => {})));
}

/// Custody ends with the last waiting job. The usable token is deleted when no job is queued, posting or paused;
/// a token the worker rotated stays (alone) until the Mac has collected it from GET /accounts/<ref>/rotated.
export async function releaseAccount(db: D1Database, ref: string): Promise<void> {
  const none = "NOT EXISTS (SELECT 1 FROM jobs WHERE accountRef = ?1 AND state IN ('queued', 'posting', 'paused'))";
  await db.batch([
    db.prepare(`UPDATE account_tokens SET tokenCiphertext = NULL, keyId = NULL WHERE accountRef = ?1 AND rotatedCiphertext IS NOT NULL AND ${none}`).bind(ref),
    db.prepare(`DELETE FROM account_tokens WHERE accountRef = ?1 AND rotatedCiphertext IS NULL AND ${none}`).bind(ref),
  ]);
}

/// Statement that puts the account's current token in its one sealed row. A new row gets a secret (returned once);
/// an existing row needs it, and refuses while a rotated token is waiting to be collected.
/// The caller has already had the platform confirm the account (verified access token, same license, same user id), so a missing
/// or wrong secret is a lost one: a new secret is issued and its hash replaces the old one.
async function accountStatement(req: Request, env: JobsEnv, db: D1Database, ref: string, platform: string, token: string, now: number): Promise<{ stmt: D1PreparedStatement; accountSecret?: string } | Response> {
  const existing = await loadAccount(db, ref);
  let sealed: { ciphertext: string; keyId: string };
  try {
    sealed = await seal(env, token, ref);
  } catch {
    return fail(503, "scheduling is not set up yet");
  }
  if (existing) {
    const known = await accountSecretOK(req, existing);
    const accountSecret = known ? undefined : newSecret();
    const newHash = accountSecret ? await sha256Hex(accountSecret) : existing.accountSecretHash;
    // Instagram: the Mac's own token keeps working, so a refreshed copy waiting in /rotated never blocks a job or forces a new sign-in.
    const blocking = platform !== "instagram";
    if (blocking && existing.rotatedCiphertext && accountSecret) {
      // Recovered secret: the rotated token is never handed to it. It is dropped (a row left with nothing usable is deleted),
      // and the app signs in again to get a fresh token.
      await db.batch([
        db.prepare("UPDATE account_tokens SET accountSecretHash = ?, rotatedCiphertext = NULL, rotatedKeyId = NULL WHERE accountRef = ?").bind(newHash, ref),
        db.prepare("DELETE FROM account_tokens WHERE accountRef = ? AND tokenCiphertext IS NULL").bind(ref),
      ]);
      const kept = await loadAccount(db, ref);
      return json({ error: "sign in again", signInAgain: true, ...(kept ? { accountSecret } : {}) }, 409);
    }
    if (blocking && existing.rotatedCiphertext) return json({ error: "collect the rotated token first", rotated: true }, 409);
    return {
      ...(accountSecret ? { accountSecret } : {}),
      stmt: db
        .prepare("UPDATE account_tokens SET tokenCiphertext = ?, keyId = ?, accountSecretHash = ?, updatedAt = ? WHERE accountRef = ?" + (blocking ? " AND rotatedCiphertext IS NULL" : ""))
        .bind(sealed.ciphertext, sealed.keyId, newHash, now, ref),
    };
  }
  const accountSecret = newSecret();
  return {
    accountSecret,
    stmt: db
      .prepare("INSERT INTO account_tokens (accountRef, platform, tokenCiphertext, keyId, accountSecretHash, updatedAt) VALUES (?, ?, ?, ?, ?, ?)")
      .bind(ref, platform, sealed.ciphertext, sealed.keyId, await sha256Hex(accountSecret), now),
  };
}

async function create(req: Request, env: JobsEnv, db: D1Database, now: number, licenseHash: string, licenseKey: string): Promise<Response> {
  const b = await readJSON(req);
  if (!b) return fail(400, "expected a JSON body");
  const id = str(b.jobID, 36);
  if (!id || !new RegExp(`^${UUID}$`).test(id)) return fail(400, "jobID must be a lowercase uuid");
  const platform = b.platform === "tiktok" || b.platform === "instagram" ? b.platform : null;
  const mode = b.mode === "direct" || b.mode === "drafts" ? b.mode : null;
  const visibility = typeof b.visibility === "string" && VISIBILITIES.includes(b.visibility) ? b.visibility : null;
  const caption = typeof b.caption === "string" && b.caption.length <= MAX_CAPTION ? b.caption : null;
  const token = str(b.refreshToken);
  // TikTok: user/info needs an access token. Instagram: the long-lived access token is the "refresh token".
  const accessToken = platform === "instagram" ? token : str(b.accessToken);
  // TikTok: the user id the app got from the sign-in, to be matched with what TikTok says about the access token.
  // This does not prove the refresh token is the same user's (that cannot be checked without rotating it); the
  // worker's open_id check on its first refresh is the real guard.
  const claimedOpenId = platform === "tiktok" ? str(b.openId, 256) : null;
  const dueAt = typeof b.dueAt === "number" && Number.isFinite(b.dueAt) ? Math.floor(b.dueAt) : null;
  const keys = Array.isArray(b.imageKeys) ? b.imageKeys : null;
  if (!platform || !mode || !visibility || caption === null || !token || !accessToken || (platform === "tiktok" && !claimedOpenId) || dueAt === null || !keys) {
    return fail(400, "platform, mode, visibility (PUBLIC_TO_EVERYONE, MUTUAL_FOLLOW_FRIENDS or SELF_ONLY), caption, refreshToken, accessToken, openId (TikTok), dueAt and imageKeys are required");
  }
  if (dueAt > now + MAX_SCHEDULE_AHEAD_MS) return fail(400, "dueAt is more than 30 days ahead");
  if (dueAt < now - MAX_SCHEDULE_PAST_MS) return fail(400, "dueAt is in the past");
  if (keys.length === 0 || keys.length > MAX_IMAGES) return fail(400, `imageKeys needs 1 to ${MAX_IMAGES} pictures`);
  if (platform === "instagram" && keys.length > MAX_INSTAGRAM_IMAGES) return fail(400, `Instagram takes at most ${MAX_INSTAGRAM_IMAGES} slides, so this post can't be scheduled`);
  const keyRe = new RegExp(`^scheduled/${id}/${UUID}\\.jpg$`);
  if (!keys.every((k) => typeof k === "string" && keyRe.test(k))) return fail(400, "imageKeys must be pictures uploaded for this job");
  for (const k of keys as string[]) if (!(await env.POSTS.head(k))) return fail(400, "a picture is not uploaded yet");
  if (!env.SCHEDULE_REF_KEY) return fail(503, "scheduling is not set up yet");
  if (await loadRow(db, id)) return fail(409, "job already exists");

  let openId: string | null;
  try {
    openId = await verifyAccount(platform, accessToken);
  } catch {
    return fail(502, "could not reach the platform to check the account");
  }
  if (!openId) return fail(400, "the platform did not accept this sign-in");
  if (platform === "tiktok" && openId !== claimedOpenId) return fail(400, "the sign-in tokens belong to different accounts");
  const accountRef = await deriveRef(env.SCHEDULE_REF_KEY, licenseHash, platform, openId);

  const account = await accountStatement(req, env, db, accountRef, platform, token, now);
  if (account instanceof Response) return account;
  const secret = newSecret();
  let sealedLicense: { ciphertext: string; keyId: string };
  try {
    sealedLicense = await seal(env, licenseKey, "license:" + id);
  } catch {
    return fail(503, "scheduling is not set up yet");
  }
  const jobStmt = db
    .prepare("INSERT INTO jobs (id, accountRef, platform, mode, visibility, caption, imageKeys, dueAt, state, secretHash, licenseCiphertext, licenseKeyId, createdAt, updatedAt) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?, ?, ?, ?, ?)")
    .bind(id, accountRef, platform, mode, visibility, caption, JSON.stringify(keys), dueAt, await sha256Hex(secret), sealedLicense.ciphertext, sealedLicense.keyId, now, now);
  try {
    // One transaction: the token row and the job exist together or not at all.
    await db.batch([account.stmt, jobStmt]);
  } catch {
    return fail(409, "job or account changed at the same time, try again");
  }
  return json({ jobID: id, secret, accountRef, ...(account.accountSecret ? { accountSecret: account.accountSecret } : {}) }, 201);
}

async function status(req: Request, db: D1Database, id: string): Promise<Response> {
  const row = await ownedRow(req, db, id);
  return row ? json(publicView(row)) : fail(404, "no such job");
}

async function cancel(req: Request, env: JobsEnv, db: D1Database, id: string, now: number): Promise<Response> {
  const row = await ownedRow(req, db, id);
  if (!row) return fail(404, "no such job");
  if (row.state === "posting") return fail(409, "the post is going out right now");
  if (row.state === "queued" || row.state === "pending" || row.state === "paused") {
    const r = await db.prepare("UPDATE jobs SET state = 'cancelled', licenseCiphertext = NULL, licenseKeyId = NULL, updatedAt = ? WHERE id = ? AND state IN ('queued', 'pending', 'paused')").bind(now, id).run();
    if (r.meta.changes !== 1) return fail(409, "the post is going out right now");
    await deleteImages(env, row);
    await releaseAccount(db, row.accountRef);
    return json({ state: "cancelled" });
  }
  return json({ state: row.state });
}

/// The lock: queued becomes posting for exactly one caller.
async function claim(req: Request, db: D1Database, id: string, now: number): Promise<Response> {
  const row = await ownedRow(req, db, id);
  if (!row) return fail(404, "no such job");
  const r = await db.prepare("UPDATE jobs SET state = 'posting', claimedAt = ?1, updatedAt = ?1 WHERE id = ?2 AND state = 'queued'").bind(now, id).run();
  return r.meta.changes === 1 ? json({ state: "posting" }) : fail(409, "job is not waiting");
}

/// Ends a posting job: records the outcome, drops the license copy, deletes the pictures unless the outcome is unsure,
/// and releases the account's token. False when the job was not posting (someone else finished it).
export async function finishJob(env: JobsEnv, row: Row, state: Result, result: unknown, now: number): Promise<boolean> {
  const db = env.DB!;
  const r = await db
    .prepare("UPDATE jobs SET state = ?, result = ?, licenseCiphertext = NULL, licenseKeyId = NULL, updatedAt = ? WHERE id = ? AND state = 'posting'")
    .bind(state, JSON.stringify(result), now, row.id)
    .run();
  if (r.meta.changes !== 1) return false;
  if (state !== "pending") await deleteImages(env, row);
  await releaseAccount(db, row.accountRef);
  return true;
}

async function done(req: Request, env: JobsEnv, db: D1Database, id: string, now: number): Promise<Response> {
  const row = await ownedRow(req, db, id);
  if (!row) return fail(404, "no such job");
  const b = await readJSON(req);
  if (!b) return fail(400, "expected a JSON body");
  const state = b.state === "done" || b.state === "failed" || b.state === "pending" ? (b.state as Result) : null;
  if (!state) return fail(400, "state must be done, failed or pending");
  if (JSON.stringify(b.result ?? null).length > 4000) return fail(400, "result is too long");
  if (!(await finishJob(env, row, state, b.result ?? null, now))) return fail(409, "job is not being posted");
  return json({ state });
}

/// GET /accounts/<ref>/rotated: the token the worker got, once. The app calls this before any refresh of its own.
async function rotated(req: Request, env: JobsEnv, db: D1Database, ref: string): Promise<Response> {
  const acct = await loadAccount(db, ref);
  if (!acct || !(await accountSecretOK(req, acct))) return fail(404, "no such account");
  if (!acct.rotatedCiphertext || !acct.rotatedKeyId) return json({});
  try {
    const token = await open(env, acct.rotatedCiphertext, acct.rotatedKeyId, ref);
    const cleared = await db
      .prepare("UPDATE account_tokens SET rotatedCiphertext = NULL, rotatedKeyId = NULL WHERE accountRef = ? AND rotatedCiphertext = ?")
      .bind(ref, acct.rotatedCiphertext)
      .run();
    if (cleared.meta.changes !== 1) return json({}); // someone else collected it
    // A row kept only for this token is no longer needed.
    await db.prepare("DELETE FROM account_tokens WHERE accountRef = ? AND tokenCiphertext IS NULL").bind(ref).run();
    return json({ rotatedToken: token });
  } catch {
    return fail(503, "scheduling is not set up yet");
  }
}

async function uploadImage(req: Request, env: JobsEnv, db: D1Database, jobID: string, name: string, counters: CounterStore, now: number): Promise<Response> {
  // Pictures are uploaded before the job is created; once it exists, only its owner may add to it.
  if ((await loadRow(db, jobID)) && !(await ownedRow(req, db, jobID))) return fail(404, "no such job");
  const type = (req.headers.get("Content-Type") ?? "").split(";")[0].trim().toLowerCase();
  if (type !== "image/jpeg") return fail(415, "JPEG only");
  if (Number(req.headers.get("Content-Length") ?? "0") > MAX_UPLOAD_BYTES) return fail(413, "too large (8 MB at most)");
  const ip = req.headers.get("CF-Connecting-IP") ?? "unknown";
  const rl = `rl/sched/${encodeURIComponent(ip)}/${Math.floor(now / 3_600_000)}`;
  if (await burstLimited(env.RL_SCHEDULED_UPLOAD, `sched/${ip}`)) return fail(429, "too many uploads, try again later");
  const used = await counters.get(rl);
  if (used >= SCHEDULED_UPLOADS_PER_HOUR) return fail(429, "too many uploads, try again later");
  const bytes = await readLimited(req, MAX_UPLOAD_BYTES);
  if (!bytes) return fail(413, "too large (8 MB at most)");
  if (!(bytes.length > 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff)) return fail(415, "JPEG only");
  const key = `scheduled/${jobID}/${name}.jpg`;
  if (await env.POSTS.head(key)) return fail(409, "already exists");
  await counters.set(rl, used + 1, 3600);
  await env.POSTS.put(key, bytes, { httpMetadata: { contentType: "image/jpeg" } });
  return json({ key }, 201);
}

/// Routes under /jobs and /accounts. The caller has already checked the license. Null: not one of ours.
export async function handleJobs(req: Request, url: URL, env: JobsEnv, counters: CounterStore, now: number, licenseHash: string, licenseKey = ""): Promise<Response | null> {
  const path = url.pathname;
  if (path !== "/jobs" && !path.startsWith("/jobs/") && !path.startsWith("/accounts/")) return null;
  if (!env.DB) return fail(503, "scheduling is not set up yet");
  const db = env.DB;

  if (path === "/jobs") return req.method === "POST" ? create(req, env, db, now, licenseHash, licenseKey) : fail(405, "method not allowed");

  const acc = ACCOUNT_PATH.exec(path);
  if (acc) {
    let ref: string;
    try { ref = decodeURIComponent(acc[1]); } catch { return fail(404, "no such account"); }
    if (ref.length > 256) return fail(404, "no such account");
    return req.method === "GET" ? rotated(req, env, db, ref) : fail(405, "method not allowed");
  }

  const img = JOB_IMAGE_PATH.exec(path);
  if (img) return req.method === "PUT" ? uploadImage(req, env, db, img[1], img[2], counters, now) : fail(405, "method not allowed");

  const m = JOB_PATH.exec(path);
  if (!m) return fail(404, "not found");
  const [, id, action] = m;
  if (!action) {
    if (req.method === "GET") return status(req, db, id);
    if (req.method === "DELETE") return cancel(req, env, db, id, now);
    return fail(405, "method not allowed");
  }
  if (req.method !== "POST") return fail(405, "method not allowed");
  return action === "claim" ? claim(req, db, id, now) : done(req, env, db, id, now);
}

/// TikTok replaces the refresh token on every refresh. When the Mac refreshes through the proxy and names
/// its account (reference + account secret), the account's one sealed token is replaced, so every job on it
/// uses the new one. Returns whether the row was updated. Never throws: the Mac's refresh must not fail because of this.
export async function syncRotation(env: JobsEnv, accountRef: string, accountSecret: string, newRefreshToken: string, now = Date.now()): Promise<boolean> {
  try {
    if (!env.DB) return false;
    const acct = await loadAccount(env.DB, accountRef);
    if (!acct || acct.platform !== "tiktok" || !acct.tokenCiphertext) return false;
    if (!safeEqual(await sha256Hex(accountSecret), acct.accountSecretHash)) return false;
    const sealed = await seal(env, newRefreshToken, accountRef);
    const r = await env.DB
      .prepare("UPDATE account_tokens SET tokenCiphertext = ?, keyId = ?, rotatedCiphertext = NULL, rotatedKeyId = NULL, updatedAt = ? WHERE accountRef = ? AND tokenCiphertext IS NOT NULL")
      .bind(sealed.ciphertext, sealed.keyId, now, accountRef)
      .run();
    return r.meta.changes === 1;
  } catch {
    return false;
  }
}

/// For the worker: refreshes an account's token once and returns what `doRefresh` gave back, so every due job of
/// that account uses the same new access token. The new refresh token becomes the account's copy and is held for the
/// Mac to collect. The write only replaces the ciphertext it read (retried once if the row changed meanwhile); if that
/// fails twice or the token was released meanwhile, the new refresh token is still saved as the rotated copy, because
/// TikTok has already invalidated the old one. Throws only when the account row is gone (then the token cannot be kept).
/// Returns null when the account has no usable token (nothing waiting). Never log what it returns.
export async function refreshAccount<T extends { refreshToken: string }>(env: JobsEnv, accountRef: string, doRefresh: (refreshToken: string) => Promise<T>, now = Date.now()): Promise<T | null> {
  const db = env.DB!;
  const first = await loadAccount(db, accountRef);
  if (!first?.tokenCiphertext || !first.keyId) return null;
  const out = await doRefresh(await open(env, first.tokenCiphertext, first.keyId, accountRef));
  const sealed = await seal(env, out.refreshToken, accountRef);
  let seen: AccountRow | null = first;
  for (let attempt = 0; attempt < 2 && seen?.tokenCiphertext; attempt++) {
    const r = await db
      .prepare("UPDATE account_tokens SET tokenCiphertext = ?1, keyId = ?2, rotatedCiphertext = ?1, rotatedKeyId = ?2, updatedAt = ?3 WHERE accountRef = ?4 AND tokenCiphertext = ?5")
      .bind(sealed.ciphertext, sealed.keyId, now, accountRef, seen.tokenCiphertext)
      .run();
    if (r.meta.changes === 1) return out;
    seen = await loadAccount(db, accountRef);
  }
  // Last resort: whatever the row holds now, the new token is the only valid one. Keep it as the rotated copy, and as the
  // usable one too while the row still has one.
  const last = await db
    .prepare("UPDATE account_tokens SET tokenCiphertext = CASE WHEN tokenCiphertext IS NULL THEN NULL ELSE ?1 END, keyId = CASE WHEN tokenCiphertext IS NULL THEN NULL ELSE ?2 END, rotatedCiphertext = ?1, rotatedKeyId = ?2, updatedAt = ?3 WHERE accountRef = ?4")
    .bind(sealed.ciphertext, sealed.keyId, now, accountRef)
    .run();
  if (last.meta.changes !== 1) throw new Error("the account row is gone, the new refresh token could not be kept");
  return out;
}

/// For the worker, Instagram: the account's sealed token as it is, and when it was last written (a new sign-in from the Mac or a
/// refresh). Null when nothing usable is held. A refreshed Instagram token is stored as the usable token and
/// also offered through /rotated. Never log what it returns.
export async function readAccountToken(env: JobsEnv, accountRef: string): Promise<{ token: string; updatedAt: number } | null> {
  const acct = await loadAccount(env.DB!, accountRef);
  if (!acct?.tokenCiphertext || !acct.keyId) return null;
  return { token: await open(env, acct.tokenCiphertext, acct.keyId, accountRef), updatedAt: acct.updatedAt };
}

async function rotateRow(env: JobsEnv, ref: string, toKeyId: string): Promise<void> {
  const db = env.DB!;
  for (let attempt = 0; attempt < 2; attempt++) {
    const r = await loadAccount(db, ref);
    if (!r) return;
    const main = r.tokenCiphertext && r.keyId ? await reseal(env, r.tokenCiphertext, r.keyId, toKeyId, ref) : null;
    const rot = r.rotatedCiphertext && r.rotatedKeyId ? await reseal(env, r.rotatedCiphertext, r.rotatedKeyId, toKeyId, ref) : null;
    const res = await db
      .prepare("UPDATE account_tokens SET tokenCiphertext = ?, keyId = ?, rotatedCiphertext = ?, rotatedKeyId = ? WHERE accountRef = ? AND tokenCiphertext IS ? AND rotatedCiphertext IS ?")
      .bind(main?.ciphertext ?? null, main?.keyId ?? null, rot?.ciphertext ?? null, rot?.keyId ?? null, ref, r.tokenCiphertext, r.rotatedCiphertext)
      .run();
    if (res.meta.changes === 1) return;
  }
  throw new Error("row kept changing during key rotation");
}

/// Key rotation: re-seals every stored token under `toKeyId` (set SCHEDULE_KEY_<toKeyId> first). Returns the row count.
/// Reached through POST /admin/rotate-keys.
export async function rotateKeys(env: JobsEnv, toKeyId = activeKeyId(env)): Promise<number> {
  const rows = await env.DB!
    .prepare("SELECT accountRef FROM account_tokens WHERE (keyId IS NOT NULL AND keyId != ?1) OR (rotatedKeyId IS NOT NULL AND rotatedKeyId != ?1)")
    .bind(toKeyId)
    .all<{ accountRef: string }>();
  for (const r of rows.results) await rotateRow(env, r.accountRef, toKeyId);
  return rows.results.length;
}

/// POST /admin/rotate-keys with X-Admin-Secret (ADMIN_SECRET). Body: optional {toKeyId}. No ADMIN_SECRET set: the route does not exist.
/// Whether the request carries the admin secret (X-Admin-Secret).
export async function adminAllowed(req: Request, env: { ADMIN_SECRET?: string }): Promise<boolean> {
  const given = req.headers.get("X-Admin-Secret");
  if (!env.ADMIN_SECRET || !given) return false;
  return safeEqual(await sha256Hex(given), await sha256Hex(env.ADMIN_SECRET));
}

export async function adminRotate(req: Request, env: JobsEnv): Promise<Response> {
  if (!env.DB || req.method !== "POST") return fail(404, "not found");
  if (!(await adminAllowed(req, env))) return fail(404, "not found");
  const b = (await readJSON(req)) ?? {};
  try {
    return json({ rotated: await rotateKeys(env, typeof b.toKeyId === "string" ? b.toKeyId : undefined) });
  } catch {
    return fail(500, "rotation did not finish; run it again");
  }
}
