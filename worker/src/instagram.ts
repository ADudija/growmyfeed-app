// Instagram carousel posting for the worker: a port of Shared/Posting/InstagramPoster.swift with the same rules.
// Official docs (Instagram API with Instagram Login):
//   https://developers.facebook.com/docs/instagram-platform/content-publishing
//   https://developers.facebook.com/docs/instagram-platform/instagram-api-with-instagram-login/content-publishing
// Order: content_publishing_limit -> item containers (is_carousel_item) -> CAROUSEL container with the caption ->
// status_code FINISHED -> media_publish. One slide is a single image container. Everything before media_publish only
// creates containers, never a post, so it may be repeated on a rate limit and ends as "failed" otherwise. media_publish
// is called once, never repeated: a 5xx, a lost connection or an unreadable answer ends as "pending".
// Tokens are never logged or put in a result.

import { Outcome, Timing } from "./tiktok";

const GRAPH = "https://graph.instagram.com/v21.0";

export const IG_BACKOFF_MS = [5_000, 15_000, 45_000];
export const IG_CALL_TIMEOUT_MS = 30_000;
export const IG_MAX_SLIDES = 20;
export const IG_LIMIT_NOTE = "Instagram's daily limit is reached. Nothing was posted.";
export const IG_UNANSWERED_NOTE = "Check Instagram before trying again";
export const IG_UNREACHABLE_NOTE = "Couldn't reach Instagram, nothing was posted.";
const RATE_LIMIT_CODES = [4, 17, 32, 613, 80002];

/// An Instagram answer that was not a success. `status` is 0 when no answer arrived at all.
class IgError extends Error {
  constructor(readonly status: number, readonly code: number, message: string, readonly transient = false) {
    super(message);
  }
  /// Refused before anything was created: the only answer that is safe to repeat.
  /// The answer does not prove nothing was posted: transient, or an internal-error code (1, 2, -2), or an error carried by a 2xx answer.
  get mayHavePosted(): boolean { return this.transient || [1, 2, -2].includes(this.code) || this.status < 400; }
  get isRateLimited(): boolean { return this.status === 429 || RATE_LIMIT_CODES.includes(this.code); }
}

/// A plain message for the user; thrown for things that end the job as failed.
class Refused extends Error {}

async function call(accessToken: string, method: "GET" | "POST", path: string, params: Record<string, string>): Promise<Record<string, unknown>> {
  // The token travels in the Authorization header, never in the address or body.
  const headers: Record<string, string> = { Authorization: `Bearer ${accessToken}` };
  let url = GRAPH + path;
  let body: string | undefined;
  if (method === "GET") {
    url += "?" + new URLSearchParams(params).toString();
  } else {
    headers["Content-Type"] = "application/x-www-form-urlencoded";
    body = new URLSearchParams(params).toString();
  }
  let res: Response;
  try {
    res = await fetch(url, { method, headers, body, signal: AbortSignal.timeout(IG_CALL_TIMEOUT_MS) });
  } catch {
    throw new IgError(0, 0, "no answer"); // a call that hangs or drops counts as a lost connection
  }
  const j = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  const e = j.error as { code?: unknown; message?: unknown; is_transient?: unknown } | undefined;
  if (!(res.status >= 200 && res.status < 300) || e) {
    throw new IgError(res.status, typeof e?.code === "number" ? e.code : 0, typeof e?.message === "string" ? e.message : `status ${res.status}`, e?.is_transient === true);
  }
  return j;
}

/// Before media_publish: only a clear rate limit is repeated; anything else ends the job (nothing was posted).
async function callBeforePublish(accessToken: string, method: "GET" | "POST", path: string, params: Record<string, string>, t: Timing): Promise<Record<string, unknown>> {
  const waits = [...IG_BACKOFF_MS];
  for (;;) {
    try {
      return await call(accessToken, method, path, params);
    } catch (e) {
      if (!(e instanceof IgError) || !e.isRateLimited) throw e;
      const wait = waits.shift();
      if (wait === undefined) throw new Refused("Instagram is busy right now and did not take the post after several tries. Nothing was posted. Try again in a few minutes.");
      await t.sleep(wait);
    }
  }
}

/// The 24-hour allowance (50 posts). A failed check does not block: Instagram itself still refuses a post over the limit.
async function overLimit(accessToken: string, userId: string, t: Timing): Promise<boolean> {
  let j: Record<string, unknown>;
  try {
    j = await callBeforePublish(accessToken, "GET", `/${userId}/content_publishing_limit`, { fields: "quota_usage,config" }, t);
  } catch {
    return false;
  }
  const row = Array.isArray(j.data) ? (j.data[0] as { quota_usage?: unknown; config?: { quota_total?: unknown } } | undefined) : undefined;
  const used = Number(row?.quota_usage);
  const total = Number(row?.config?.quota_total ?? 50);
  return Number.isFinite(used) && Number.isFinite(total) && used >= total;
}

async function createContainer(accessToken: string, userId: string, params: Record<string, string>, t: Timing): Promise<string> {
  const j = await callBeforePublish(accessToken, "POST", `/${userId}/media`, params, t);
  if (typeof j.id !== "string" || j.id === "") throw new Refused("Instagram did not return a container id. Nothing was posted.");
  return j.id;
}

async function waitUntilReady(accessToken: string, id: string, t: Timing): Promise<void> {
  for (let i = 0; i < t.maxPolls; i++) {
    const j = await callBeforePublish(accessToken, "GET", `/${id}`, { fields: "status_code" }, t);
    switch (j.status_code) {
      case "FINISHED": return;
      case "ERROR": case "EXPIRED": throw new Refused(`Instagram could not process the pictures (${j.status_code}). Nothing was posted.`);
      default: await t.sleep(t.pollEveryMs);
    }
  }
  throw new Refused("Instagram is taking too long to process the pictures. Nothing was posted.");
}

/// Posts once. Never repeats media_publish.
export async function postCarousel(accessToken: string, userId: string, caption: string, imageURLs: string[], t: Timing): Promise<Outcome> {
  let container: string;
  try {
    if (imageURLs.length === 0) throw new Refused("Nothing to post: the draft has no slides.");
    if (imageURLs.length > IG_MAX_SLIDES) throw new Refused(`Instagram takes at most ${IG_MAX_SLIDES} slides.`);
    if (await overLimit(accessToken, userId, t)) return { state: "failed", note: IG_LIMIT_NOTE };
    if (imageURLs.length === 1) {
      container = await createContainer(accessToken, userId, { image_url: imageURLs[0], caption }, t);
    } else {
      const children: string[] = [];
      for (const u of imageURLs) children.push(await createContainer(accessToken, userId, { image_url: u, is_carousel_item: "true" }, t));
      for (const c of children) await waitUntilReady(accessToken, c, t);
      container = await createContainer(accessToken, userId, { media_type: "CAROUSEL", children: children.join(","), caption }, t);
    }
    await waitUntilReady(accessToken, container, t);
  } catch (e) {
    if (e instanceof Refused) return { state: "failed", note: e.message };
    if (e instanceof IgError && e.status > 0 && e.status < 500) return { state: "failed", note: `Instagram said no: ${e.message}. Nothing was posted.` };
    return { state: "failed", note: IG_UNREACHABLE_NOTE };
  }
  try {
    const j = await call(accessToken, "POST", `/${userId}/media_publish`, { creation_id: container });
    if (typeof j.id !== "string" || j.id === "") return { state: "pending", note: IG_UNANSWERED_NOTE };
    return { state: "done", publishId: j.id, note: "Posted on Instagram." };
  } catch (e) {
    // Only a clear refusal (4xx, not transient, no internal-error code) means Instagram did not post it; anything else may have.
    if (e instanceof IgError && e.status >= 400 && e.status < 500 && !e.mayHavePosted) return { state: "failed", note: `Instagram said no: ${e.message}. Nothing was posted.` };
    return { state: "pending", note: IG_UNANSWERED_NOTE };
  }
}
