import { Pool } from "pg";

const g = globalThis as unknown as { _pool?: Pool };

function pool(): Pool {
  if (!g._pool) {
    const url = process.env.DASHBOARD_DB_URL;
    if (!url) throw new Error("DASHBOARD_DB_URL chưa được cấu hình");
    g._pool = new Pool({ connectionString: url, max: 3, ssl: { rejectUnauthorized: false }, idleTimeoutMillis: 10_000 });
  }
  return g._pool;
}

export async function q<T = Record<string, unknown>>(text: string, params: unknown[] = []): Promise<T[]> {
  const r = await pool().query(text, params);
  return r.rows as T[];
}

export const SOURCES = ["all", "public", "playwright", "internal_mobile"] as const;
export type Source = (typeof SOURCES)[number];
export const SOURCE_LABEL: Record<string, string> = { public: "Traffic thật", playwright: "Playwright", internal_mobile: "Điện thoại nội bộ", all: "Tất cả" };
export function parseSource(v: string | string[] | undefined): Source {
  const s = Array.isArray(v) ? v[0] : v;
  return (SOURCES as readonly string[]).includes(s ?? "") ? (s as Source) : "all";
}
