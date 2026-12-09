// In-app feedback: stored as R2 objects under feedback/. The message and email are never logged.
// The feedback/ prefix expires after 365 days (R2 lifecycle rule, see server/README.md).

import type { CounterStore, Env } from "./core";
import { burstLimited } from "./limits";

export const FEEDBACK_PER_HOUR = 3;
export const FEEDBACK_PER_DAY_GLOBAL = 50;
export const FEEDBACK_PAGE = 100;
export const FEEDBACK_MIN = 10;
export const FEEDBACK_MAX = 4000;
const KINDS = ["idea", "bug", "other"];
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

const fail = (status: number, message: string) => json({ error: message }, status);

/// Short optional text from the client (version, OS, model); anything else is dropped.
function meta(v: unknown): string | undefined {
  return typeof v === "string" && v.trim() ? v.trim().slice(0, 100) : undefined;
}

export async function handleFeedback(req: Request, env: Env, counters: CounterStore, now: number): Promise<Response> {
  const b = (await req.json().catch(() => null)) as Record<string, unknown> | null;
  if (!b || typeof b !== "object") return fail(400, "bad request");
  const kind = typeof b.kind === "string" ? b.kind : "";
  if (!KINDS.includes(kind)) return fail(400, "kind must be idea, bug or other");
  const message = typeof b.message === "string" ? b.message.trim() : "";
  if (message.length < FEEDBACK_MIN || message.length > FEEDBACK_MAX) return fail(400, `message must be ${FEEDBACK_MIN} to ${FEEDBACK_MAX} characters`);
  let email: string | undefined;
  if (b.email !== undefined && b.email !== null && b.email !== "") {
    if (typeof b.email !== "string" || b.email.length > 200 || !EMAIL.test(b.email.trim())) return fail(400, "email looks wrong");
    email = b.email.trim();
  }

  const ip = req.headers.get("CF-Connecting-IP") ?? "unknown";
  const key = `fb/${encodeURIComponent(ip)}/${Math.floor(now / 3_600_000)}`;
  if (await burstLimited(env.RL_FEEDBACK, `fb/${ip}`)) return fail(429, "too many messages, try again later");
  const used = await counters.get(key);
  if (used >= FEEDBACK_PER_HOUR) return fail(429, "too many messages, try again later");
  const dayKey = `fb/all/${Math.floor(now / 86_400_000)}`;
  const today = await counters.get(dayKey);
  if (today >= FEEDBACK_PER_DAY_GLOBAL) return fail(429, "too many messages today, try again tomorrow");
  await counters.set(key, used + 1, 3600);
  await counters.set(dayKey, today + 1, 86_400);

  const record = { kind, message, email, appVersion: meta(b.appVersion), osVersion: meta(b.osVersion), model: meta(b.model), receivedAt: new Date(now).toISOString() };
  const objectKey = `feedback/${record.receivedAt}-${crypto.randomUUID()}.json`;
  await env.POSTS.put(objectKey, JSON.stringify(record), { httpMetadata: { contentType: "application/json" } });
  return json({ ok: true }, 201);
}

/// One page of up to 100 messages, oldest first (keys start with an ISO timestamp). Pass the returned
/// cursor back for the next page; never a full scan.
export async function listFeedback(env: Env, cursor: string | null = null): Promise<Response> {
  const page = await env.POSTS.list({ prefix: "feedback/", limit: FEEDBACK_PAGE, cursor: cursor || undefined });
  const items = await Promise.all(page.objects.map(async (o) => (await (await env.POSTS.get(o.key))?.json()) ?? null));
  return json({ items: items.filter(Boolean), cursor: page.truncated ? page.cursor : null });
}
