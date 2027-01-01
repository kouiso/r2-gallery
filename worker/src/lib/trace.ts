const TRACE_RE = /^[A-Za-z0-9_-]{16,80}$/;
export const TRACE_HEADER = "x-r2g-trace-id";

/** アプリから来た安全な ID だけを引き継ぐ。制御文字や写真の名前が混ざった物は落とす。 */
export function traceIdFrom(req: Request): string {
  const inbound = req.headers.get(TRACE_HEADER) ?? "";
  if (TRACE_RE.test(inbound)) return inbound;
  return crypto.randomUUID().replaceAll("-", "").slice(0, 24);
}

/** 記録には写真の key を残さない。署名 media の path だけは必ず形だけへ潰す。 */
export function tracePath(path: string): string {
  const kind = path.split("/")[1];
  if (kind === "m" || kind === "t" || kind === "v") return `/${kind}/:lib/:key`;
  return path;
}

/** 失敗種別は固定の code だけ残す。`not_in_library: <key>` のように写真の key が畳まれた値は種別へ潰す。 */
export function traceErrorCode(raw: string): string {
  if (/^[a-z0-9_]+$/.test(raw)) return raw;
  const prefix = raw.split(":")[0]?.trim() ?? "";
  if (/^[a-z0-9_]+$/.test(prefix)) return prefix;
  return "dynamic_error";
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
