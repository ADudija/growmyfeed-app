import { afterEach, describe, expect, it, vi } from "vitest";
import { Env, handle, licenseOK } from "../../web/functions/_lib/core";
import { counters, fakeBucket, fakeD1, KEY1 } from "./helpers";

const base = "https://growmyfeed-auth.pages.dev";
const NOW = 1_800_000_000_000;
const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);
const jobID = "123e4567-e89b-42d3-a456-426614174000";
const img1 = "223e4567-e89b-42d3-a456-426614174001";
const uuid = "423e4567-e89b-42d3-a456-426614174003";

afterEach(() => vi.unstubAllGlobals());

describe("license instance", () => {
  function dodo(valid: (body: Record<string, string>) => boolean) {
    const calls: Record<string, string>[] = [];
    vi.stubGlobal("fetch", async (_u: string, init: RequestInit) => {
      const b = JSON.parse(String(init.body)) as Record<string, string>;
      calls.push(b);
      return new Response(JSON.stringify({ valid: valid(b) }));
    });
    return calls;
  }
  const env = (extra: Record<string, string> = {}) => ({ DODO_LICENSE_BASE: "https://dodo.test", ...extra }) as unknown as Env;

  it("asks Dodo about the Mac's seat when an instance is sent", async () => {
    const calls = dodo((b) => b.license_key_instance_id === "ins_mine");
    const c = counters();
    expect(await licenseOK(env(), "KEY-1", c, "1.1.1.1", NOW, "ins_mine")).toBe(true);
    expect(calls[0]).toEqual({ license_key: "KEY-1", license_key_instance_id: "ins_mine" });
    // the same key with someone else's (or no) instance is not served from the first answer
    expect(await licenseOK(env(), "KEY-1", c, "1.1.1.1", NOW, "ins_other")).toBe(false);
    expect(calls).toHaveLength(2);
  });

  it("accepts a missing instance unless REQUIRE_LICENSE_INSTANCE=1", async () => {
    const calls = dodo(() => true);
    expect(await licenseOK(env(), "KEY-2", counters(), "1.1.1.1", NOW)).toBe(true);
    expect(calls[0]).toEqual({ license_key: "KEY-2" });
    const strict = env({ REQUIRE_LICENSE_INSTANCE: "1" });
    expect(await licenseOK(strict, "KEY-3", counters(), "1.1.1.1", NOW)).toBe(false);
    expect(calls).toHaveLength(1);
    expect(await licenseOK(strict, "KEY-3", counters(), "1.1.1.1", NOW, "ins_mine")).toBe(true);
    // the worker re-checks jobs it has no instance for
    expect(await licenseOK(strict, "KEY-4", counters(), "worker:x", NOW, null, false)).toBe(true);
  });

  it("reads X-License-Instance from the request", async () => {
    const calls = dodo((b) => b.license_key_instance_id === "ins_mine");
    const e = { ...env(), POSTS: fakeBucket() } as unknown as Env;
    const put = (instance?: string) => handle(new Request(`${base}/upload/${uuid}.jpg`, { method: "PUT", body: jpeg, headers: { "Content-Type": "image/jpeg", "X-License-Key": "KEY-5", ...(instance ? { "X-License-Instance": instance } : {}) } }), e, counters(), NOW);
    expect((await put("ins_other")).status).toBe(402);
    expect((await put("ins_mine")).status).toBe(201);
    expect(calls.map((c) => c.license_key_instance_id)).toEqual(["ins_other", "ins_mine"]);
  });
});

describe("upload size", () => {
  const e = () => ({ POSTS: fakeBucket(), ALLOW_TEST_LICENSE: "1" }) as unknown as Env & { POSTS: ReturnType<typeof fakeBucket> };
  const lic = { "Content-Type": "image/jpeg", "X-License-Key": "GMF-TEST-TEST-TEST" };

  // A body with no Content-Length that produces far more than the limit; counts what was pulled from it.
  function endless() {
    let pulled = 0;
    const body = new ReadableStream<Uint8Array>({
      pull(ctl) { pulled += 1024 * 1024; const b = new Uint8Array(1024 * 1024); b[0] = 0xff; b[1] = 0xd8; b[2] = 0xff; ctl.enqueue(b); if (pulled > 200 * 1024 * 1024) ctl.close(); },
    });
    return { body, pulled: () => pulled };
  }

  it("stops reading a plain upload at 8 MB without a Content-Length", async () => {
    const s = endless();
    const env = e();
    const r = await handle(new Request(`${base}/upload/${uuid}.jpg`, { method: "PUT", body: s.body, headers: lic, duplex: "half" } as RequestInit), env, counters(), NOW);
    expect(r.status).toBe(413);
    expect(s.pulled()).toBeLessThan(40 * 1024 * 1024);
    expect(env.POSTS.store.size).toBe(0);
  });

  it("stops reading a scheduled picture at 8 MB too", async () => {
    const s = endless();
    const env = { ...e(), DB: fakeD1() } as unknown as Env;
    const r = await handle(new Request(`${base}/jobs/${jobID}/images/${img1}.jpg`, { method: "PUT", body: s.body, headers: lic, duplex: "half" } as RequestInit), env, counters(), NOW);
    expect(r.status).toBe(413);
    expect(s.pulled()).toBeLessThan(40 * 1024 * 1024);
  });
});

describe("burst limit binding", () => {
  it("refuses an upload when the binding says no, and lets it through if the binding breaks", async () => {
    const env = { POSTS: fakeBucket(), ALLOW_TEST_LICENSE: "1", RL_UPLOAD: { limit: async () => ({ success: false }) } } as unknown as Env;
    const put = (en: Env) => handle(new Request(`${base}/upload/${uuid}.jpg`, { method: "PUT", body: jpeg, headers: { "Content-Type": "image/jpeg", "X-License-Key": "GMF-TEST-TEST-TEST" } }), en, counters(), NOW);
    expect((await put(env)).status).toBe(429);
    const broken = { ...env, RL_UPLOAD: { limit: async () => { throw new Error("down"); } } } as unknown as Env;
    expect((await put(broken)).status).toBe(201);
  });

  it("applies to feedback", async () => {
    const env = { POSTS: fakeBucket(), RL_FEEDBACK: { limit: async () => ({ success: false }) } } as unknown as Env;
    const r = await handle(new Request(`${base}/feedback`, { method: "POST", body: JSON.stringify({ kind: "idea", message: "Please add a dark mode" }) }), env, counters(), NOW);
    expect(r.status).toBe(429);
  });
});

describe("scheduled picture upload needs the job secret once the job exists", () => {
  const env = () => ({ POSTS: fakeBucket(), DB: fakeD1(), ALLOW_TEST_LICENSE: "1", SCHEDULE_KEY_ACTIVE: "k1", SCHEDULE_KEY_k1: KEY1, SCHEDULE_REF_KEY: "r" }) as unknown as Env & { POSTS: ReturnType<typeof fakeBucket>; DB: ReturnType<typeof fakeD1> };
  const put = (e: Env, name: string, secret?: string) =>
    handle(new Request(`${base}/jobs/${jobID}/images/${name}.jpg`, { method: "PUT", body: jpeg, headers: { "Content-Type": "image/jpeg", "X-License-Key": "GMF-TEST-TEST-TEST", ...(secret ? { "X-Job-Secret": secret } : {}) } }), e, counters(), NOW);

  it("allows the first upload, refuses a stranger, accepts the owner", async () => {
    vi.stubGlobal("fetch", async (u: string) => String(u).includes("/user/info/")
      ? new Response(JSON.stringify({ data: { user: { open_id: "OPEN1" } } }))
      : new Response("{}"));
    const e = env();
    expect((await put(e, img1)).status).toBe(201);
    const created = await handle(new Request(`${base}/jobs`, {
      method: "POST", headers: { "X-License-Key": "GMF-TEST-TEST-TEST" },
      body: JSON.stringify({ jobID, platform: "tiktok", mode: "direct", visibility: "PUBLIC_TO_EVERYONE", caption: "hi", imageKeys: [`scheduled/${jobID}/${img1}.jpg`], dueAt: NOW + 3_600_000, refreshToken: "RT", accessToken: "AT", openId: "OPEN1" }),
    }), e, counters(), NOW);
    expect(created.status).toBe(201);
    const { secret } = (await created.json()) as { secret: string };
    const img2 = "523e4567-e89b-42d3-a456-426614174004";
    expect((await put(e, img2)).status).toBe(404);
    expect((await put(e, img2, "wrong")).status).toBe(404);
    expect((await put(e, img2, secret)).status).toBe(201);
  });
});
