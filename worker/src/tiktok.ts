// TikTok photo posting for the worker: a port of Shared/Posting/TikTokPoster.swift with the same rules.
// creator_info (privacy check) -> content/init (DIRECT_POST or MEDIA_UPLOAD, PULL_FROM_URL) -> status polling.
// A post is never attempted twice: only a 429 on init is repeated, and any other doubt ends as "pending".
// Tokens are never logged or put in a result.

const API = "https://open.tiktokapis.com/v2";

export const BUSY_BACKOFF_MS = [5_000, 15_000, 45_000];
export const UNANSWERED_NOTE = "TikTok didn't answer. Check TikTok before trying again.";
export const LIMIT_NOTE = "TikTok's daily limit is reached, so this went to your TikTok drafts. Open TikTok to post it.";
export const STILL_PROCESSING_NOTE = "Sent to TikTok, still processing. Check TikTok before posting again.";
const LIMIT_CODES = ["spam_risk_too_many_posts", "reached_active_user_cap"];
const PRIVACY_LABELS: Record<string, string> = {
  SELF_ONLY: "Only me", MUTUAL_FOLLOW_FRIENDS: "Friends", FOLLOWER_OF_CREATOR: "Followers", PUBLIC_TO_EVERYONE: "Everyone",
};

export type PostMode = "direct" | "drafts";

export interface Outcome {
  state: "done" | "failed" | "pending";
  note: string;
  publishId?: string;
  /// The post is a draft in the TikTok inbox (drafts job, inbox status or the daily-limit fallback).
  inbox?: boolean;
}

export interface Timing {
  sleep: (ms: number) => Promise<void>;
  pollEveryMs: number;
  maxPolls: number;
}

export const CALL_TIMEOUT_MS = 30_000;
export const realTiming: Timing = { sleep: (ms) => new Promise((r) => setTimeout(r, ms)), pollEveryMs: 4_000, maxPolls: 30 };

/// A TikTok answer that was not a success, with the code kept so limits and busy replies can be told apart.
class CallError extends Error {
  constructor(readonly code: string, readonly status: number, message: string) {
    super(message);
  }
  get isPostingLimit(): boolean { return LIMIT_CODES.includes(this.code); }
  /// Refused before anything was created: the only answer that is safe to repeat on content/init.
  get isRateLimited(): boolean { return this.status === 429 || this.code === "rate_limit_exceeded"; }
  get isBusy(): boolean { return this.isRateLimited || this.status >= 500 || this.message.toLowerCase().includes("busy"); }
}

/// content/init got no clear answer: TikTok may or may not have created the post.
class Unanswered extends Error {}

/// A plain message for the user; thrown for things that end the job as failed.
class Refused extends Error {}

async function call(accessToken: string, path: string, body: unknown): Promise<Record<string, unknown>> {
  const res = await fetch(API + path, {
    method: "POST",
    headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json; charset=UTF-8" },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(CALL_TIMEOUT_MS), // a call that hangs counts as a lost connection
  });
  const j = (await res.json().catch(() => ({}))) as { data?: Record<string, unknown>; error?: { code?: string; message?: string } };
  const code = j.error?.code ?? "ok";
  if (!(res.status >= 200 && res.status < 300) || code !== "ok") {
    throw new CallError(j.error?.code ?? "", res.status, j.error?.message ?? `status ${res.status}`);
  }
  return j.data ?? {};
}

/// Retries only calls made before TikTok returned a publish_id, so a post is never created twice.
/// `initCall`: a 5xx or a lost connection may have created the post, so only a 429 is repeated and anything else is "unanswered".
async function callWithRetry(accessToken: string, path: string, body: unknown, t: Timing, initCall = false): Promise<Record<string, unknown>> {
  const waits = [...BUSY_BACKOFF_MS];
  for (;;) {
    try {
      return await call(accessToken, path, body);
    } catch (e) {
      if (!(e instanceof CallError)) {
        if (initCall) throw new Unanswered(); // fetch itself failed (timeout, connection lost)
        throw e;
      }
      if (initCall && !e.isRateLimited && (e.status >= 500 || e.isBusy)) throw new Unanswered();
      if (!e.isBusy) throw e;
      const wait = waits.shift();
      if (wait === undefined) throw new Refused("TikTok is busy right now and did not take the post after several tries. Nothing was posted. Try again in a few minutes.");
      await t.sleep(wait);
    }
  }
}

function resolvePrivacy(chosen: string, options: unknown): string {
  if (Array.isArray(options) && options.includes(chosen)) return chosen;
  const label = PRIVACY_LABELS[chosen] ?? chosen;
  throw new Refused(`TikTok does not allow "${label}" for this account right now. Pick another privacy level in Settings > Accounts.`);
}

async function attempt(accessToken: string, title: string, caption: string, imageURLs: string[], mode: PostMode, visibility: string, t: Timing): Promise<Outcome> {
  if (imageURLs.length === 0) throw new Refused("Nothing to post: the draft has no slides.");
  if (imageURLs.length > 35) throw new Refused("TikTok takes at most 35 photos.");
  const info: Record<string, unknown> = { title: title.slice(0, 90), description: caption.slice(0, 4000) };
  let privacyNote = "";
  if (mode === "direct") {
    const creator = await callWithRetry(accessToken, "/post/publish/creator_info/query/", {}, t);
    const level = resolvePrivacy(visibility, creator.privacy_level_options);
    info.privacy_level = level;
    if (level === "SELF_ONLY") privacyNote = " Only you can see it (privacy is set to Only me in Settings > Accounts).";
  }
  const body = {
    media_type: "PHOTO", post_mode: mode === "direct" ? "DIRECT_POST" : "MEDIA_UPLOAD", post_info: info,
    source_info: { source: "PULL_FROM_URL", photo_images: imageURLs, photo_cover_index: 0 },
  };
  let data: Record<string, unknown>;
  try {
    data = await callWithRetry(accessToken, "/post/publish/content/init/", body, t, true);
  } catch (e) {
    if (e instanceof Unanswered) return { state: "pending", note: UNANSWERED_NOTE };
    throw e;
  }
  const id = data.publish_id;
  // TikTok answered but the id is unreadable: the post may exist, so it is never reported as failed.
  if (typeof id !== "string" || id === "") return { state: "pending", note: UNANSWERED_NOTE };
  for (let i = 0; i < t.maxPolls; i++) {
    let s: Record<string, unknown>;
    try {
      s = await call(accessToken, "/post/publish/status/fetch/", { publish_id: id });
    } catch {
      // TikTok already has the post: a failed status call says nothing about it, so keep asking.
      await t.sleep(t.pollEveryMs);
      continue;
    }
    switch (s.status) {
      case "PUBLISH_COMPLETE": return { state: "done", publishId: id, note: "Posted on TikTok." + privacyNote, ...(mode === "drafts" ? { inbox: true } : {}) };
      // A draft in the TikTok inbox is the wanted result of a drafts job (and of the daily-limit fallback).
      case "SEND_TO_USER_INBOX": return { state: "done", publishId: id, note: "It's in your TikTok drafts. Open TikTok: the notification leads to the draft.", inbox: true };
      case "FAILED": return { state: "failed", publishId: id, note: `TikTok could not post it: ${typeof s.fail_reason === "string" ? s.fail_reason : "no reason given"}.` };
      default: await t.sleep(t.pollEveryMs);
    }
  }
  return { state: "pending", publishId: id, note: STILL_PROCESSING_NOTE };
}

/// Posts once. Direct jobs that hit the daily limit go to the TikTok drafts instead (same post, once).
export async function postPhotos(accessToken: string, title: string, caption: string, imageURLs: string[], mode: PostMode, visibility: string, t: Timing = realTiming): Promise<Outcome> {
  try {
    try {
      return await attempt(accessToken, title, caption, imageURLs, mode, visibility, t);
    } catch (e) {
      if (!(mode === "direct" && e instanceof CallError && e.isPostingLimit)) throw e;
      const o = await attempt(accessToken, title, caption, imageURLs, "drafts", visibility, t);
      return o.state === "done" ? { ...o, note: LIMIT_NOTE, inbox: true } : o;
    }
  } catch (e) {
    if (e instanceof Refused) return { state: "failed", note: e.message };
    if (e instanceof CallError) return { state: "failed", note: `TikTok said no: ${e.message}` };
    // Anything else (a lost connection before a post was created, e.g. on creator_info): nothing was posted.
    return { state: "failed", note: "TikTok could not be reached. Nothing was posted." };
  }
}
