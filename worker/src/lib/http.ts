import { SYSTEM_PREFIX, TRASH_PREFIX } from "./const";
import type { Env } from "./env";

export class HttpError extends Error {
  constructor(
    public status: number,
    public code: string,
  ) {
    super(code);
  }
}

export const json = (body: unknown, status = 200): Response =>
  new Response(JSON.stringify(body), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      ...corsHeaders(),
    },
  });

// 入口のメソッド拒否と CORS 許可を同じ一覧から作る。別々に持つと片方だけ更新されて
// ブラウザが事前確認で本リクエストを止める（#54 の PATCH 漏れ）。
export const ALLOWED_METHODS = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE"] as const;

export function corsHeaders(): Record<string, string> {
  return {
    "access-control-allow-origin": "*",
    // アプリが送る独自ヘッダはここに足す。漏れると Web 版だけ事前確認で止まる
    "access-control-allow-headers": "authorization, content-type, x-content-sha256, x-r2g-trace-id",
    // OPTIONS は事前確認そのものなので一覧には含めず、ここで足す
    "access-control-expose-headers": "x-r2g-trace-id",
    "access-control-allow-methods": [...ALLOWED_METHODS, "OPTIONS"].join(", "),
    "access-control-max-age": "86400",
  };
}

/** Keys users may address directly: no traversal, no reserved prefixes, sane length. */
export function assertUserKey(key: unknown): string {
  if (typeof key !== "string" || !key || key.length > 1024) throw new HttpError(400, "bad_key");
  if (key.startsWith("/") || key.split("/").some((p) => p === "" || p === "." || p === "..")) {
    throw new HttpError(400, "bad_key");
  }
  if (key.startsWith(SYSTEM_PREFIX) || key.startsWith(TRASH_PREFIX)) {
    throw new HttpError(400, "reserved_key");
  }
  return key;
}

export async function readJson(req: Request): Promise<Record<string, unknown>> {
  try {
    const v = await req.json();
    if (v && typeof v === "object") return v as Record<string, unknown>;
  } catch {
    /* fallthrough */
  }
  throw new HttpError(400, "bad_json");
}

export const ref = (v: unknown): { lib: unknown; key: unknown } =>
  v && typeof v === "object" ? (v as { lib: unknown; key: unknown }) : { lib: null, key: null };

export function timingSafeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  let diff = ab.length ^ bb.length;
  const len = Math.max(ab.length, bb.length);
  for (let i = 0; i < len; i++) diff |= (ab[i] ?? 0) ^ (bb[i] ?? 0);
  return diff === 0;
}

export function isAuthorized(req: Request, env: Env): boolean {
  if (!env.ACCESS_TOKEN) return false;
  const header = req.headers.get("authorization") ?? "";
  const match = /^Bearer\s+(.+)$/i.exec(header);
  return !!match?.[1] && timingSafeEqual(match[1].trim(), env.ACCESS_TOKEN);
}
