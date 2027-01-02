import { HttpError } from "./http";

const TRACE_RE = /^[A-Za-z0-9_-]{16,80}$/;
export const TRACE_HEADER = "x-r2g-trace-id";

/** アプリから来た安全な ID だけを引き継ぐ。制御文字や写真の名前が混ざった物は落とす。 */
export function traceIdFrom(req: Request): string {
  const inbound = req.headers.get(TRACE_HEADER) ?? "";
  if (TRACE_RE.test(inbound)) return inbound;
  return crypto.randomUUID().replaceAll("-", "").slice(0, 24);
}

// index.ts の route と揃える。揃っていない時は trace.test.ts が落とす
const FIXED_PATHS = new Set(["/", "/health", "/v1/libraries", "/v1/ops/copy", "/v1/ops/move"]);
const LIB_PATH =
  /^\/v1\/[A-Za-z0-9_-]{1,32}\/(?:meta|trash|albums|folders|duplicates(?:\/scan)?|similar(?:\/(?:status|todo|signatures|relabel|trash|undo))?|objects(?:\/(?:check|import|multipart(?:\/(?:part|complete|abort))?))?|thumb|title(?:\/suggest)?|ops\/(?:mkdir|trash|restore))$/;
const ALBUM_PATH = /^(\/v1\/[A-Za-z0-9_-]{1,32}\/albums\/)[^/]+(\/items|\/items\/remove|\/order)?$/;

/**
 * 記録には写真の key を残さない。`//m/main/a.jpg` のように形が崩れた path にも key は入るので、
 * 知っている形だけを残し、それ以外は決まった1語へ置き換える。
 */
export function tracePath(path: string): string {
  const media = /^\/([mtv])\//.exec(path);
  if (media) return `/${media[1]}/:lib/:key`;
  if (FIXED_PATHS.has(path) || LIB_PATH.test(path)) return path;
  const album = ALBUM_PATH.exec(path);
  if (album) return `${album[1]}:id${album[2] ?? ""}`;
  return "unknown_path";
}

/** 失敗種別は固定の code だけ残す。`not_in_library: <key>` のように写真の key が畳まれた値は種別へ潰す。 */
export function traceErrorCode(raw: string): string {
  if (/^[a-z0-9_]+$/.test(raw)) return raw;
  const prefix = raw.split(":")[0]?.trim() ?? "";
  if (/^[a-z0-9_]+$/.test(prefix)) return prefix;
  return "dynamic_error";
}

/** 写真の key を含まない固定の code を持つ、保存の失敗。記録で原因を見分けるために使う。 */
export class StoreError extends Error {
  constructor(readonly code: string) {
    super(code);
  }
}

/** 例外から記録へ出してよい値だけを取り出す。message には写真の key が入りうるので使わない。 */
export function errorLabel(e: unknown): string {
  if (e instanceof HttpError) return `HttpError ${e.status} ${traceErrorCode(e.code)}`;
  if (e instanceof StoreError) return `StoreError ${traceErrorCode(e.code)}`;
  if (!(e instanceof Error)) return "error";
  // R2 の失敗は番号の code を持つ。文字列の code は中身を決められないので出さない
  const code = "code" in e && typeof e.code === "number" ? ` ${e.code}` : "";
  return `${e.name}${code}`;
}

export function traceLog(ev: string, fields: Record<string, unknown>): void {
  console.log(
    `r2g.trace ${JSON.stringify({
      v: 1,
      src: "worker",
      ev,
      at: Date.now(),
      ...fields,
    })}`,
  );
}
