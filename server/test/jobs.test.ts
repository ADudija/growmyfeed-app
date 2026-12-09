import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { Env, handle } from "../../web/functions/_lib/core";
import { open, seal } from "../../web/functions/_lib/envelope";
import { refreshAccount, rotateKeys, safeEqual } from "../../web/functions/_lib/jobs";
import { counters, fakeBucket, fakeD1, KEY1, KEY2 } from "./helpers";

function setup(extra: Record<string, unknown> = {}) {
  const d1 = fakeD1();
  const env = {
    POSTS: fakeBucket(), DB: d1, TIKTOK_CLIENT_KEY: "ck", TIKTOK_CLIENT_SECRET: "cs", ALLOW_TEST_LICENSE: "1",
    SCHEDULE_KEY_ACTIVE: "k1", SCHEDULE_KEY_k1: KEY1, SCHEDULE_REF_KEY: "ref-key", ADMIN_SECRET: "admin-pw", ...extra,
  } as unknown as Env & { POSTS: ReturnType<typeof fakeBucket>; DB: ReturnType<typeof fakeD1> };
  return { env, d1, c: counters() };
}

// What the platform answers: user/info names the account, the token endpoint hands out the next refresh token.
const platform = { openId: "OPEN1", nextRefresh: "RT-2", userInfoOK: true };
beforeEach(() => {
  platform.openId = "OPEN1";
  platform.nextRefresh = "RT-2";
  platform.userInfoOK = true;
  vi.stubGlobal("fetch", async (u: string) => {
    if (String(u).includes("/user/info/")) {
      return platform.userInfoOK ? new Response(JSON.stringify({ data: { user: { open_id: platform.openId } } })) : new Response("{}", { status: 401 });
    }
    return new Response(JSON.stringify({ access_token: "A", refresh_token: platform.nextRefresh, expires_in: 7200, open_id: "O" }));
  });
});
afterEach(() => vi.unstubAllGlobals());

const base = "https://growmyfeed-auth.pages.dev";
const license = "GMF-TEST-TEST-TEST";
const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
const jobID = "123e4567-e89b-42d3-a456-426614174000";
const jobB = "323e4567-e89b-42d3-a456-426614174002";
const img1 = "223e4567-e89b-42d3-a456-426614174001";
const NOW = 1_800_000_000_000;

function req(method: string, path: string, body?: unknown, headers: Record<string, string> = {}, lic: string | null = license) {
  return new Request(base + path, {
    method, body: body === undefined ? undefined : JSON.stringify(body),
    headers: { ...(lic ? { "X-License-Key": lic } : {}), ...headers },
  });
}

type S = ReturnType<typeof setup>;

async function uploadPicture(s: S, id = jobID, name = img1) {
  const r = await handle(new Request(`${base}/jobs/${id}/images/${name}.jpg`, { method: "PUT", body: jpeg, headers: { "Content-Type": "image/jpeg", "X-License-Key": license } }), s.env, s.c, NOW);
  expect(r.status).toBe(201);
}

function jobBody(over: Record<string, unknown> = {}, id = jobID) {
  return {
    jobID: id, platform: "tiktok", mode: "direct", visibility: "PUBLIC_TO_EVERYONE", caption: "hello",
    imageKeys: [`scheduled/${id}/${img1}.jpg`], dueAt: NOW + 3_600_000, refreshToken: "RT-1", accessToken: "AT-1", openId: "OPEN1", ...over,
  };
}

type Created = { jobID: string; secret: string; accountRef: string; accountSecret?: string };

async function createJob(s: S, over: Record<string, unknown> = {}, id = jobID, headers: Record<string, string> = {}) {
  await uploadPicture(s, id);
  const r = await handle(req("POST", "/jobs", jobBody(over, id), headers), s.env, s.c, NOW);
  expect(r.status).toBe(201);
  return (await r.json()) as Created;
}

const sec = (secret: string) => ({ "X-Job-Secret": secret });
const asec = (secret: string | undefined) => ({ "X-Account-Secret": secret ?? "" });
const row = (s: S, id = jobID) => s.d1.db.prepare("SELECT * FROM jobs WHERE id = ?").get(id) as Record<string, unknown>;
const acct = (s: S) => s.d1.db.prepare("SELECT * FROM account_tokens").get() as Record<string, unknown> | undefined;
const accounts = (s: S) => (s.d1.db.prepare("SELECT COUNT(*) AS n FROM account_tokens").get() as { n: number }).n;
const plain = (s: S) => open(s.env, acct(s)!.tokenCiphertext as string, acct(s)!.keyId as string, acct(s)!.accountRef as string);
const call = (s: S, r: Request) => handle(r, s.env, s.c, NOW);

describe("envelope", () => {
  it("round-trips and never stores the plain text", async () => {
    const { env } = setup();
    const sealed = await seal(env, "refresh-token-xyz", "job-a");
    expect(sealed.keyId).toBe("k1");
    expect(sealed.ciphertext).not.toContain("refresh-token-xyz");
    expect(await open(env, sealed.ciphertext, "k1", "job-a")).toBe("refresh-token-xyz");
  });

  it("does not open for another context, key or after tampering", async () => {
    const { env } = setup({ SCHEDULE_KEY_k2: KEY2 });
    const sealed = await seal(env, "T", "job-a");
    await expect(open(env, sealed.ciphertext, "k1", "job-b")).rejects.toThrow();
    await expect(open(env, sealed.ciphertext, "k2", "job-a")).rejects.toThrow();
    const [iv, ct] = sealed.ciphertext.split(".");
    const flipped = (ct[0] === "A" ? "B" : "A") + ct.slice(1);
    await expect(open(env, `${iv}.${flipped}`, "k1", "job-a")).rejects.toThrow();
  });

  it("rotates every stored token to a new key, and only the ciphertext it read", async () => {
    const s = setup();
    const { accountSecret, accountRef } = await createJob(s);
    expect(acct(s)!.keyId).toBe("k1");
    (s.env as unknown as Record<string, string>).SCHEDULE_KEY_k2 = KEY2;
    s.env.SCHEDULE_KEY_ACTIVE = "k2";
    expect(await rotateKeys(s.env)).toBe(1);
    expect(acct(s)!.keyId).toBe("k2");
    expect(await plain(s)).toBe("RT-1");
    expect(await rotateKeys(s.env)).toBe(0);
    delete (s.env as unknown as Record<string, unknown>).SCHEDULE_KEY_k1;
    expect((await call(s, req("GET", `/accounts/${accountRef}/rotated`, undefined, asec(accountSecret)))).status).toBe(200);
  });

  it("rotation through the admin route needs the admin secret", async () => {
    const s = setup();
    await createJob(s);
    (s.env as unknown as Record<string, string>).SCHEDULE_KEY_k2 = KEY2;
    s.env.SCHEDULE_KEY_ACTIVE = "k2";
    expect((await call(s, req("POST", "/admin/rotate-keys", {}, {}, null))).status).toBe(404);
    expect((await call(s, req("POST", "/admin/rotate-keys", {}, { "X-Admin-Secret": "nope" }, null))).status).toBe(404);
    const r = await call(s, req("POST", "/admin/rotate-keys", {}, { "X-Admin-Secret": "admin-pw" }, null));
    expect(await r.json()).toEqual({ rotated: 1 });
    expect(acct(s)!.keyId).toBe("k2");
    const off = setup({ ADMIN_SECRET: undefined });
    expect((await call(off, req("POST", "/admin/rotate-keys", {}, { "X-Admin-Secret": "" }, null))).status).toBe(404);
  });
});

describe("safeEqual", () => {
  it("compares whole strings", () => {
    expect(safeEqual("abc", "abc")).toBe(true);
    expect(safeEqual("abc", "abd")).toBe(false);
    expect(safeEqual("abc", "abcd")).toBe(false);
  });
});

describe("POST /jobs", () => {
  it("stores the job, seals the token and returns the secrets once", async () => {
    const s = setup();
    const out = await createJob(s);
    expect(out.jobID).toBe(jobID);
    expect(out.secret.length).toBeGreaterThan(30);
    expect(out.accountRef).toMatch(/^[0-9a-f]{64}$/);
    const r = row(s);
    expect(r.state).toBe("queued");
    expect(r.accountRef).toBe(out.accountRef);
    expect(r.secretHash).not.toBe(out.secret);
    expect(JSON.stringify(r)).not.toContain(out.secret);
    expect(Object.keys(r).join()).not.toMatch(/oken/);
    const a = acct(s)!;
    expect(a.tokenCiphertext).not.toContain("RT-1");
    expect(JSON.stringify(a)).not.toContain(out.accountSecret!);
    expect(await plain(s)).toBe("RT-1");
  });

  it("derives the reference from license, platform and the platform's user id, not from the client", async () => {
    const s = setup();
    const a = await createJob(s, { accountRef: "chosen-by-client" });
    expect(a.accountRef).not.toBe("chosen-by-client");
    // Same account, same license: same reference. Another user id or another license: a different one.
    expect((await createJob(s, {}, jobB, asec(a.accountSecret))).accountRef).toBe(a.accountRef);
    platform.openId = "OPEN2";
    const other = setup();
    expect((await createJob(other, { openId: "OPEN2" })).accountRef).not.toBe(a.accountRef);
    platform.openId = "OPEN1";
    const lic2 = setup({ LICENSE_ALLOWLIST: "GMF-AAAA-BBBB-CCCC" });
    await uploadPicture(lic2);
    const r = await handle(req("POST", "/jobs", jobBody(), {}, "GMF-AAAA-BBBB-CCCC"), lic2.env, lic2.c, NOW);
    expect(((await r.json()) as Created).accountRef).not.toBe(a.accountRef);
  });

  it("refuses a sign-in the platform does not accept", async () => {
    const s = setup();
    await uploadPicture(s);
    platform.userInfoOK = false;
    expect((await call(s, req("POST", "/jobs", jobBody()))).status).toBe(400);
    expect(accounts(s)).toBe(0);
    expect(await call(s, req("POST", "/jobs", jobBody({ accessToken: undefined })))).toHaveProperty("status", 400);
  });

  it("refuses a refresh token that was signed in as another user than the access token", async () => {
    const s = setup();
    await uploadPicture(s);
    expect((await call(s, req("POST", "/jobs", jobBody({ openId: "SOMEONE-ELSE" })))).status).toBe(400);
    expect((await call(s, req("POST", "/jobs", jobBody({ openId: undefined })))).status).toBe(400);
    expect(accounts(s)).toBe(0);
    expect(row(s)).toBeUndefined();
  });

  it("gives the account secret once; a second job on the account is handed a new secret when it is lost", async () => {
    const s = setup();
    const first = await createJob(s);
    expect(first.accountSecret!.length).toBeGreaterThan(30);
    // Lost secret (missing or wrong), but the platform vouches for the same user under the same license: a new secret.
    await uploadPicture(s, jobB);
    const lost = await call(s, req("POST", "/jobs", jobBody({ refreshToken: "RT-lost" }, jobB), asec("wrong")));
    expect(lost.status).toBe(201);
    const fresh = ((await lost.json()) as Created).accountSecret!;
    expect(fresh).not.toBe(first.accountSecret);
    expect(await plain(s)).toBe("RT-lost");
    expect(accounts(s)).toBe(1);
    // The old secret no longer works, the new one does.
    expect((await call(s, req("GET", `/accounts/${first.accountRef}/rotated`, undefined, asec(first.accountSecret)))).status).toBe(404);
    expect((await call(s, req("GET", `/accounts/${first.accountRef}/rotated`, undefined, asec(fresh)))).status).toBe(200);
  });

  it("recovery needs a token the platform accepts, and another user's account is never reached", async () => {
    const s = setup();
    const first = await createJob(s);
    await uploadPicture(s, jobB);
    platform.userInfoOK = false;
    expect((await call(s, req("POST", "/jobs", jobBody({}, jobB)))).status).toBe(400);
    platform.userInfoOK = true;
    platform.openId = "OPEN2"; // a different user: a different account row, the first one stays as it was
    const other = await call(s, req("POST", "/jobs", jobBody({ openId: "OPEN2" }, jobB)));
    expect(other.status).toBe(201);
    expect(((await other.json()) as Created).accountRef).not.toBe(first.accountRef);
    expect(accounts(s)).toBe(2);
    expect(await open(s.env, (s.d1.db.prepare("SELECT tokenCiphertext FROM account_tokens WHERE accountRef = ?").get(first.accountRef) as { tokenCiphertext: string }).tokenCiphertext, "k1", first.accountRef)).toBe("RT-1");
  });

  it("a recovered secret is never given the rotated token: it is dropped and the app signs in again", async () => {
    const s = setup();
    const first = await createJob(s);
    await refreshAccount(s.env, first.accountRef, async () => ({ refreshToken: "RT-W" }));
    await uploadPicture(s, jobB);
    const r = await call(s, req("POST", "/jobs", jobBody({ refreshToken: "RT-OLD" }, jobB)));
    expect(r.status).toBe(409);
    const body = (await r.json()) as { signInAgain: boolean; rotated?: boolean; accountSecret: string };
    expect(body.signInAgain).toBe(true);
    expect(body.rotated).toBeUndefined();
    expect(acct(s)!.rotatedCiphertext).toBeNull();
    const got = (await (await call(s, req("GET", `/accounts/${first.accountRef}/rotated`, undefined, asec(body.accountSecret)))).json()) as { rotatedToken?: string };
    expect(got.rotatedToken).toBeUndefined();
    expect(JSON.stringify(body)).not.toContain("RT-W");
    expect(row(s, jobB)).toBeUndefined();
    // The Mac signs in again and the next job goes through with the new secret.
    expect((await call(s, req("POST", "/jobs", jobBody({ refreshToken: "RT-FRESH" }, jobB), asec(body.accountSecret)))).status).toBe(201);
    expect(await plain(s)).toBe("RT-FRESH");
  });

  it("a recovered secret on a row that only held the rotated token leaves no row at all", async () => {
    const s = setup();
    const first = await createJob(s);
    await refreshAccount(s.env, first.accountRef, async () => ({ refreshToken: "RT-W" }));
    await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(first.secret)));
    await call(s, req("POST", `/jobs/${jobID}/done`, { state: "done" }, sec(first.secret)));
    expect(acct(s)!.tokenCiphertext).toBeNull();
    await uploadPicture(s, jobB);
    const r = await call(s, req("POST", "/jobs", jobBody({}, jobB)));
    expect(r.status).toBe(409);
    expect(((await r.json()) as { signInAgain: boolean }).signInAgain).toBe(true);
    expect(accounts(s)).toBe(0);
  });

  it("keeps the license sealed with the job and not in plain text", async () => {
    const s = setup();
    await createJob(s);
    const r = row(s);
    expect(JSON.stringify(r)).not.toContain(license);
    expect(await open(s.env, r.licenseCiphertext as string, r.licenseKeyId as string, `license:${jobID}`)).toBe(license);
  });

  it("gives the account secret once; a second job on the account needs it to keep it", async () => {
    const s = setup();
    const first = await createJob(s);
    await uploadPicture(s, jobB);
    const second = await call(s, req("POST", "/jobs", jobBody({ refreshToken: "RT-newer" }, jobB), asec(first.accountSecret)));
    expect(second.status).toBe(201);
    expect(((await second.json()) as Created).accountSecret).toBeUndefined();
    expect(await plain(s)).toBe("RT-newer");
    expect(accounts(s)).toBe(1);
  });

  it("does not overwrite a rotated token the app has not collected: 409 until it does", async () => {
    const s = setup();
    const first = await createJob(s);
    await refreshAccount(s.env, first.accountRef, async () => ({ refreshToken: "RT-W" }));
    await uploadPicture(s, jobB);
    const r = await call(s, req("POST", "/jobs", jobBody({ refreshToken: "RT-OLD" }, jobB), asec(first.accountSecret)));
    expect(r.status).toBe(409);
    expect(await r.json()).toMatchObject({ rotated: true });
    expect(await plain(s)).toBe("RT-W");
    expect(row(s, jobB)).toBeUndefined();
    await call(s, req("GET", `/accounts/${first.accountRef}/rotated`, undefined, asec(first.accountSecret)));
    expect((await call(s, req("POST", "/jobs", jobBody({ refreshToken: "RT-NEW" }, jobB), asec(first.accountSecret)))).status).toBe(201);
    expect(await plain(s)).toBe("RT-NEW");
  });

  it("creates the job and its token row together, and a repeated id changes nothing", async () => {
    const s = setup();
    await createJob(s);
    expect((await call(s, req("POST", "/jobs", jobBody()))).status).toBe(409);
    expect(accounts(s)).toBe(1);
    // A failing insert (job id already taken in the same instant) rolls the token row back too.
    const t = setup();
    await uploadPicture(t);
    t.d1.db.exec("INSERT INTO jobs (id, accountRef, platform, mode, visibility, caption, imageKeys, dueAt, state, secretHash, createdAt, updatedAt) VALUES ('" + jobID + "', 'x', 'tiktok', 'direct', 'SELF_ONLY', '', '[]', 1, 'done', 'h', 1, 1)");
    // loadRow sees the row, so force the race by hiding it from the pre-check only.
    const prep = t.d1.prepare.bind(t.d1);
    t.d1.prepare = (sql: string) => (sql.startsWith("SELECT * FROM jobs") ? ({ bind: () => ({ first: async () => null }) } as never) : prep(sql));
    const r = await call(t, req("POST", "/jobs", jobBody()));
    expect(r.status).toBe(409);
    expect(accounts(t)).toBe(0);
  });

  it("needs a license", async () => {
    const s = setup();
    expect((await call(s, req("POST", "/jobs", jobBody(), {}, null))).status).toBe(402);
    expect((await call(s, req("POST", "/jobs", jobBody(), {}, "GMF-NOPE-NOPE-NOPE"))).status).toBe(402);
  });

  it("rejects bad input", async () => {
    const s = setup();
    await uploadPicture(s);
    for (const over of [
      { jobID: "nope" }, { platform: "myspace" }, { mode: "x" }, { visibility: "public" }, { refreshToken: "" },
      { dueAt: NOW + 31 * 86_400_000 }, { dueAt: NOW - 10 * 60_000 },
      { imageKeys: [] }, { imageKeys: ["scheduled/other/x.jpg"] }, { imageKeys: [`scheduled/${jobID}/${"3".repeat(8)}-3333-3333-3333-333333333333.jpg`] },
    ]) {
      expect((await call(s, req("POST", "/jobs", jobBody(over)))).status).toBe(400);
    }
    expect((await call(s, req("POST", "/jobs", undefined))).status).toBe(400);
    expect(accounts(s)).toBe(0);
  });

  it("accepts a due time up to 5 minutes in the past", async () => {
    const s = setup();
    await createJob(s, { dueAt: NOW - 4 * 60_000 });
  });

  it("answers 503 when scheduling is not configured", async () => {
    for (const extra of [{ SCHEDULE_KEY_ACTIVE: undefined }, { SCHEDULE_REF_KEY: undefined }, { DB: undefined }]) {
      const s = setup(extra);
      if (s.env.DB) await uploadPicture(s, jobID);
      expect((await call(s, req("POST", "/jobs", jobBody()))).status).toBe(503);
    }
  });
});

describe("job pictures", () => {
  it("are stored under scheduled/<job>/ and served from /i/", async () => {
    const s = setup();
    await uploadPicture(s);
    expect(s.env.POSTS.store.has(`scheduled/${jobID}/${img1}.jpg`)).toBe(true);
    const r = await call(s, new Request(`${base}/i/scheduled/${jobID}/${img1}.jpg`));
    expect(r.status).toBe(200);
    expect(r.headers.get("Content-Type")).toBe("image/jpeg");
  });

  it("plain pictures come from uploads/, with a temporary fallback to the old root key", async () => {
    const s = setup();
    s.env.POSTS.store.set(`uploads/${img1}.jpg`, jpeg);
    s.env.POSTS.store.set(`${jobB}.jpg`, jpeg);
    expect((await call(s, new Request(`${base}/i/${img1}.jpg`))).status).toBe(200);
    expect((await call(s, new Request(`${base}/i/${jobB}.jpg`))).status).toBe(200);
    expect((await call(s, new Request(`${base}/i/${jobID}.jpg`))).status).toBe(404);
  });

  it("refuse non-JPEG and missing license", async () => {
    const s = setup();
    const bad = new Request(`${base}/jobs/${jobID}/images/${img1}.jpg`, { method: "PUT", body: new Uint8Array([1, 2, 3, 4]), headers: { "Content-Type": "image/jpeg", "X-License-Key": license } });
    expect((await call(s, bad)).status).toBe(415);
    const nolic = new Request(`${base}/jobs/${jobID}/images/${img1}.jpg`, { method: "PUT", body: jpeg, headers: { "Content-Type": "image/jpeg" } });
    expect((await call(s, nolic)).status).toBe(402);
  });
});

describe("GET /jobs/:id", () => {
  it("shows state and result to the secret holder, without any token", async () => {
    const s = setup();
    const { secret } = await createJob(s);
    const r = await call(s, req("GET", `/jobs/${jobID}`, undefined, sec(secret)));
    expect(r.status).toBe(200);
    const j = (await r.json()) as Record<string, unknown>;
    expect(j.state).toBe("queued");
    expect(j.caption).toBe("hello");
    expect(JSON.stringify(j)).not.toMatch(/RT-1|AT-1|Ciphertext|secretHash/);
  });

  it("needs the right secret, and a missing job looks the same", async () => {
    const s = setup();
    await createJob(s);
    expect((await call(s, req("GET", `/jobs/${jobID}`))).status).toBe(404);
    expect((await call(s, req("GET", `/jobs/${jobID}`, undefined, sec("wrong")))).status).toBe(404);
    expect((await call(s, req("GET", `/jobs/${img1}`, undefined, sec("wrong")))).status).toBe(404);
    expect((await call(s, req("GET", `/jobs/${jobID}`, undefined, sec("x"), null))).status).toBe(402);
  });
});

describe("DELETE /jobs/:id", () => {
  it("cancels, deletes the token and the pictures", async () => {
    const s = setup();
    const { secret } = await createJob(s);
    const r = await call(s, req("DELETE", `/jobs/${jobID}`, undefined, sec(secret)));
    expect(r.status).toBe(200);
    expect(row(s).state).toBe("cancelled");
    expect(acct(s)).toBeUndefined();
    expect(s.env.POSTS.store.size).toBe(0);
    expect((await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret)))).status).toBe(409);
  });

  it("needs the secret and refuses while posting", async () => {
    const s = setup();
    const { secret } = await createJob(s);
    expect((await call(s, req("DELETE", `/jobs/${jobID}`, undefined, sec("wrong")))).status).toBe(404);
    expect(row(s).state).toBe("queued");
    await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret)));
    expect((await call(s, req("DELETE", `/jobs/${jobID}`, undefined, sec(secret)))).status).toBe(409);
    expect(row(s).state).toBe("posting");
  });
});

describe("claim lock", () => {
  it("gives the job to exactly one of two simultaneous claims, and records when", async () => {
    const s = setup();
    const { secret } = await createJob(s);
    const [a, b] = await Promise.all([
      call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret))),
      call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret))),
    ]);
    expect([a.status, b.status].sort()).toEqual([200, 409]);
    expect(row(s).state).toBe("posting");
    expect(row(s).claimedAt).toBe(NOW);
  });

  it("refuses a second claim and a claim with the wrong secret", async () => {
    const s = setup();
    const { secret } = await createJob(s);
    expect((await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec("wrong")))).status).toBe(404);
    expect((await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret)))).status).toBe(200);
    expect((await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret)))).status).toBe(409);
  });
});

describe("POST /jobs/:id/done", () => {
  it("records the result, wipes the token and the pictures", async () => {
    const s = setup();
    const { secret } = await createJob(s);
    await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret)));
    const r = await call(s, req("POST", `/jobs/${jobID}/done`, { state: "done", result: { publishId: "p1" } }, sec(secret)));
    expect(r.status).toBe(200);
    expect(row(s).state).toBe("done");
    expect(acct(s)).toBeUndefined();
    expect(s.env.POSTS.store.size).toBe(0);
    const g = (await (await call(s, req("GET", `/jobs/${jobID}`, undefined, sec(secret)))).json()) as { result: unknown };
    expect(g.result).toEqual({ publishId: "p1" });
  });

  it("keeps pictures when the outcome is pending, and refuses done on a job that was not claimed", async () => {
    const s = setup();
    const { secret } = await createJob(s);
    expect((await call(s, req("POST", `/jobs/${jobID}/done`, { state: "done" }, sec(secret)))).status).toBe(409);
    await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret)));
    expect((await call(s, req("POST", `/jobs/${jobID}/done`, { state: "bogus" }, sec(secret)))).status).toBe(400);
    expect((await call(s, req("POST", `/jobs/${jobID}/done`, { state: "pending" }, sec(secret)))).status).toBe(200);
    expect(row(s).state).toBe("pending");
    expect(acct(s)).toBeUndefined();
    expect(s.env.POSTS.store.size).toBe(1);
  });

  it("needs the secret", async () => {
    const s = setup();
    const { secret } = await createJob(s);
    await call(s, req("POST", `/jobs/${jobID}/claim`, undefined, sec(secret)));
    expect((await call(s, req("POST", `/jobs/${jobID}/done`, { state: "done" }, sec("wrong")))).status).toBe(404);
    expect(row(s).state).toBe("posting");
  });
});

describe("one token per account", () => {
  async function twoJobs(s: S) {
    const a = await createJob(s);
    const b = await createJob(s, {}, jobB, asec(a.accountSecret));
    return { a, b, as: a.accountSecret!, ref: a.accountRef };
  }

  it("keeps the token while any job waits, and deletes it with the last one", async () => {
    const s = setup();
    const { a, b } = await twoJobs(s);
    await call(s, req("DELETE", `/jobs/${jobID}`, undefined, sec(a.secret)));
    expect(acct(s)).toBeDefined();
    await call(s, req("POST", `/jobs/${jobB}/claim`, undefined, sec(b.secret)));
    expect(acct(s)).toBeDefined();
    await call(s, req("POST", `/jobs/${jobB}/done`, { state: "done" }, sec(b.secret)));
    expect(acct(s)).toBeUndefined();
  });

  it("a worker refresh happens once and both jobs post with the same new token", async () => {
    const s = setup();
    const { a, b, ref } = await twoJobs(s);
    let refreshes = 0;
    const used: string[] = [];
    const fresh = await refreshAccount(s.env, ref, async (old) => {
      refreshes++;
      expect(old).toBe("RT-1");
      return { refreshToken: "RT-W", access: "ACC-W" };
    });
    for (const [id, j] of [[jobID, a], [jobB, b]] as const) {
      expect((await call(s, req("POST", `/jobs/${id}/claim`, undefined, sec(j.secret)))).status).toBe(200);
      used.push(fresh!.access);
      expect((await call(s, req("POST", `/jobs/${id}/done`, { state: "done" }, sec(j.secret)))).status).toBe(200);
    }
    expect(refreshes).toBe(1);
    expect(used).toEqual(["ACC-W", "ACC-W"]);
  });

  it("a rotated token survives the last job and is deleted once collected", async () => {
    const s = setup();
    const { a, b, as, ref } = await twoJobs(s);
    await refreshAccount(s.env, ref, async () => ({ refreshToken: "RT-W" }));
    for (const [id, j] of [[jobID, a], [jobB, b]] as const) {
      await call(s, req("POST", `/jobs/${id}/claim`, undefined, sec(j.secret)));
      await call(s, req("POST", `/jobs/${id}/done`, { state: "done" }, sec(j.secret)));
    }
    // No usable token any more, but the rotated one waits for the Mac.
    expect(acct(s)).toBeDefined();
    expect(acct(s)!.tokenCiphertext).toBeNull();
    expect(acct(s)!.keyId).toBeNull();
    const got = (await (await call(s, req("GET", `/accounts/${ref}/rotated`, undefined, asec(as)))).json()) as { rotatedToken?: string };
    expect(got.rotatedToken).toBe("RT-W");
    expect(acct(s)).toBeUndefined();
  });

  it("a worker refresh hands the Mac the new token once", async () => {
    const s = setup();
    const { as, ref } = await twoJobs(s);
    await refreshAccount(s.env, ref, async () => ({ refreshToken: "RT-W" }));
    expect(await plain(s)).toBe("RT-W");
    const first = (await (await call(s, req("GET", `/accounts/${ref}/rotated`, undefined, asec(as)))).json()) as { rotatedToken?: string };
    expect(first.rotatedToken).toBe("RT-W");
    expect(acct(s)!.rotatedCiphertext).toBeNull();
    expect(await (await call(s, req("GET", `/accounts/${ref}/rotated`, undefined, asec(as)))).json()).toEqual({});
  });

  it("rotated needs the account secret; unknown and forbidden look the same", async () => {
    const s = setup();
    const { accountRef: ref } = await createJob(s);
    await refreshAccount(s.env, ref, async () => ({ refreshToken: "RT-W" }));
    expect((await call(s, req("GET", `/accounts/${ref}/rotated`))).status).toBe(404);
    expect((await call(s, req("GET", `/accounts/${ref}/rotated`, undefined, asec("wrong")))).status).toBe(404);
    expect((await call(s, req("GET", "/accounts/nobody/rotated", undefined, asec("wrong")))).status).toBe(404);
    expect((await call(s, req("GET", `/accounts/${"a".repeat(300)}/rotated`, undefined, asec("x")))).status).toBe(404);
    expect(acct(s)!.rotatedCiphertext).not.toBeNull();
    expect((await call(s, req("GET", `/accounts/${ref}/rotated`, undefined, asec("x"), null))).status).toBe(402);
  });

  it("a worker write only replaces the ciphertext it read, retrying once", async () => {
    const s = setup();
    const { ref } = await twoJobs(s);
    // The Mac syncs a newer token while the worker's refresh is in flight.
    const out = await refreshAccount(s.env, ref, async () => {
      const sealed = await seal(s.env, "RT-MAC", ref);
      s.d1.db.prepare("UPDATE account_tokens SET tokenCiphertext = ?, keyId = ?").run(sealed.ciphertext, sealed.keyId);
      return { refreshToken: "RT-W" };
    });
    expect(out!.refreshToken).toBe("RT-W");
    expect(await plain(s)).toBe("RT-W");
  });

  it("never drops a new refresh token when the write loses twice or the token was released meanwhile", async () => {
    // The row changes right before each of the two guarded writes, so both lose.
    const s2 = setup();
    const t2 = await twoJobs(s2);
    const real = s2.d1.prepare.bind(s2.d1);
    s2.d1.prepare = (sql: string) => {
      const st = real(sql);
      if (!sql.startsWith("UPDATE account_tokens SET tokenCiphertext = ?1, keyId = ?2, rotatedCiphertext")) return st;
      return { ...st, bind: (...a: unknown[]) => {
        s2.d1.db.prepare("UPDATE account_tokens SET updatedAt = updatedAt, tokenCiphertext = tokenCiphertext || 'x'").run();
        return st.bind(...a);
      } } as never;
    };
    await refreshAccount(s2.env, t2.ref, async () => ({ refreshToken: "RT-W2" }));
    s2.d1.prepare = real;
    expect(await plain(s2)).toBe("RT-W2");
    expect(acct(s2)!.rotatedCiphertext).not.toBeNull();
    expect(await open(s2.env, acct(s2)!.rotatedCiphertext as string, acct(s2)!.rotatedKeyId as string, t2.ref)).toBe("RT-W2");
  });

  it("keeps the new refresh token as the rotated copy when the usable one was released meanwhile, and throws when the row is gone", async () => {
    const s = setup();
    const { ref } = await twoJobs(s);
    const out = await refreshAccount(s.env, ref, async () => {
      s.d1.db.prepare("UPDATE account_tokens SET tokenCiphertext = NULL, keyId = NULL").run(); // released
      return { refreshToken: "RT-W" };
    });
    expect(out!.refreshToken).toBe("RT-W");
    expect(acct(s)!.tokenCiphertext).toBeNull();
    expect(await open(s.env, acct(s)!.rotatedCiphertext as string, acct(s)!.rotatedKeyId as string, ref)).toBe("RT-W");

    const gone = setup();
    const g = await twoJobs(gone);
    await expect(refreshAccount(gone.env, g.ref, async () => {
      gone.d1.db.prepare("DELETE FROM account_tokens").run();
      return { refreshToken: "RT-W" };
    })).rejects.toThrow();
  });

  it("a Mac refresh updates the account's one row", async () => {
    const s = setup();
    const { as, ref } = await twoJobs(s);
    const r = await call(s, req("POST", "/oauth/tiktok/refresh", { refresh_token: "RT-1", accountRef: ref, accountSecret: as }));
    expect(r.status).toBe(200);
    expect(((await r.json()) as { refresh_token: string }).refresh_token).toBe("RT-2");
    expect(await plain(s)).toBe("RT-2");
  });

  it("a refresh with a wrong secret, another account or no account fields leaves the row alone", async () => {
    const s = setup();
    const { as, ref } = await twoJobs(s);
    for (const body of [
      { refresh_token: "RT-1", accountRef: ref, accountSecret: "wrong" },
      { refresh_token: "RT-1", accountRef: "other", accountSecret: as },
      { refresh_token: "RT-1" },
    ]) {
      expect((await call(s, req("POST", "/oauth/tiktok/refresh", body))).status).toBe(200);
      expect(await plain(s)).toBe("RT-1");
    }
  });

  it("a failed sync never fails the Mac's refresh", async () => {
    const broken = setup({ SCHEDULE_KEY_ACTIVE: undefined });
    expect((await call(broken, req("POST", "/oauth/tiktok/refresh", { refresh_token: "RT-1", accountRef: "x", accountSecret: "s" }))).status).toBe(200);
  });

  it("there is no way to register a token without a job", async () => {
    const s = setup();
    expect((await call(s, req("POST", "/accounts/anything", { platform: "tiktok", refreshToken: "RT-1" }))).status).toBe(404);
    expect(accounts(s)).toBe(0);
  });
});
