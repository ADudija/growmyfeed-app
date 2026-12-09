import { readFileSync } from "node:fs";
import type { CounterStore } from "../../web/functions/_lib/core";

// Vite does not resolve node:sqlite as an import, so it is fetched from the runtime.
const { DatabaseSync } = (globalThis as unknown as { process: { getBuiltinModule(n: string): typeof import("node:sqlite") } }).process.getBuiltinModule("node:sqlite");

// The real migrations run in SQLite, behind the slice of the D1 API the code uses (batch is one transaction).
export function fakeD1() {
  const db = new DatabaseSync(":memory:");
  for (const f of ["0001_jobs.sql", "0002_account_tokens.sql", "0003_account_refs.sql", "0004_paused_license.sql"]) db.exec(readFileSync("../web/migrations/" + f, "utf8"));
  type Stmt = ReturnType<typeof stmt>;
  const stmt = (sql: string, args: unknown[] = []) => ({
    sql, args,
    bind: (...a: unknown[]) => stmt(sql, a),
    async first() { return (db.prepare(sql).get(...(args as never[])) as never) ?? null; },
    async all() { return { results: db.prepare(sql).all(...(args as never[])) as never[] }; },
    async run() { return { meta: { changes: Number(db.prepare(sql).run(...(args as never[])).changes) } }; },
  });
  return {
    db,
    prepare: (sql: string) => stmt(sql),
    async batch(list: Stmt[]) {
      db.exec("BEGIN");
      try {
        const out = list.map((s) => ({ meta: { changes: Number(db.prepare(s.sql).run(...(s.args as never[])).changes) } }));
        db.exec("COMMIT");
        return out;
      } catch (e) {
        db.exec("ROLLBACK");
        throw e;
      }
    },
  };
}

export function fakeBucket() {
  const store = new Map<string, Uint8Array | string>();
  return {
    store,
    async head(k: string) { return store.has(k) ? {} : null; },
    async put(k: string, v: Uint8Array | string) { store.set(k, v); },
    async delete(k: string) { store.delete(k); },
    async get(k: string) {
      const v = store.get(k);
      const bytes = typeof v === "string" ? new TextEncoder().encode(v) : v;
      return v ? { size: bytes!.length, body: v, async json() { return JSON.parse(typeof v === "string" ? v : new TextDecoder().decode(v)); } } : null;
    },
    async list(o: { prefix?: string; limit?: number; cursor?: string }) {
      const all = [...store.keys()].filter((k) => k.startsWith(o.prefix ?? "")).sort().filter((k) => !o.cursor || k > o.cursor);
      const page = all.slice(0, o.limit ?? 1000);
      const truncated = all.length > page.length;
      return { objects: page.map((key) => ({ key })), truncated, cursor: truncated ? page[page.length - 1] : undefined };
    },
  };
}

export function counters(): CounterStore {
  const m = new Map<string, number>();
  return { async get(k) { return m.get(k) ?? 0; }, async set(k, v) { m.set(k, v); } };
}

export const KEY1 = btoa(String.fromCharCode(...new Uint8Array(32).fill(1)));
export const KEY2 = btoa(String.fromCharCode(...new Uint8Array(32).fill(2)));

