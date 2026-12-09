import { afterEach, describe, expect, it, vi } from "vitest";
import { CounterStore, Env, handle, UPLOADS_PER_HOUR } from "../../web/functions/_lib/core";

const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
const uuid = "123e4567-e89b-42d3-a456-426614174000";

function fakeBucket() {
  const store = new Map<string, Uint8Array>();
  return {
    store,
    async head(k: string) { return store.has(k) ? {} : null; },
    async put(k: string, v: Uint8Array) { store.set(k, v); },
    async get(k: string) {
      const v = store.get(k);
      return v ? { size: v.length, body: v } : null;
    },
  };
}

function counters(): CounterStore {
  const m = new Map<string, number>();
  return { async get(k) { return m.get(k) ?? 0; }, async set(k, v) { m.set(k, v); } };
}

function env(extra: Partial<Env> = {}): Env & { POSTS: ReturnType<typeof fakeBucket> } {
  return { POSTS: fakeBucket() as never, TIKTOK_CLIENT_KEY: "ck", TIKTOK_CLIENT_SECRET: "cs", IG_APP_ID: "ig", IG_APP_SECRET: "is", ALLOW_TEST_LICENSE: "1", ...extra } as never;
}

const base = "https://growmyfeed-auth.pages.dev";
const get = (p: string) => new Request(base + p);
const key = "GMF-TEST-TEST-TEST";
const post = (p: string, body: unknown, license: string | null = key) =>
  new Request(base + p, { method: "POST", body: JSON.stringify(body), headers: license ? { "X-License-Key": license } : {} });
const put = (p: string, body: BodyInit, type = "image/jpeg", ip = "1.1.1.1", license: string | null = key) =>
  new Request(base + p, { method: "PUT", body, headers: { "Content-Type": type, "CF-Connecting-IP": ip, ...(license ? { "X-License-Key": license } : {}) } });

afterEach(() => vi.unstubAllGlobals());

describe("health", () => {
  it("says which platforms have keys", async () => {
    const r = await handle(get("/health"), env({ IG_APP_SECRET: undefined }), counters());
    expect(await r.json()).toEqual({ tiktok: true, instagram: false, upload: true });
  });
});

describe("oauth", () => {
  it("start redirects to TikTok with our key and the worker callback", async () => {
    const r = await handle(get("/oauth/tiktok/start?state=S&challenge=C"), env(), counters());
    expect(r.status).toBe(302);
    const loc = new URL(r.headers.get("Location")!);
    expect(loc.origin + loc.pathname).toBe("https://www.tiktok.com/v2/auth/authorize/");
    expect(loc.searchParams.get("client_key")).toBe("ck");
    expect(loc.searchParams.get("code_challenge")).toBe("C");
    expect(loc.searchParams.get("redirect_uri")).toBe(`${base}/oauth/tiktok/callback`);
  });

  it("asks for the permissions to read views back", async () => {
    const t = new URL((await handle(get("/oauth/tiktok/start?state=S&challenge=C"), env(), counters())).headers.get("Location")!);
    expect(t.searchParams.get("scope")!.split(",")).toContain("video.list");
    const i = new URL((await handle(get("/oauth/instagram/start?state=S&challenge=C"), env(), counters())).headers.get("Location")!);
    expect(i.searchParams.get("scope")!.split(",")).toContain("instagram_business_manage_insights");
  });

  it("start refuses a platform without keys", async () => {
    const r = await handle(get("/oauth/instagram/start?state=S&challenge=C"), env({ IG_APP_ID: undefined }), counters());
    expect(r.status).toBe(503);
  });

  it("callback forwards code and state to the app", async () => {
    const r = await handle(get("/oauth/instagram/callback?code=abc&state=S"), env(), counters());
    expect(r.headers.get("Location")).toBe("growmyfeed://oauth/instagram?code=abc&state=S");
  });

  it("token exchanges with the secret and returns tokens", async () => {
    let sent = "";
    vi.stubGlobal("fetch", async (_u: string, init: RequestInit) => {
      sent = String(init.body);
      return new Response(JSON.stringify({ access_token: "A", refresh_token: "R", expires_in: 7200, open_id: "O" }));
    });
    const r = await handle(post("/oauth/tiktok/token", { code: "C", code_verifier: "V" }), env(), counters());
    expect(await r.json()).toEqual({ access_token: "A", refresh_token: "R", expires_in: 7200, user_id: "O" });
    expect(sent).toContain("client_secret=cs");
    expect(sent).toContain("code_verifier=V");
  });

  it("token needs a verifier for TikTok", async () => {
    const r = await handle(post("/oauth/tiktok/token", { code: "C" }), env(), counters());
    expect(r.status).toBe(400);
  });

  it("instagram token turns the short token into a long one", async () => {
    const urls: string[] = [];
    vi.stubGlobal("fetch", async (u: string) => {
      urls.push(String(u));
      return new Response(JSON.stringify(String(u).includes("api.instagram.com")
        ? { data: [{ access_token: "SHORT", user_id: 7 }] } : { access_token: "LONG", expires_in: 5184000 }));
    });
    const r = await handle(post("/oauth/instagram/token", { code: "C#_" }), env(), counters());
    expect(await r.json()).toEqual({ access_token: "LONG", expires_in: 5184000, user_id: "7" });
    expect(urls[1]).toContain("access_token=SHORT");
  });

  it("refresh passes the platform's error on as a 502 without echoing secrets", async () => {
    vi.stubGlobal("fetch", async () => new Response(JSON.stringify({ error: "invalid_grant", error_description: "expired" }), { status: 400 }));
    const r = await handle(post("/oauth/tiktok/refresh", { refresh_token: "R" }), env(), counters());
    expect(r.status).toBe(502);
    expect(JSON.stringify(await r.json())).not.toContain("cs");
  });
});

describe("license", () => {
  it("refuses token, refresh and upload without an accepted key", async () => {
    const e = env();
    expect((await handle(post("/oauth/tiktok/token", { code: "C", code_verifier: "V" }, null), e, counters())).status).toBe(402);
    expect((await handle(post("/oauth/tiktok/refresh", { refresh_token: "R" }, "GMF-NOPE-NOPE-NOPE"), e, counters())).status).toBe(402);
    expect((await handle(put(`/upload/${uuid}.jpg`, jpeg, "image/jpeg", "1.1.1.1", null), e, counters())).status).toBe(402);
  });

  it("accepts keys from the allowlist, ignoring case", async () => {
    const e = env({ LICENSE_ALLOWLIST: "GMF-AAAA-BBBB-CCCC, GMF-DDDD-EEEE-FFFF" });
    const r = await handle(put(`/upload/${uuid}.jpg`, jpeg, "image/jpeg", "1.1.1.1", "gmf-dddd-eeee-ffff"), e, counters());
    expect(r.status).toBe(201);
  });
});

describe("upload", () => {
  it("stores a jpeg and serves it back", async () => {
    const e = env();
    const r = await handle(put(`/upload/${uuid}.jpg`, jpeg), e, counters());
    expect(r.status).toBe(201);
    expect(await r.json()).toEqual({ url: `${base}/i/${uuid}.jpg` });
    const img = await handle(get(`/i/${uuid}.jpg`), e, counters());
    expect(img.status).toBe(200);
    expect(img.headers.get("Content-Type")).toBe("image/jpeg");
  });

  it("rejects non-JPEG type, bytes and names", async () => {
    const e = env();
    expect((await handle(put(`/upload/${uuid}.jpg`, jpeg, "image/png"), e, counters())).status).toBe(415);
    expect((await handle(put(`/upload/${uuid}.jpg`, new Uint8Array([1, 2, 3, 4, 5])), e, counters())).status).toBe(415);
    expect((await handle(put(`/upload/not-a-uuid.jpg`, jpeg), e, counters())).status).toBe(404);
  });

  it("rejects over 8 MB", async () => {
    const big = new Uint8Array(8 * 1024 * 1024 + 1);
    big.set(jpeg);
    expect((await handle(put(`/upload/${uuid}.jpg`, big), env(), counters())).status).toBe(413);
  });

  it("limits uploads per hour per IP", async () => {
    const e = env();
    const c = counters();
    for (let i = 0; i < UPLOADS_PER_HOUR; i++) {
      const id = `123e4567-e89b-42d3-a456-${String(i).padStart(12, "0")}`;
      expect((await handle(put(`/upload/${id}.jpg`, jpeg), e, c, 0)).status).toBe(201);
    }
    const over = await handle(put(`/upload/${uuid}.jpg`, jpeg), e, c, 0);
    expect(over.status).toBe(429);
    expect((await handle(put(`/upload/${uuid}.jpg`, jpeg, "image/jpeg", "2.2.2.2"), e, c, 0)).status).toBe(201);
  });

  it("does not overwrite an existing picture", async () => {
    const e = env();
    await handle(put(`/upload/${uuid}.jpg`, jpeg), e, counters());
    expect((await handle(put(`/upload/${uuid}.jpg`, jpeg), e, counters())).status).toBe(409);
  });
});

import { licenseOK } from "../../web/functions/_lib/core";
import { test as t2, expect as e2 } from "vitest";
t2("the public test key is refused unless ALLOW_TEST_LICENSE is set", async () => {
  e2(await licenseOK({} as never, "GMF-TEST-TEST-TEST", counters())).toBe(false);
  e2(await licenseOK({ ALLOW_TEST_LICENSE: "1" } as never, "GMF-TEST-TEST-TEST", counters())).toBe(true);
});

t2("Dodo licenses: valid keys pass, others fail, answers are cached, no Dodo host means no call", async () => {
  const calls: { url: string; body: string }[] = [];
  let answer: { status: number; body: unknown } = { status: 200, body: { valid: true } };
  vi.stubGlobal("fetch", async (url: string, init: RequestInit) => {
    calls.push({ url, body: String(init.body) });
    return new Response(JSON.stringify(answer.body), { status: answer.status });
  });
  const c = counters();
  const e = { DODO_LICENSE_BASE: "https://dodo.test/" } as never;
  e2(await licenseOK(e, " abc-DEF 123\n", c)).toBe(true);
  e2(calls).toEqual([{ url: "https://dodo.test/licenses/validate", body: '{"license_key":"abc-DEF123"}' }]);
  e2(await licenseOK(e, "abc-DEF123", c)).toBe(true);
  e2(calls.length).toBe(1);

  answer = { status: 200, body: { valid: false } };
  e2(await licenseOK(e, "revoked-key", c)).toBe(false);
  answer = { status: 200, body: { valid: true } };
  e2(await licenseOK(e, "revoked-key", c)).toBe(false);
  e2(calls.length).toBe(2);

  answer = { status: 404, body: {} };
  e2(await licenseOK(e, "missing-key", c)).toBe(false);
  answer = { status: 500, body: {} };
  e2(await licenseOK(e, "flaky-key", c)).toBe(false);
  answer = { status: 200, body: { valid: true } };
  e2(await licenseOK(e, "flaky-key", c)).toBe(true);

  vi.stubGlobal("fetch", async () => { throw new Error("offline"); });
  e2(await licenseOK(e, "other-key", c)).toBe(false);

  const before = calls.length;
  vi.stubGlobal("fetch", async () => { calls.push({ url: "x", body: "" }); return new Response("{}"); });
  e2(await licenseOK({} as never, "any-key", c)).toBe(false);
  e2(calls.length).toBe(before);
  vi.unstubAllGlobals();
});

t2("wrong license keys are limited per IP before Dodo is asked", async () => {
  let n = 0;
  vi.stubGlobal("fetch", async () => { n++; return new Response('{"valid":false}'); });
  const c = counters();
  const e = { DODO_LICENSE_BASE: "https://dodo.test" } as never;
  for (let i = 0; i < 20; i++) e2(await licenseOK(e, "bad-" + i, c, "9.9.9.9", 1000)).toBe(false);
  e2(await licenseOK(e, "bad-next", c, "9.9.9.9", 1000)).toBe("limited");
  e2(n).toBe(20);
  e2(await licenseOK(e, "bad-next", c, "8.8.8.8", 1000)).toBe(false);
  e2(await licenseOK(e, "bad-next", c, "9.9.9.9", 1000 + 600_000)).toBe(false);
  vi.unstubAllGlobals();
  const r = await handle(post("/oauth/tiktok/refresh", { refresh_token: "R" }, "x"), env(), counters());
  e2(r.status).toBe(402);
});
