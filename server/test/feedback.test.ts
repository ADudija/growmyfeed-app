import { describe, expect, it } from "vitest";
import { Env, handle } from "../../web/functions/_lib/core";
import { FEEDBACK_PER_DAY_GLOBAL, FEEDBACK_PER_HOUR } from "../../web/functions/_lib/feedback";
import { counters, fakeBucket } from "./helpers";

const base = "https://growmyfeed-auth.pages.dev";
const NOW = 1_800_000_000_000;

function setup() {
  return { env: { POSTS: fakeBucket(), ADMIN_SECRET: "admin-pw" } as unknown as Env & { POSTS: ReturnType<typeof fakeBucket> }, c: counters() };
}

function post(body: unknown, ip = "1.1.1.1") {
  return new Request(base + "/feedback", { method: "POST", body: JSON.stringify(body), headers: { "CF-Connecting-IP": ip } });
}

const ok = { kind: "idea", message: "Please add a dark mode toggle", email: "a@b.co", appVersion: "0.1.0" };

describe("feedback", () => {
  it("stores a valid message under feedback/", async () => {
    const s = setup();
    const r = await handle(post(ok), s.env, s.c, NOW);
    expect(r.status).toBe(201);
    const keys = [...s.env.POSTS.store.keys()];
    expect(keys).toHaveLength(1);
    expect(keys[0]).toMatch(/^feedback\/.+\.json$/);
    expect(JSON.parse(String(s.env.POSTS.store.get(keys[0])))).toMatchObject({ kind: "idea", email: "a@b.co", appVersion: "0.1.0" });
  });

  it("rejects bad input", async () => {
    const s = setup();
    for (const b of [{ ...ok, kind: "spam" }, { ...ok, message: "short" }, { ...ok, message: "x".repeat(4001) }, { ...ok, email: "nope" }, { ...ok, email: "a".repeat(200) + "@b.co" }]) {
      expect((await handle(post(b), s.env, s.c, NOW)).status).toBe(400);
    }
    expect((await handle(new Request(base + "/feedback", { method: "POST", body: "{" }), s.env, s.c, NOW)).status).toBe(400);
    expect(s.env.POSTS.store.size).toBe(0);
  });

  it("allows email to be left out", async () => {
    const s = setup();
    expect((await handle(post({ kind: "bug", message: "It crashed when I tapped Make" }), s.env, s.c, NOW)).status).toBe(201);
  });

  it("limits to 3 an hour per IP", async () => {
    const s = setup();
    for (let i = 0; i < FEEDBACK_PER_HOUR; i++) expect((await handle(post(ok), s.env, s.c, NOW)).status).toBe(201);
    expect((await handle(post(ok), s.env, s.c, NOW)).status).toBe(429);
    expect((await handle(post(ok, "2.2.2.2"), s.env, s.c, NOW)).status).toBe(201);
    expect((await handle(post(ok), s.env, s.c, NOW + 3_600_000)).status).toBe(201);
  });

  it("caps all feedback at 50 a day", async () => {
    const s = setup();
    for (let i = 0; i < FEEDBACK_PER_DAY_GLOBAL; i++) expect((await handle(post(ok, `10.0.0.${i}`), s.env, s.c, NOW)).status).toBe(201);
    expect((await handle(post(ok, "10.9.9.9"), s.env, s.c, NOW)).status).toBe(429);
    expect((await handle(post(ok, "10.9.9.9"), s.env, s.c, NOW + 86_400_000)).status).toBe(201);
  });

  it("lists only with the admin secret, 100 at a time with a cursor", async () => {
    const s = setup();
    for (let i = 0; i < 101; i++) s.env.POSTS.store.set(`feedback/2026-01-01T00:00:${String(i).padStart(3, "0")}-x.json`, JSON.stringify({ message: "m" + i }));
    const get = (h: Record<string, string>, q = "") => handle(new Request(base + "/admin/feedback" + q, { headers: h }), s.env, s.c, NOW);
    expect((await get({})).status).toBe(404);
    expect((await get({ "X-Admin-Secret": "wrong" })).status).toBe(404);
    const r = await get({ "X-Admin-Secret": "admin-pw" });
    expect(r.status).toBe(200);
    const first = (await r.json()) as { items: { message: string }[]; cursor: string | null };
    expect(first.items).toHaveLength(100);
    expect(first.cursor).toBeTruthy();
    const second = (await (await get({ "X-Admin-Secret": "admin-pw" }, "?cursor=" + encodeURIComponent(first.cursor!))).json()) as { items: { message: string }[]; cursor: string | null };
    expect(second.items.map((i) => i.message)).toEqual(["m100"]);
    expect(second.cursor).toBeNull();
  });
});
