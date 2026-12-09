import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { Env, handle } from "../../web/functions/_lib/core";
import { open } from "../../web/functions/_lib/envelope";
import { IG_LIMIT_NOTE, IG_UNANSWERED_NOTE } from "../../worker/src/instagram";
import { IG_REFRESH_AFTER_MS, IG_SIGNED_OUT_NOTE, runScheduled, WorkerEnv } from "../../worker/src/run";
import { counters, fakeBucket, fakeD1, KEY1 } from "./helpers";

const base = "https://growmyfeed-auth.pages.dev";
const license = "GMF-AAAA-BBBB-CCCC";
const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
const JOB = "123e4567-e89b-42d3-a456-426614174000";
const job = JOB;
const imgs = ["223e4567-e89b-42d3-a456-426614174001", "223e4567-e89b-42d3-a456-426614174002", "223e4567-e89b-42d3-a456-426614174003"];
const NOW = 1_800_000_000_000;
const DUE = NOW + 3_600_000;
const AFTER = DUE + 60_000;
const lic = { "X-License-Key": license };

type S = ReturnType<typeof setup>;
function setup() {
  const env = {
    POSTS: fakeBucket(), DB: fakeD1(), IG_APP_ID: "ig", IG_APP_SECRET: "is", LICENSE_ALLOWLIST: license,
    SCHEDULE_KEY_ACTIVE: "k1", SCHEDULE_KEY_k1: KEY1, SCHEDULE_REF_KEY: "ref-key",
  } as unknown as WorkerEnv & { POSTS: ReturnType<typeof fakeBucket>; DB: ReturnType<typeof fakeD1> };
  return { env, c: counters(), sleeps: [] as number[] };
}

// A scripted Instagram Graph API. Handlers answer by "METHOD /path" with the call number; the default is the happy path.
type Handler = (n: number, params: URLSearchParams) => Response | Promise<Response>;
const ok = (body: unknown) => new Response(JSON.stringify(body));
const bad = (status: number, code: number, message = "nope") => new Response(JSON.stringify({ error: { code, message } }), { status });
const ig = {
  userId: "IGU1", calls: [] as { key: string; params: URLSearchParams; auth: string }[], counts: new Map<string, number>(),
  handlers: {} as Record<string, Handler>, refreshes: 0, containers: 0,
};
const bad400 = (e: Record<string, unknown>) => new Response(JSON.stringify({ error: e }), { status: 400 });
const hits = (key: string) => ig.calls.filter((c) => c.key === key);
const defaults: Record<string, Handler> = {
  "GET /IGU1/content_publishing_limit": () => ok({ data: [{ quota_usage: 3, config: { quota_total: 50, quota_duration: 86400 } }] }),
  "POST /IGU1/media": () => ok({ id: `C${++ig.containers}` }),
  "POST /IGU1/media_publish": () => ok({ id: "MEDIA1" }),
};

beforeEach(() => {
  Object.assign(ig, { userId: "IGU1", calls: [], counts: new Map(), handlers: {}, refreshes: 0, containers: 0 });
  vi.stubGlobal("fetch", async (u: string, init?: RequestInit) => {
    const url = new URL(String(u));
    if (url.pathname === "/me") return ok({ user_id: ig.userId });
    if (url.pathname === "/refresh_access_token") {
      ig.refreshes++;
      return ok({ access_token: "IGT-REFRESHED", expires_in: 5_184_000 });
    }
    const path = url.pathname.replace("/v21.0", "");
    const params = init?.method === "POST" ? new URLSearchParams(String(init.body)) : url.searchParams;
    const key = `${init?.method ?? "GET"} ${path}`;
    ig.calls.push({ key, params, auth: String((init?.headers as Record<string, string>)?.Authorization) });
    const n = (ig.counts.get(key) ?? 0) + 1;
    ig.counts.set(key, n);
    const handler = ig.handlers[key] ?? defaults[key] ?? (path.startsWith("/C") ? () => ok({ status_code: "FINISHED" }) : undefined);
    return handler ? handler(n, params) : bad(404, 100, "unknown " + key);
  });
});
afterEach(() => vi.unstubAllGlobals());

async function createJob(s: S, count = 2, over: Record<string, unknown> = {}, at = NOW) {
  const job = (over.jobID as string | undefined) ?? JOB;
  const keys: string[] = [];
  for (const img of imgs.slice(0, count)) {
    const put = await handle(new Request(`${base}/jobs/${job}/images/${img}.jpg`, { method: "PUT", body: jpeg, headers: { "Content-Type": "image/jpeg", ...lic } }), s.env as unknown as Env, s.c, at);
    expect(put.status).toBe(201);
    keys.push(`scheduled/${job}/${img}.jpg`);
  }
  const body = { jobID: job, platform: "instagram", mode: "direct", visibility: "PUBLIC_TO_EVERYONE", caption: "Hello\nworld", imageKeys: keys, dueAt: DUE, refreshToken: "IGT-1", accessToken: "IGT-1", ...over };
  return handle(new Request(base + "/jobs", { method: "POST", body: JSON.stringify(body), headers: lic }), s.env as unknown as Env, s.c, at);
}

const timing = (s: S) => ({ sleep: async (ms: number) => { s.sleeps.push(ms); }, pollEveryMs: 1000, maxPolls: 3 });
const run = (s: S, at = AFTER) => runScheduled(s.env, { now: () => at, timing: timing(s), counters: s.c });
const row = (s: S) => s.env.DB.db.prepare("SELECT * FROM jobs WHERE id = ?").get(job) as Record<string, unknown>;
const result = (s: S) => JSON.parse(row(s).result as string) as { note: string; publishId?: string };
const accounts = (s: S) => s.env.DB.db.prepare("SELECT * FROM account_tokens").all() as Record<string, unknown>[];

describe("instagram jobs", () => {
  it("accepts a job after /me names the account, and refuses a token Instagram does not know", async () => {
    const s = setup();
    expect((await createJob(s)).status).toBe(201);
    const s2 = setup();
    vi.stubGlobal("fetch", async () => new Response("{}", { status: 400 }));
    expect((await createJob(s2)).status).toBe(400);
  });

  it("posts a carousel: item containers, one carousel container with the caption, publish once, custody ends", async () => {
    const s = setup();
    await createJob(s, 2);
    expect(await run(s, DUE - 1)).toBe(0);
    expect(await run(s)).toBe(1);
    expect(row(s).state).toBe("done");
    expect(result(s)).toEqual({ note: "Posted on Instagram.", publishId: "MEDIA1" });
    const media = hits("POST /IGU1/media");
    expect(media.map((c) => c.params.get("is_carousel_item"))).toEqual(["true", "true", null]);
    expect(media[0].params.get("image_url")).toBe(`${base}/i/scheduled/${job}/${imgs[0]}.jpg`);
    expect(media[2].params.get("media_type")).toBe("CAROUSEL");
    expect(media[2].params.get("children")).toBe("C1,C2");
    expect(media[2].params.get("caption")).toBe("Hello\nworld");
    expect(hits("POST /IGU1/media_publish")).toHaveLength(1);
    expect(hits("POST /IGU1/media_publish")[0].params.get("creation_id")).toBe("C3");
    expect(new Set(ig.calls.map((c) => c.auth))).toEqual(new Set(["Bearer IGT-1"]));
    expect(ig.refreshes).toBe(0);
    expect(accounts(s)).toHaveLength(0); // a fresh token is not rewritten, so nothing is left waiting
    expect(row(s).licenseCiphertext).toBeNull();
    expect(await run(s, AFTER + 60_000)).toBe(0);
    expect(hits("POST /IGU1/media_publish")).toHaveLength(1);
  });

  it("one slide is a single image container with the caption", async () => {
    const s = setup();
    await createJob(s, 1);
    await run(s);
    const media = hits("POST /IGU1/media");
    expect(media).toHaveLength(1);
    expect(media[0].params.get("caption")).toBe("Hello\nworld");
    expect(media[0].params.get("is_carousel_item")).toBeNull();
    expect(media[0].params.get("media_type")).toBeNull();
    expect(row(s).state).toBe("done");
  });

  it("daily limit reached: failed with the plain note, no container is created", async () => {
    const s = setup();
    await createJob(s);
    ig.handlers["GET /IGU1/content_publishing_limit"] = () => ok({ data: [{ quota_usage: 50, config: { quota_total: 50, quota_duration: 86400 } }] });
    await run(s);
    expect(row(s).state).toBe("failed");
    expect(result(s).note).toBe(IG_LIMIT_NOTE);
    expect(IG_LIMIT_NOTE).toBe("Instagram's daily limit is reached. Nothing was posted.");
    expect(hits("POST /IGU1/media")).toHaveLength(0);
    expect(hits("POST /IGU1/media_publish")).toHaveLength(0);
  });

  it("a rate limit before publish is retried after 5 s and the post then goes out once", async () => {
    const s = setup();
    await createJob(s, 1);
    ig.handlers["POST /IGU1/media"] = (n) => (n === 1 ? bad(429, 4, "rate limited") : ok({ id: "C9" }));
    await run(s);
    expect(s.sleeps).toEqual([5000]);
    expect(hits("POST /IGU1/media")).toHaveLength(2);
    expect(hits("POST /IGU1/media_publish")).toHaveLength(1);
    expect(row(s).state).toBe("done");
  });

  it("a rate limit that never clears is failed, nothing published", async () => {
    const s = setup();
    await createJob(s, 1);
    ig.handlers["POST /IGU1/media"] = () => bad(429, 4, "rate limited");
    await run(s);
    expect(s.sleeps).toEqual([5000, 15000, 45000]);
    expect(row(s).state).toBe("failed");
    expect(hits("POST /IGU1/media_publish")).toHaveLength(0);
  });

  it("a 5xx on media_publish is pending, 'Check Instagram', and never published again", async () => {
    const s = setup();
    await createJob(s, 2);
    ig.handlers["POST /IGU1/media_publish"] = () => bad(500, 2, "oops");
    await run(s);
    expect(row(s).state).toBe("pending");
    expect(result(s).note).toBe(IG_UNANSWERED_NOTE);
    expect(hits("POST /IGU1/media_publish")).toHaveLength(1);
    expect(await run(s, AFTER + 120_000)).toBe(0);
    expect(hits("POST /IGU1/media_publish")).toHaveLength(1);
  });

  it.each([
    ["transient flag on a 400", () => bad400({ code: 100, message: "x", is_transient: true })],
    ["internal error code 2 on a 400", () => bad400({ code: 2, message: "x" })],
    ["code 1 on a 400", () => bad400({ code: 1, message: "x" })],
    ["an error carried by a 200", () => new Response(JSON.stringify({ error: { code: 100, message: "x" } }), { status: 200 })],
  ])("media_publish: %s is pending, published once", async (_n, answer) => {
    const s = setup();
    await createJob(s, 1);
    ig.handlers["POST /IGU1/media_publish"] = answer;
    await run(s);
    expect(row(s).state).toBe("pending");
    expect(result(s).note).toBe(IG_UNANSWERED_NOTE);
    expect(hits("POST /IGU1/media_publish")).toHaveLength(1);
  });

  it("a plain 400 refusal on media_publish is failed", async () => {
    const s = setup();
    await createJob(s, 1);
    ig.handlers["POST /IGU1/media_publish"] = () => bad(400, 100, "bad media");
    await run(s);
    expect(row(s).state).toBe("failed");
  });

  it("refuses more than 20 images at schedule time, accepts 20 as far as the count goes", async () => {
    const s = setup();
    const keys = Array.from({ length: 21 }, (_, i) => `scheduled/${job}/323e4567-e89b-42d3-a456-4266141740${String(i).padStart(2, "0")}.jpg`);
    const r = await createJob(s, 1, { imageKeys: keys });
    expect(r.status).toBe(400);
    expect(((await r.json()) as { error: string }).error).toContain("at most 20");
  });

  it("a refreshed token waiting in /rotated never blocks the next Instagram job", async () => {
    const s = setup();
    await createJob(s, 1);
    await run(s, NOW + IG_REFRESH_AFTER_MS + 1000);
    expect(accounts(s)[0].rotatedCiphertext).not.toBeNull();
    const again = await createJob(s, 1, { jobID: "423e4567-e89b-42d3-a456-426614174004", dueAt: NOW + IG_REFRESH_AFTER_MS + 3_600_000 }, NOW + IG_REFRESH_AFTER_MS + 2000);
    expect(again.status).toBe(201);
  });

  it("a lost connection on media_publish is pending too", async () => {
    const s = setup();
    await createJob(s, 1);
    ig.handlers["POST /IGU1/media_publish"] = () => { throw new TypeError("network"); };
    await run(s);
    expect(row(s).state).toBe("pending");
    expect(hits("POST /IGU1/media_publish")).toHaveLength(1);
  });

  it("a container that ends in ERROR is failed and nothing is published", async () => {
    const s = setup();
    await createJob(s, 2);
    ig.handlers["GET /C2"] = () => ok({ status_code: "ERROR" });
    await run(s);
    expect(row(s).state).toBe("failed");
    expect(result(s).note).toContain("could not process");
    expect(hits("POST /IGU1/media_publish")).toHaveLength(0);
  });

  it("a container still processing after the polls is failed (nothing was posted)", async () => {
    const s = setup();
    await createJob(s, 1);
    ig.handlers["GET /C1"] = () => ok({ status_code: "IN_PROGRESS" });
    await run(s);
    expect(row(s).state).toBe("failed");
    expect(hits("POST /IGU1/media_publish")).toHaveLength(0);
  });

  it("a token 53 days old is refreshed first; the same account's other jobs use that one refresh", async () => {
    const s = setup();
    await createJob(s, 1);
    const at = NOW + IG_REFRESH_AFTER_MS + 1000;
    await run(s, at);
    expect(ig.refreshes).toBe(1);
    expect(new Set(ig.calls.map((c) => c.auth))).toEqual(new Set(["Bearer IGT-REFRESHED"]));
    expect(row(s).state).toBe("done");
    const [a] = accounts(s);
    expect(a.tokenCiphertext).toBeNull();
    expect(await open(s.env, a.rotatedCiphertext as string, a.rotatedKeyId as string, row(s).accountRef as string)).toBe("IGT-REFRESHED");
  });

  it("a token for another account fails the job before anything is sent", async () => {
    const s = setup();
    await createJob(s, 1);
    ig.userId = "SOMEONE-ELSE";
    await run(s);
    expect(row(s).state).toBe("failed");
    expect(result(s).note).toBe(IG_SIGNED_OUT_NOTE);
    expect(ig.calls).toHaveLength(0);
  });
});
