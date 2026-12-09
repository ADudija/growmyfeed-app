// GrowMyFeed API: sign-in for TikTok and Instagram with GrowMyFeed's own apps, and a short-lived
// place for slide pictures. No tokens, codes or secrets are ever logged.

import { handleFeedback, listFeedback } from "./feedback";
import { adminAllowed, adminRotate, handleJobs, JobsEnv, syncRotation } from "./jobs";
import { burstLimited, readLimited } from "./limits";

export interface Env extends JobsEnv {
  POSTS: R2Bucket;
  TIKTOK_CLIENT_KEY?: string;
  TIKTOK_CLIENT_SECRET?: string;
  IG_APP_ID?: string;
  IG_APP_SECRET?: string;
  /// Comma-separated license keys accepted besides the test key.
  LICENSE_ALLOWLIST?: string;
  ALLOW_TEST_LICENSE?: string;
  /// "1": Dodo licenses also need X-License-Instance (the Mac's activation). Unset: a missing one is accepted (0.1.0 clients).
  REQUIRE_LICENSE_INSTANCE?: string;
  /// Dodo Payments host for license checks, e.g. https://live.dodopayments.com. Unset: only the allowlist works.
  DODO_LICENSE_BASE?: string;
  TIKTOK_VERIFY_FILE?: string;
  TIKTOK_VERIFY_CONTENT?: string;
}

type Platform = "tiktok" | "instagram";

export const MAX_UPLOAD_BYTES = 8 * 1024 * 1024;
export const UPLOADS_PER_HOUR = 35;
const TIKTOK_SCOPES = "user.info.basic,video.upload,video.publish,video.list";
const IG_SCOPES = "instagram_business_basic,instagram_business_content_publish,instagram_business_manage_insights";
const UPLOAD_PATH = /^\/upload\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jpg$/;
const IMAGE_PATH = /^\/i\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jpg$/;
const SCHEDULED_IMAGE_PATH = /^\/i\/(scheduled\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jpg$/;
const OAUTH_PATH = /^\/oauth\/(tiktok|instagram)\/(start|callback|token|refresh)$/;

/// The counter store. The Cache API in production; tests pass their own.
export interface CounterStore {
  get(key: string): Promise<number>;
  set(key: string, value: number, ttlSeconds: number): Promise<void>;
}

export const cacheCounters: CounterStore = {
  async get(key) {
    const hit = await caches.default.match(new Request(`https://counters.invalid/${key}`));
    return hit ? Number(await hit.text()) || 0 : 0;
  },
  async set(key, value, ttl) {
    await caches.default.put(
      new Request(`https://counters.invalid/${key}`),
      new Response(String(value), { headers: { "Cache-Control": `max-age=${ttl}` } }),
    );
  },
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

function fail(status: number, message: string): Response {
  return json({ error: message }, status);
}

export const TEST_LICENSE = "GMF-TEST-TEST-TEST";

const LICENSE_OK_TTL = 600;
const LICENSE_NO_TTL = 60;
export const LICENSE_MISSES_PER_WINDOW = 20;
const LICENSE_WINDOW_SECONDS = 600;

async function sha256Hex(text: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// Whether this license key may use the server: the allowlist and test key first, then Dodo's validate
/// endpoint (public, no API key). Answers are cached briefly; an unreachable Dodo counts as "no" and is not cached.
///
/// With an activation instance id, Dodo is asked about that Mac's seat, so a key shared without its activation fails.
/// Without one it is accepted unless REQUIRE_LICENSE_INSTANCE=1 and enforceInstance (the worker passes false:
/// its jobs were checked with the Mac's instance when they were created).
export async function licenseOK(env: Env, key: string | null, counters: CounterStore = cacheCounters, ip = "unknown", now = Date.now(), instance: string | null = null, enforceInstance = true): Promise<boolean | "limited"> {
  if (!key) return false;
  const trimmed = key.replace(/\s+/g, "");
  if (!trimmed) return false;
  const k = trimmed.toUpperCase();
  // The public test key only works where ALLOW_TEST_LICENSE=1 (local/dev); never set it in production.
  if (k === TEST_LICENSE) return env.ALLOW_TEST_LICENSE === "1";
  if ((env.LICENSE_ALLOWLIST ?? "").split(",").map((x) => x.trim().toUpperCase()).filter(Boolean).includes(k)) return true;
  const base = env.DODO_LICENSE_BASE?.replace(/\/+$/, "");
  if (!base || trimmed.length > 200) return false;
  const inst = instance?.trim() || null;
  if (inst && inst.length > 200) return false;
  if (!inst && enforceInstance && env.REQUIRE_LICENSE_INSTANCE === "1") return false;

  const cacheKey = "license-" + (await sha256Hex(inst ? trimmed + "\n" + inst : trimmed));
  const cached = await counters.get(cacheKey).catch(() => 0);
  if (cached === 1) return true;
  // Misses per IP are capped before Dodo is asked, so the server can't be used to guess keys.
  const rlKey = `rl/lic/${encodeURIComponent(ip)}/${Math.floor(now / (LICENSE_WINDOW_SECONDS * 1000))}`;
  if (await burstLimited(env.RL_LICENSE, `lic/${ip}`)) return "limited";
  const misses = await counters.get(rlKey).catch(() => 0);
  if (misses >= LICENSE_MISSES_PER_WINDOW) return "limited";
  const miss = async () => { await counters.set(rlKey, misses + 1, LICENSE_WINDOW_SECONDS).catch(() => {}); return false as const; };
  if (cached) return miss();
  try {
    const res = await fetch(base + "/licenses/validate", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(inst ? { license_key: trimmed, license_key_instance_id: inst } : { license_key: trimmed }),
    });
    if (res.ok) {
      const j = (await res.json().catch(() => ({}))) as { valid?: unknown };
      const valid = j.valid === true;
      await counters.set(cacheKey, valid ? 1 : 2, valid ? LICENSE_OK_TTL : LICENSE_NO_TTL).catch(() => {});
      return valid ? true : miss();
    }
    if (res.status === 404 || res.status === 403) await counters.set(cacheKey, 2, LICENSE_NO_TTL).catch(() => {});
  } catch {
    // Dodo unreachable: refuse this call, ask again next time.
  }
  return miss();
}

async function checkLicense(req: Request, env: Env, counters: CounterStore): Promise<Response | null> {
  const r = await licenseOK(env, req.headers.get("X-License-Key"), counters, req.headers.get("CF-Connecting-IP") ?? "unknown", Date.now(), req.headers.get("X-License-Instance"));
  if (r === "limited") return fail(429, "too many wrong license keys, try again in a few minutes");
  return r ? null : noLicense();
}

function noLicense(): Response {
  return fail(402, "A GrowMyFeed license is needed for this. Check your license key in Settings.");
}

function configured(env: Env, p: Platform): boolean {
  return p === "tiktok" ? !!(env.TIKTOK_CLIENT_KEY && env.TIKTOK_CLIENT_SECRET) : !!(env.IG_APP_ID && env.IG_APP_SECRET);
}

function redirectURI(origin: string, p: Platform): string {
  return `${origin}/oauth/${p}/callback`;
}

function form(items: Record<string, string>): string {
  return new URLSearchParams(items).toString();
}

async function readJSON(req: Request): Promise<Record<string, unknown> | null> {
  try {
    const v = await req.json();
    return v && typeof v === "object" ? (v as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

function str(v: unknown, max = 2048): string | null {
  return typeof v === "string" && v.length > 0 && v.length <= max ? v : null;
}

function start(url: URL, env: Env, p: Platform): Response {
  const state = str(url.searchParams.get("state"), 256);
  const challenge = str(url.searchParams.get("challenge"), 256);
  if (!state || !challenge) return fail(400, "state and challenge are required");
  const redirect = redirectURI(url.origin, p);
  let target: URL;
  if (p === "tiktok") {
    target = new URL("https://www.tiktok.com/v2/auth/authorize/");
    target.search = form({
      client_key: env.TIKTOK_CLIENT_KEY!, scope: TIKTOK_SCOPES, response_type: "code", redirect_uri: redirect,
      state, code_challenge: challenge, code_challenge_method: "S256",
    });
  } else {
    target = new URL("https://www.instagram.com/oauth/authorize");
    target.search = form({
      client_id: env.IG_APP_ID!, redirect_uri: redirect, response_type: "code", scope: IG_SCOPES, state,
    });
  }
  return Response.redirect(target.toString(), 302);
}

/// The platform sent the user back here; pass the result on to the app.
function callback(url: URL, p: Platform): Response {
  const back = new URL(`growmyfeed://oauth/${p}`);
  for (const k of ["code", "state", "error", "error_description"]) {
    const v = url.searchParams.get(k);
    if (v) back.searchParams.set(k, v.slice(0, 2048));
  }
  return new Response(null, { status: 302, headers: { Location: back.toString() } });
}

function tokenResult(access: string, refresh: string | null, expiresIn: number, userID: string) {
  return json({ access_token: access, refresh_token: refresh ?? undefined, expires_in: expiresIn, user_id: userID });
}

async function tiktokToken(body: Record<string, string>, env: Env, fallbackUser = ""): Promise<Response> {
  const res = await fetch("https://open.tiktokapis.com/v2/oauth/token/", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded", "Cache-Control": "no-cache" },
    body: form({ client_key: env.TIKTOK_CLIENT_KEY!, client_secret: env.TIKTOK_CLIENT_SECRET!, ...body }),
  });
  const j = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  if (!res.ok || typeof j.access_token !== "string") {
    return fail(502, String(j.error_description ?? j.error ?? "TikTok did not accept the sign-in"));
  }
  return tokenResult(j.access_token, (j.refresh_token as string) ?? null, Number(j.expires_in) || 7200, String(j.open_id ?? fallbackUser));
}

async function instagramToken(code: string, origin: string, env: Env): Promise<Response> {
  const short = await fetch("https://api.instagram.com/oauth/access_token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: form({
      client_id: env.IG_APP_ID!, client_secret: env.IG_APP_SECRET!, grant_type: "authorization_code",
      redirect_uri: redirectURI(origin, "instagram"), code,
    }),
  });
  const sj = (await short.json().catch(() => ({}))) as Record<string, unknown>;
  const row = (Array.isArray(sj.data) ? (sj.data[0] as Record<string, unknown>) : sj) ?? {};
  if (!short.ok || typeof row.access_token !== "string") {
    return fail(502, String(sj.error_message ?? (sj.error as { message?: string } | undefined)?.message ?? "Instagram did not accept the sign-in"));
  }
  const long = await fetch(
    "https://graph.instagram.com/access_token?" + form({ grant_type: "ig_exchange_token", client_secret: env.IG_APP_SECRET!, access_token: row.access_token }),
  );
  const lj = (await long.json().catch(() => ({}))) as Record<string, unknown>;
  if (!long.ok || typeof lj.access_token !== "string") {
    return fail(502, String((lj.error as { message?: string } | undefined)?.message ?? "Instagram did not accept the sign-in"));
  }
  return tokenResult(lj.access_token, null, Number(lj.expires_in) || 5_184_000, String(row.user_id ?? ""));
}

async function instagramRefresh(accessToken: string): Promise<Response> {
  const res = await fetch("https://graph.instagram.com/refresh_access_token?" + form({ grant_type: "ig_refresh_token", access_token: accessToken }));
  const j = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  if (!res.ok || typeof j.access_token !== "string") {
    return fail(502, String((j.error as { message?: string } | undefined)?.message ?? "Instagram needs you to connect again"));
  }
  return tokenResult(j.access_token, null, Number(j.expires_in) || 5_184_000, "");
}

async function oauthPost(req: Request, url: URL, env: Env, p: Platform, action: "token" | "refresh", counters: CounterStore): Promise<Response> {
  const denied = await checkLicense(req, env, counters);
  if (denied) return denied;
  const body = await readJSON(req);
  if (!body) return fail(400, "expected a JSON body");
  if (action === "token") {
    let code = str(body.code);
    if (!code) return fail(400, "code is required");
    if (code.endsWith("#_")) code = code.slice(0, -2);
    if (p === "instagram") return instagramToken(code, url.origin, env);
    const verifier = str(body.code_verifier, 256);
    if (!verifier) return fail(400, "code_verifier is required");
    return tiktokToken({ code, grant_type: "authorization_code", redirect_uri: redirectURI(url.origin, p), code_verifier: verifier }, env);
  }
  // For Instagram the "refresh token" is the long-lived access token itself.
  const refresh = str(body.refresh_token);
  if (!refresh) return fail(400, "refresh_token is required");
  if (p === "instagram") return instagramRefresh(refresh);
  const res = await tiktokToken({ grant_type: "refresh_token", refresh_token: refresh }, env);
  // Scheduled posts keep one sealed copy of the account's refresh token: keep it in step with the new one.
  const accountRef = str(body.accountRef, 256);
  const accountSecret = str(body.accountSecret, 256);
  if (res.ok && accountRef && accountSecret) {
    const fresh = (await res.clone().json().catch(() => ({}))) as { refresh_token?: unknown };
    if (typeof fresh.refresh_token === "string") await syncRotation(env, accountRef, accountSecret, fresh.refresh_token);
  }
  return res;
}

function startsWithJPEG(b: Uint8Array): boolean {
  return b.length > 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff;
}

async function upload(req: Request, url: URL, env: Env, uuid: string, counters: CounterStore, now: number): Promise<Response> {
  const denied = await checkLicense(req, env, counters);
  if (denied) return denied;
  const type = (req.headers.get("Content-Type") ?? "").split(";")[0].trim().toLowerCase();
  if (type !== "image/jpeg") return fail(415, "JPEG only");
  const declared = Number(req.headers.get("Content-Length") ?? "0");
  if (declared > MAX_UPLOAD_BYTES) return fail(413, "too large (8 MB at most)");

  const ip = req.headers.get("CF-Connecting-IP") ?? "unknown";
  const key = `rl/${encodeURIComponent(ip)}/${Math.floor(now / 3_600_000)}`;
  if (await burstLimited(env.RL_UPLOAD, `up/${ip}`)) return fail(429, "too many uploads, try again later");
  const used = await counters.get(key);
  if (used >= UPLOADS_PER_HOUR) return fail(429, "too many uploads, try again later");

  const bytes = await readLimited(req, MAX_UPLOAD_BYTES);
  if (!bytes) return fail(413, "too large (8 MB at most)");
  if (!startsWithJPEG(bytes)) return fail(415, "JPEG only");
  const name = `${uuid}.jpg`;
  const objectKey = `uploads/${name}`;
  if (await env.POSTS.head(objectKey)) return fail(409, "already exists");

  await counters.set(key, used + 1, 3600);
  await env.POSTS.put(objectKey, bytes, { httpMetadata: { contentType: "image/jpeg" } });
  return json({ url: `${url.origin}/i/${name}` }, 201);
}

async function image(env: Env, name: string, method: string): Promise<Response> {
  // Plain pictures live under uploads/ (1-day rule), scheduled ones under scheduled/ (40-day rule).
  // TEMPORARY: pictures uploaded before the uploads/ prefix sit at the bucket root; remove this fallback a week after deploy.
  const scheduled = name.startsWith("scheduled/");
  const obj = (await env.POSTS.get(scheduled ? `${name}.jpg` : `uploads/${name}.jpg`)) ?? (scheduled ? null : await env.POSTS.get(`${name}.jpg`));
  if (!obj) return new Response("Not found", { status: 404 });
  const headers = { "Content-Type": "image/jpeg", "X-Content-Type-Options": "nosniff", "Content-Disposition": "inline", "Cache-Control": "public, max-age=3600", "Content-Length": String(obj.size) };
  return new Response(method === "HEAD" ? null : obj.body, { headers });
}

export async function handle(req: Request, env: Env, counters: CounterStore = cacheCounters, now = Date.now()): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname;

  if (path === "/health" && req.method === "GET") {
    return json({ tiktok: configured(env, "tiktok"), instagram: configured(env, "instagram"), upload: true });
  }
  if (env.TIKTOK_VERIFY_FILE && path === `/${env.TIKTOK_VERIFY_FILE}` && req.method === "GET") {
    return new Response(env.TIKTOK_VERIFY_CONTENT ?? "", { headers: { "Content-Type": "text/plain" } });
  }

  const oauth = OAUTH_PATH.exec(path);
  if (oauth) {
    const p = oauth[1] as Platform;
    const action = oauth[2];
    if (!configured(env, p)) return fail(503, `${p} sign-in is not set up yet`);
    if (action === "start" && req.method === "GET") return start(url, env, p);
    if (action === "callback" && req.method === "GET") return callback(url, p);
    if ((action === "token" || action === "refresh") && req.method === "POST") return oauthPost(req, url, env, p, action, counters);
    return fail(405, "method not allowed");
  }

  const up = UPLOAD_PATH.exec(path);
  if (up) return req.method === "PUT" ? upload(req, url, env, up[1], counters, now) : fail(405, "method not allowed");

  if (path === "/feedback") return req.method === "POST" ? handleFeedback(req, env, counters, now) : fail(405, "method not allowed");
  if (path === "/admin/feedback") return req.method === "GET" && (await adminAllowed(req, env)) ? listFeedback(env, url.searchParams.get("cursor")) : fail(404, "not found");

  if (path === "/admin/rotate-keys") return adminRotate(req, env);

  if (path === "/jobs" || path.startsWith("/jobs/") || path.startsWith("/accounts/")) {
    const denied = await checkLicense(req, env, counters);
    if (denied) return denied;
    const licenseKey = (req.headers.get("X-License-Key") ?? "").replace(/\s+/g, "");
    const licenseHash = await sha256Hex(licenseKey.toUpperCase());
    return (await handleJobs(req, url, env, counters, now, licenseHash, licenseKey)) ?? fail(404, "not found");
  }

  const img = IMAGE_PATH.exec(path) ?? SCHEDULED_IMAGE_PATH.exec(path);
  if (img) return req.method === "GET" || req.method === "HEAD" ? image(env, img[1], req.method) : fail(405, "method not allowed");

  return fail(404, "not found");
}

export default {
  fetch(req: Request, env: Env): Promise<Response> {
    return handle(req, env);
  },
};
