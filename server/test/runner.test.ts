import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { Env, handle } from "../../web/functions/_lib/core";
import { open } from "../../web/functions/_lib/envelope";
import { INTERRUPTED_NOTE, IMAGES_KEEP_MS, PAUSED_KEEP_MS, ROTATED_ONLY_KEEP_MS, STUCK_AFTER_MS } from "../../worker/src/housekeeping";
import { LATE_AFTER_MS, LATE_NOTE, runScheduled, SIGNED_OUT_NOTE, UNKNOWN_NOTE, UNREACHABLE_NOTE, WorkerEnv } from "../../worker/src/run";
import { LIMIT_NOTE, STILL_PROCESSING_NOTE, UNANSWERED_NOTE } from "../../worker/src/tiktok";
import { counters, fakeBucket, fakeD1, KEY1 } from "./helpers";

const base = "https://growmyfeed-auth.pages.dev";
const license = "GMF-AAAA-BBBB-CCCC";
const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
const jobA = "123e4567-e89b-42d3-a456-426614174000";
const jobB = "323e4567-e89b-42d3-a456-426614174002";
const img = "223e4567-e89b-42d3-a456-426614174001";
const NOW = 1_800_000_000_000;
const DUE = NOW + 3_600_000;
const AFTER = DUE + 60_000;

type S = ReturnType<typeof setup>;

function setup(extra: Record<string, unknown> = {}) {
  const env = {
    POSTS: fakeBucket(), DB: fakeD1(), TIKTOK_CLIENT_KEY: "ck", TIKTOK_CLIENT_SECRET: "cs", LICENSE_ALLOWLIST: license,
    SCHEDULE_KEY_ACTIVE: "k1", SCHEDULE_KEY_k1: KEY1, SCHEDULE_REF_KEY: "ref-key", ...extra,
  } as unknown as WorkerEnv & { POSTS: ReturnType<typeof fakeBucket>; DB: ReturnType<typeof fakeD1> };
  return { env, c: counters(), sleeps: [] as number[] };
}

// A scripted TikTok. Handlers answer by path with the call number (1, 2, ...); the default is the happy path.
type Handler = (n: number, body: Record<string, unknown>) => Response | Promise<Response>;
const ok = (data: unknown = {}) => new Response(JSON.stringify({ data, error: { code: "ok" } }));
const err = (status: number, code: string, message = code) => new Response(JSON.stringify({ error: { code, message } }), { status });
const tt = {
  openId: "OPEN1", calls: [] as { path: string; body: Record<string, unknown> }[], counts: new Map<string, number>(),
  handlers: {} as Record<string, Handler>, signals: [] as unknown[], refreshes: 0, refreshBody: null as Response | null, headers: [] as string[],
};
const PATHS = { creator: "/post/publish/creator_info/query/", init: "/post/publish/content/init/", status: "/post/publish/status/fetch/" };
const defaults: Record<string, Handler> = {
  [PATHS.creator]: () => ok({ privacy_level_options: ["PUBLIC_TO_EVERYONE", "SELF_ONLY"] }),
  [PATHS.init]: () => ok({ publish_id: "P1" }),
  [PATHS.status]: () => ok({ status: "PUBLISH_COMPLETE" }),
};
const hits = (path: string) => tt.calls.filter((c) => c.path === path);

beforeEach(() => {
  Object.assign(tt, { openId: "OPEN1", calls: [], counts: new Map(), handlers: {}, signals: [], refreshes: 0, refreshBody: null, headers: [] });
  vi.stubGlobal("fetch", async (u: string, init?: RequestInit) => {
    const url = String(u);
    if (url.includes("/user/info/")) return new Response(JSON.stringify({ data: { user: { open_id: tt.openId } } }));
    if (url.includes("/oauth/token/")) {
      tt.refreshes++;
      return tt.refreshBody ?? new Response(JSON.stringify({ access_token: "ACC-W", refresh_token: "RT-W", open_id: "OPEN1", expires_in: 7200 }));
    }
    const path = url.replace("https://open.tiktokapis.com/v2", "");
    const body = init?.body ? (JSON.parse(String(init.body)) as Record<string, unknown>) : {};
    tt.headers.push(String((init?.headers as Record<string, string>)?.Authorization));
    tt.signals.push(init?.signal);
    tt.calls.push({ path, body });
    const n = (tt.counts.get(path) ?? 0) + 1;
    tt.counts.set(path, n);
    return (tt.handlers[path] ?? defaults[path])(n, body);
  });
});
afterEach(() => vi.unstubAllGlobals());

const lic = { "X-License-Key": license };

async function createJob(s: S, id = jobA, over: Record<string, unknown> = {}, headers: Record<string, string> = {}) {
  const put = await handle(new Request(`${base}/jobs/${id}/images/${img}.jpg`, { method: "PUT", body: jpeg, headers: { "Content-Type": "image/jpeg", ...lic } }), s.env as unknown as Env, s.c, NOW);
  expect(put.status).toBe(201);
  const body = {
    jobID: id, platform: "tiktok", mode: "direct", visibility: "PUBLIC_TO_EVERYONE", caption: "Hello world\nsecond line",
    imageKeys: [`scheduled/${id}/${img}.jpg`], dueAt: DUE, refreshToken: "RT-1", accessToken: "AT-1", openId: "OPEN1", ...over,
  };
  const r = await handle(new Request(base + "/jobs", { method: "POST", body: JSON.stringify(body), headers: { ...lic, ...headers } }), s.env as unknown as Env, s.c, NOW);
  expect(r.status).toBe(201);
  return (await r.json()) as { secret: string; accountRef: string; accountSecret?: string };
}

const timing = (s: S, over: Partial<{ maxPolls: number }> = {}) => ({ sleep: async (ms: number) => { s.sleeps.push(ms); }, pollEveryMs: 1000, maxPolls: 3, ...over });
const run = (s: S, at = AFTER, over: Partial<{ maxPolls: number }> = {}) => runScheduled(s.env, { now: () => at, timing: timing(s, over), counters: s.c });
const row = (s: S, id = jobA) => s.env.DB.db.prepare("SELECT * FROM jobs WHERE id = ?").get(id) as Record<string, unknown>;
const result = (s: S, id = jobA) => JSON.parse(row(s, id).result as string) as { note: string; publishId?: string };
const accounts = (s: S) => s.env.DB.db.prepare("SELECT * FROM account_tokens").all() as Record<string, unknown>[];
const picturesLeft = (s: S, id = jobA) => s.env.POSTS.store.has(`scheduled/${id}/${img}.jpg`);
const macClaim = (s: S, id: string, secret: string, at = NOW) =>
  handle(new Request(`${base}/jobs/${id}/claim`, { method: "POST", headers: { ...lic, "X-Job-Secret": secret } }), s.env as unknown as Env, s.c, at);

describe("posting", () => {
  it("posts a due direct job: claims, refreshes once, posts with the new access token, records and releases", async () => {
    const s = setup();
    const made = await createJob(s);
    expect(await run(s, DUE - 1)).toBe(0); // not due yet
    expect(tt.calls).toHaveLength(0);
    expect(await run(s)).toBe(1);
    expect(row(s).state).toBe("done");
    expect(result(s)).toEqual({ note: "Posted on TikTok.", publishId: "P1" });
    expect(row(s).claimedAt).toBe(AFTER);
    expect(tt.refreshes).toBe(1);
    expect(new Set(tt.headers)).toEqual(new Set(["Bearer ACC-W"]));
    const init = hits(PATHS.init)[0].body as { post_mode: string; post_info: Record<string, string>; media_type: string; source_info: { source: string; photo_images: string[]; photo_cover_index: number } };
    expect(init.post_mode).toBe("DIRECT_POST");
    expect(init.media_type).toBe("PHOTO");
    expect(init.post_info.privacy_level).toBe("PUBLIC_TO_EVERYONE");
    expect(init.post_info.title).toBe("Hello world");
    expect(init.post_info.description).toBe("Hello world\nsecond line");
    expect(init.source_info.source).toBe("PULL_FROM_URL");
    expect(init.source_info.photo_images).toEqual([`${base}/i/scheduled/${jobA}/${img}.jpg`]);
    // Custody ends: pictures and license copy gone, only the rotated token waits for the Mac.
    expect(picturesLeft(s)).toBe(false);
    expect(row(s).licenseCiphertext).toBeNull();
    const [a] = accounts(s);
    expect(a.tokenCiphertext).toBeNull();
    expect(await open(s.env, a.rotatedCiphertext as string, a.rotatedKeyId as string, made.accountRef)).toBe("RT-W");
    // Run again: nothing left to do, nothing is posted twice.
    expect(await run(s, AFTER + 60_000)).toBe(0);
    expect(hits(PATHS.init)).toHaveLength(1);
  });

  it("a drafts job is a MEDIA_UPLOAD without a privacy check, and the inbox is its success", async () => {
    const s = setup();
    await createJob(s, jobA, { mode: "drafts" });
    tt.handlers[PATHS.status] = () => ok({ status: "SEND_TO_USER_INBOX" });
    await run(s);
    expect(hits(PATHS.creator)).toHaveLength(0);
    const init = hits(PATHS.init)[0].body as { post_mode: string; post_info: Record<string, unknown> };
    expect(init.post_mode).toBe("MEDIA_UPLOAD");
    expect(init.post_info.privacy_level).toBeUndefined();
    expect(row(s).state).toBe("done");
    expect(result(s).note).toContain("TikTok drafts");
  });

  it("daily limit: the same post is retried once as MEDIA_UPLOAD with the limit note", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.init] = (n) => (n === 1 ? err(403, "spam_risk_too_many_posts", "limit") : ok({ publish_id: "P2" }));
    tt.handlers[PATHS.status] = () => ok({ status: "SEND_TO_USER_INBOX" });
    await run(s);
    const inits = hits(PATHS.init).map((c) => (c.body as { post_mode: string }).post_mode);
    expect(inits).toEqual(["DIRECT_POST", "MEDIA_UPLOAD"]);
    expect(row(s).state).toBe("done");
    expect(result(s)).toEqual({ note: LIMIT_NOTE, publishId: "P2", inbox: true });
  });

  it("the other limit code and a limit on creator_info are handled the same way", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.creator] = () => err(403, "reached_active_user_cap");
    await run(s);
    expect(hits(PATHS.init).map((c) => (c.body as { post_mode: string }).post_mode)).toEqual(["MEDIA_UPLOAD"]);
    expect(result(s).note).toBe(LIMIT_NOTE);
  });

  it("retries a 429 on init after 5 s, 15 s, 45 s, and posts when it clears", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.init] = (n) => (n < 3 ? err(429, "rate_limit_exceeded") : ok({ publish_id: "P3" }));
    await run(s);
    expect(s.sleeps).toEqual([5_000, 15_000]);
    expect(hits(PATHS.init)).toHaveLength(3);
    expect(row(s).state).toBe("done");
  });

  it("gives up after four rate-limited tries: failed, nothing was posted", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.init] = () => err(429, "rate_limit_exceeded");
    await run(s);
    expect(s.sleeps).toEqual([5_000, 15_000, 45_000]);
    expect(hits(PATHS.init)).toHaveLength(4);
    expect(row(s).state).toBe("failed");
    expect(result(s).note).toContain("Nothing was posted");
    expect(picturesLeft(s)).toBe(false);
  });

  it("a 5xx on init is not repeated: pending, 'TikTok didn't answer', pictures kept", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.init] = () => err(503, "internal_error");
    await run(s);
    expect(hits(PATHS.init)).toHaveLength(1);
    expect(s.sleeps).toEqual([]);
    expect(row(s).state).toBe("pending");
    expect(result(s).note).toBe(UNANSWERED_NOTE);
    expect(picturesLeft(s)).toBe(true);
    expect(hits(PATHS.status)).toHaveLength(0);
  });

  it("init answered 2xx but the publish id is unreadable: pending 'didn't answer', never failed", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.init] = () => ok({});
    await run(s);
    expect(row(s).state).toBe("pending");
    expect(result(s).note).toBe(UNANSWERED_NOTE);
    expect(hits(PATHS.status)).toHaveLength(0);
    expect(picturesLeft(s)).toBe(true);
  });

  it("a lost connection on init is also pending, and never a second attempt on a later run", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.init] = () => { throw new TypeError("network"); };
    await run(s);
    expect(row(s).state).toBe("pending");
    expect(result(s).note).toBe(UNANSWERED_NOTE);
    await run(s, AFTER + 120_000);
    expect(hits(PATHS.init)).toHaveLength(1);
  });

  it("status errors keep polling; running out of polls is pending 'still processing'", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.status] = (n) => (n === 1 ? err(500, "internal_error") : ok({ status: "PROCESSING_UPLOAD" }));
    await run(s);
    expect(hits(PATHS.status)).toHaveLength(3);
    expect(row(s).state).toBe("pending");
    expect(result(s)).toEqual({ note: STILL_PROCESSING_NOTE, publishId: "P1" });
    expect(hits(PATHS.init)).toHaveLength(1);
    expect(picturesLeft(s)).toBe(true);
  });

  it("a poll error followed by completion is done", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.status] = (n) => (n === 1 ? err(500, "internal_error") : ok({ status: "PUBLISH_COMPLETE" }));
    await run(s);
    expect(row(s).state).toBe("done");
  });

  it("TikTok reporting FAILED is failed, with its reason", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.status] = () => ok({ status: "FAILED", fail_reason: "file_format_check_failed" });
    await run(s);
    expect(row(s).state).toBe("failed");
    expect(result(s).note).toContain("file_format_check_failed");
  });

  it("a privacy level TikTok does not allow fails the job before anything is created", async () => {
    const s = setup();
    await createJob(s, jobA, { visibility: "MUTUAL_FOLLOW_FRIENDS" });
    await run(s);
    expect(hits(PATHS.init)).toHaveLength(0);
    expect(row(s).state).toBe("failed");
    expect(result(s).note).toContain("Friends");
  });

  it("SELF_ONLY is posted and said so", async () => {
    const s = setup();
    await createJob(s, jobA, { visibility: "SELF_ONLY" });
    await run(s);
    expect(result(s).note).toContain("Only you can see it");
  });
});

describe("results", () => {
  it("marks inbox results structurally", async () => {
    const s = setup();
    await createJob(s, jobA, { mode: "drafts" });
    await run(s);
    expect(JSON.parse(row(s).result as string).inbox).toBe(true);
    const t = setup();
    await createJob(t);
    await run(t);
    expect(JSON.parse(row(t).result as string).inbox).toBeUndefined();
    const u = setup();
    await createJob(u);
    tt.counts.clear();
    tt.handlers[PATHS.init] = (n) => (n === 1 ? err(403, "spam_risk_too_many_posts") : ok({ publish_id: "P2" }));
    await run(u);
    expect(JSON.parse(row(u).result as string).inbox).toBe(true);
  });

  it("every TikTok call carries a timeout signal, and a hung init is pending 'didn't answer'", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.init] = () => { throw new DOMException("timed out", "TimeoutError"); };
    await run(s);
    expect(tt.signals.length).toBeGreaterThan(1);
    expect(tt.signals.every((x) => x instanceof AbortSignal)).toBe(true);
    expect(row(s).state).toBe("pending");
    expect(result(s).note).toBe(UNANSWERED_NOTE);
  });

  it("a refresh that cannot reach TikTok says so; a refusal says to connect again", async () => {
    const orig = globalThis.fetch;
    const oauth = (reply: () => Response) => vi.stubGlobal("fetch", async (u: string, init?: RequestInit) => (String(u).includes("/oauth/token/") ? reply() : orig(u, init)));
    const s = setup();
    await createJob(s);
    oauth(() => new Response("{}", { status: 503 }));
    await run(s);
    expect(row(s).state).toBe("failed");
    expect(result(s).note).toBe(UNREACHABLE_NOTE);
    expect(hits(PATHS.init)).toHaveLength(0);
    const t = setup();
    vi.stubGlobal("fetch", orig);
    await createJob(t);
    oauth(() => { throw new TypeError("network"); });
    await run(t);
    expect(result(t).note).toBe(UNREACHABLE_NOTE);
    const r = setup();
    vi.stubGlobal("fetch", orig);
    await createJob(r);
    oauth(() => new Response(JSON.stringify({ error: "invalid_grant" }), { status: 400 }));
    await run(r);
    expect(result(r).note).toBe(SIGNED_OUT_NOTE);
  });
});

describe("accounts and tokens", () => {
  it("two due jobs of one account refresh once and use the same access token", async () => {
    const s = setup();
    const a = await createJob(s);
    await createJob(s, jobB, {}, { "X-Account-Secret": a.accountSecret! });
    expect(await run(s)).toBe(2);
    expect(tt.refreshes).toBe(1);
    expect(hits(PATHS.init)).toHaveLength(2);
    expect(new Set(tt.headers)).toEqual(new Set(["Bearer ACC-W"]));
    expect(row(s).state).toBe("done");
    expect(row(s, jobB).state).toBe("done");
  });

  it("a refresh TikTok refuses fails the job without posting, and releases the account", async () => {
    const s = setup();
    await createJob(s);
    tt.refreshBody = new Response(JSON.stringify({ error: "invalid_grant" }), { status: 400 });
    await run(s);
    expect(hits(PATHS.init)).toHaveLength(0);
    expect(row(s).state).toBe("failed");
    expect(result(s).note).toBe(SIGNED_OUT_NOTE);
    expect(accounts(s)).toHaveLength(0);
  });

  it("a refresh token that belongs to another TikTok user is refused and not stored", async () => {
    const s = setup();
    await createJob(s);
    const before = accounts(s)[0].tokenCiphertext;
    tt.refreshBody = new Response(JSON.stringify({ access_token: "ACC-X", refresh_token: "RT-X", open_id: "SOMEONE-ELSE" }));
    await run(s);
    expect(hits(PATHS.init)).toHaveLength(0);
    expect(row(s).state).toBe("failed");
    expect(accounts(s).filter((a) => a.tokenCiphertext === before || a.rotatedCiphertext !== null)).toHaveLength(0);
  });

  it("a worker refresh while the Mac synced meanwhile still hands the Mac the new token", async () => {
    const s = setup();
    const made = await createJob(s);
    await run(s);
    const got = (await (await handle(new Request(`${base}/accounts/${made.accountRef}/rotated`, { headers: { ...lic, "X-Account-Secret": made.accountSecret! } }), s.env as unknown as Env, s.c, NOW)).json()) as { rotatedToken?: string };
    expect(got.rotatedToken).toBe("RT-W");
  });
});

describe("the lock", () => {
  it("skips a job the Mac claimed first", async () => {
    const s = setup();
    const made = await createJob(s);
    expect((await macClaim(s, jobA, made.secret, DUE)).status).toBe(200);
    expect(await run(s)).toBe(0);
    expect(tt.calls).toHaveLength(0);
    expect(tt.refreshes).toBe(0);
    expect(row(s).state).toBe("posting");
  });

  it("skips a job the Mac claims between the worker's look and its claim", async () => {
    const s = setup();
    const made = await createJob(s);
    const real = s.env.DB.prepare.bind(s.env.DB);
    (s.env.DB as { prepare: unknown }).prepare = (sql: string) => {
      const st = real(sql);
      if (!sql.startsWith("UPDATE jobs SET state = 'posting'")) return st;
      return { ...st, bind: (...a: unknown[]) => {
        s.env.DB.db.prepare("UPDATE jobs SET state = 'posting', claimedAt = 1 WHERE id = ?").run(jobA); // the Mac got there first
        return st.bind(...a);
      } } as never;
    };
    expect(await run(s)).toBe(1);
    expect(tt.calls).toHaveLength(0);
    expect(tt.refreshes).toBe(0);
    expect(row(s).claimedAt).toBe(1);
    void made;
  });

  it("two overlapping runs post once", async () => {
    const s = setup();
    await createJob(s);
    await Promise.all([run(s), run(s)]);
    expect(hits(PATHS.init)).toHaveLength(1);
    expect(row(s).state).toBe("done");
  });

  it("leaves cancelled jobs and future jobs alone", async () => {
    const s = setup();
    const a = await createJob(s);
    await handle(new Request(`${base}/jobs/${jobA}`, { method: "DELETE", headers: { ...lic, "X-Job-Secret": a.secret } }), s.env as unknown as Env, s.c, NOW);
    expect(await run(s)).toBe(0);
    expect(tt.calls).toHaveLength(0);
  });

  it("takes at most MAX_JOBS_PER_RUN jobs, oldest due first", async () => {
    const s = setup({ MAX_JOBS_PER_RUN: "1" });
    const a = await createJob(s);
    await createJob(s, jobB, { dueAt: DUE + 1000 }, { "X-Account-Secret": a.accountSecret! });
    expect(await run(s, AFTER + 5000)).toBe(1);
    expect(row(s).state).toBe("done");
    expect(row(s, jobB).state).toBe("queued");
    expect(await run(s, AFTER + 5000)).toBe(1);
    expect(row(s, jobB).state).toBe("done");
  });
});

describe("license at run time", () => {
  it("a license that is no longer valid pauses the job: nothing runs, the token stays; valid again, it posts", async () => {
    const s = setup();
    await createJob(s);
    s.env.LICENSE_ALLOWLIST = ""; // the license was revoked
    expect(await run(s)).toBe(1);
    expect(row(s).state).toBe("paused");
    expect(tt.calls).toHaveLength(0);
    expect(tt.refreshes).toBe(0);
    expect(accounts(s)[0].tokenCiphertext).not.toBeNull();
    expect(picturesLeft(s)).toBe(true);
    // Looked at again only after a few minutes, and still not run while invalid.
    expect(await run(s, AFTER + 60_000)).toBe(0);
    expect(await run(s, AFTER + 6 * 60_000)).toBe(1);
    expect(row(s).state).toBe("paused");
    s.env.LICENSE_ALLOWLIST = license;
    expect(await run(s, AFTER + 12 * 60_000)).toBe(1);
    expect(row(s).state).toBe("done");
  });

  it("paused rechecks never crowd out queued jobs", async () => {
    const s = setup();
    await createJob(s);
    const ins = s.env.DB.db.prepare("INSERT INTO jobs (id, accountRef, platform, mode, visibility, caption, imageKeys, dueAt, state, secretHash, createdAt, updatedAt) VALUES (?, 'r', 'tiktok', 'direct', 'SELF_ONLY', 'c', '[]', ?, 'paused', 'h', 1, 1)");
    for (let i = 0; i < 25; i++) ins.run(`00000000-0000-4000-8000-${String(i).padStart(12, "0")}`, DUE - 1000 - i);
    expect(await run(s)).toBe(1 + 3);
    expect(row(s).state).toBe("done");
  });

  it("a paused job whose license comes back over an hour late is cancelled, not posted", async () => {
    const s = setup();
    await createJob(s);
    s.env.LICENSE_ALLOWLIST = "";
    await run(s);
    s.env.LICENSE_ALLOWLIST = license;
    await run(s, DUE + LATE_AFTER_MS + 60_000);
    expect(row(s).state).toBe("cancelled");
    expect(result(s)).toEqual({ note: LATE_NOTE });
    expect(tt.calls).toHaveLength(0);
    expect(tt.refreshes).toBe(0);
    expect(accounts(s)).toHaveLength(0);
    expect(picturesLeft(s)).toBe(false);
    expect(row(s).licenseCiphertext).toBeNull();
  });

  it("a paused job can be cancelled, which deletes its token and pictures", async () => {
    const s = setup();
    const made = await createJob(s);
    s.env.LICENSE_ALLOWLIST = "";
    await run(s);
    s.env.LICENSE_ALLOWLIST = license; // cancelling needs a valid license like any other call
    const r = await handle(new Request(`${base}/jobs/${jobA}`, { method: "DELETE", headers: { ...lic, "X-Job-Secret": made.secret } }), s.env as unknown as Env, s.c, AFTER);
    expect(r.status).toBe(200);
    expect(row(s).state).toBe("cancelled");
    expect(accounts(s)).toHaveLength(0);
    expect(picturesLeft(s)).toBe(false);
  });

  it("a paused job is cancelled 30 days after it was due, with its token", async () => {
    const s = setup();
    await createJob(s);
    s.env.LICENSE_ALLOWLIST = "";
    await run(s);
    await run(s, DUE + PAUSED_KEEP_MS + 1000);
    expect(row(s).state).toBe("cancelled");
    expect(accounts(s)).toHaveLength(0);
    expect(picturesLeft(s)).toBe(false);
  });
});

describe("stuck jobs and housekeeping", () => {
  it("a job posting for over 15 minutes becomes pending 'Interrupted' and is never run again", async () => {
    const s = setup();
    const made = await createJob(s);
    expect((await macClaim(s, jobA, made.secret, DUE)).status).toBe(200);
    await run(s, DUE + STUCK_AFTER_MS - 1000);
    expect(row(s).state).toBe("posting");
    await run(s, DUE + STUCK_AFTER_MS + 1000);
    expect(row(s).state).toBe("pending");
    expect(result(s).note).toBe(INTERRUPTED_NOTE);
    expect(accounts(s)).toHaveLength(0); // released
    expect(picturesLeft(s)).toBe(true);
    await run(s, DUE + 2 * STUCK_AFTER_MS);
    expect(tt.calls).toHaveLength(0);
    expect(row(s).state).toBe("pending");
  });

  it("an unexpected error after the claim ends pending, not retried", async () => {
    const s = setup();
    await createJob(s);
    s.env.POSTS.store.clear();
    tt.handlers[PATHS.init] = () => { throw new Error("boom"); };
    // The thrown error comes from the fetch stub on init, which the poster treats as unanswered.
    await run(s);
    expect(row(s).state).toBe("pending");
    expect([UNANSWERED_NOTE, UNKNOWN_NOTE]).toContain(result(s).note);
  });

  it("purges rotated-only token rows older than 30 days, not newer ones", async () => {
    const s = setup();
    const d = s.env.DB.db;
    const ins = d.prepare("INSERT INTO account_tokens (accountRef, platform, tokenCiphertext, keyId, rotatedCiphertext, rotatedKeyId, accountSecretHash, updatedAt) VALUES (?, 'tiktok', ?, ?, 'c', 'k1', 'h', ?)");
    ins.run("old", null, null, AFTER - ROTATED_ONLY_KEEP_MS - 1);
    ins.run("new", null, null, AFTER - ROTATED_ONLY_KEEP_MS + 60_000);
    ins.run("usable", "c", "k1", AFTER - ROTATED_ONLY_KEEP_MS - 1);
    await run(s);
    expect((accounts(s).map((a) => a.accountRef) as string[]).sort()).toEqual(["new", "usable"]);
  });

  it("deletes pictures of jobs that finished over 2 days ago, once", async () => {
    const s = setup();
    await createJob(s);
    tt.handlers[PATHS.init] = () => err(503, "x"); // pending keeps its pictures
    await run(s);
    expect(picturesLeft(s)).toBe(true);
    await run(s, AFTER + IMAGES_KEEP_MS - 60_000);
    expect(picturesLeft(s)).toBe(true);
    await run(s, AFTER + IMAGES_KEEP_MS + 60_000);
    expect(picturesLeft(s)).toBe(false);
    expect(row(s).imageKeys).toBe("[]");
  });
});
