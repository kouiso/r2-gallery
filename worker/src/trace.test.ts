import { SELF } from "cloudflare:test";
import { afterEach, describe, expect, it, vi } from "vitest";

import { HttpError } from "./lib/http";
import { errorLabel, StoreError, traceErrorCode, tracePath } from "./lib/trace";
import indexSource from "./index.ts?raw";

const ORIGIN = "https://trace.test";

function api(path: string, init: RequestInit = {}): Promise<Response> {
  const headers = new Headers(init.headers);
  headers.set("authorization", "Bearer test-access-token");
  return SELF.fetch(`${ORIGIN}${path}`, { ...init, headers });
}

afterEach(() => vi.restoreAllMocks());

describe("Trace ID", () => {
  it("安全な inbound ID を応答へ返し、Worker の記録でも同じ ID・状態・時間を出す", async () => {
    const spy = vi.spyOn(console, "log").mockImplementation(() => {});
    const trace = "trace-test_123456";
    const res = await api("/v1/libraries", { headers: { "x-r2g-trace-id": trace } });
    expect(res.status).toBe(200);
    expect(res.headers.get("x-r2g-trace-id")).toBe(trace);

    const line = spy.mock.calls
      .map((args) => String(args[0]))
      .find((v) => v.startsWith("r2g.trace ") && v.includes(trace));
    expect(line).toBeDefined();
    const j = JSON.parse(line!.slice("r2g.trace ".length)) as Record<string, unknown>;
    expect(j.v).toBe(1);
    expect(j.src).toBe("worker");
    expect(j.ev).toBe("http");
    expect(j.at).toEqual(expect.any(Number));
    expect(j.method).toBe("GET");
    expect(j.path).toBe("/v1/libraries");
    expect(j.status).toBe(200);
    expect(j.ms).toEqual(expect.any(Number));
    expect(j.trace).toBe(trace);
  });

  it("例外で返す API エラーにも同じ Trace ID を返し、失敗種別を記録する", async () => {
    const spy = vi.spyOn(console, "log").mockImplementation(() => {});
    const trace = "trace-error-123456";
    const res = await api("/v1/a/title", {
      method: "PUT",
      headers: { "x-r2g-trace-id": trace, "content-type": "application/json" },
      body: "{",
    });
    expect(res.status).toBe(400);
    expect(res.headers.get("x-r2g-trace-id")).toBe(trace);
    const line = spy.mock.calls
      .map((args) => String(args[0]))
      .find((v) => v.startsWith("r2g.trace ") && v.includes(trace) && v.includes('"ev":"http"'));
    expect(line).toBeDefined();
    const j = JSON.parse(line!.slice("r2g.trace ".length)) as Record<string, unknown>;
    expect(j.status).toBe(400);
    expect(j.error).toBe("bad_json");
  });

  it("不正な inbound ID は引き継がず、新しい安全な ID を返す", async () => {
    const res = await api("/v1/libraries", {
      headers: { "x-r2g-trace-id": "bad id with space" },
    });
    const trace = res.headers.get("x-r2g-trace-id");
    expect(trace).toMatch(/^[A-Za-z0-9_-]{16,80}$/);
    expect(trace).not.toBe("bad id with space");
  });

  it("CORS の事前確認で Trace ID ヘッダを通す", async () => {
    const res = await SELF.fetch(`${ORIGIN}/v1/libraries`, {
      method: "OPTIONS",
      headers: {
        origin: "https://app.example",
        "access-control-request-method": "GET",
        "access-control-request-headers": "authorization, x-r2g-trace-id",
      },
    });
    expect(res.headers.get("access-control-allow-headers")).toContain("x-r2g-trace-id");
    expect(res.headers.get("access-control-expose-headers")).toContain("x-r2g-trace-id");
  });

  it("key を含む動的な API エラーも、記録には種別だけを残す", async () => {
    const spy = vi.spyOn(console, "log").mockImplementation(() => {});
    const key = `private/secret-photo-${Date.now()}.jpg`;
    const trace = "trace-album-error-123";
    const post = (path: string, body: unknown) =>
      api(path, {
        method: "POST",
        headers: { "content-type": "application/json", "x-r2g-trace-id": trace },
        body: JSON.stringify(body),
      });
    let id: string | undefined;
    try {
      const created = await post("/v1/a/albums", { title: `trace-${Date.now()}` });
      expect(created.status).toBe(201);
      id = ((await created.json()) as { id: string }).id;

      const res = await post(`/v1/a/albums/${id}/items`, { keys: [key] });
      expect(res.status).toBe(404);
      const body = (await res.json()) as { error?: string };
      expect(body.error).toContain(key);

      const line = spy.mock.calls
        .map((args) => String(args[0]))
        .filter(
          (v) => v.startsWith("r2g.trace ") && v.includes(trace) && v.includes('"status":404'),
        )
        .at(-1);
      expect(line).toBeDefined();
      expect(line).not.toContain(key);
      const j = JSON.parse(line!.slice("r2g.trace ".length)) as Record<string, unknown>;
      expect(j.error).toBe("not_in_library");
    } finally {
      // アルバム一覧はテスト間で同じ META を見る。確認だけの行を残すと後の件数確認を壊す
      if (id) await api(`/v1/a/albums/${id}`, { method: "DELETE" });
    }
  });

  it("media の path は写真の key を残さない", () => {
    expect(tracePath("/m/a/private/photo.jpg")).toBe("/m/:lib/:key");
    expect(tracePath("/t/a/private/photo.jpg.webp")).toBe("/t/:lib/:key");
    expect(tracePath("/v/a/private/movie.mp4")).toBe("/v/:lib/:key");
    expect(tracePath("/v1/a/folders")).toBe("/v1/a/folders");
  });

  it("知らない形の path は key を残さず、決まった1語にする", () => {
    for (const path of [
      "//m/main/a.jpg",
      "/M/main/a.jpg",
      "/%6d/main/a.jpg",
      "/v1//m/main/a.jpg",
      "/v1/a/private/a.jpg",
      "/v1/a.jpg/folders",
      "/v1/a/folders/a.jpg",
      "/v1/a/albums/x/items/a.jpg",
      "/a.jpg",
      "/m",
    ]) {
      expect(tracePath(path), path).toBe("unknown_path");
    }
    expect(tracePath("/v1/a/albums/a.jpg/items")).toBe("/v1/a/albums/:id/items");
  });

  it("実際の要求でも、形が崩れた path の key を記録しない", async () => {
    const spy = vi.spyOn(console, "log").mockImplementation(() => {});
    await api("//m/main/secret-photo.jpg");
    const lines = spy.mock.calls.map((args) => String(args[0]));
    expect(lines.some((v) => v.includes('"path":"unknown_path"'))).toBe(true);
    expect(lines.join("\n")).not.toContain("secret-photo");
  });

  it("Worker が持つ route は、どれも unknown_path にならない", () => {
    const routes = [...indexSource.matchAll(/app\.(?:get|post|put|patch|delete|all)\("([^"]+)"/g)]
      .map((m) => m[1]!)
      .flatMap((r) => {
        const actions = /:action\{([^}]+)\}/.exec(r);
        return actions ? actions[1]!.split("|").map((a) => r.replace(actions[0], a)) : [r];
      });
    expect(routes.length).toBeGreaterThan(30);
    for (const r of routes) {
      const path = r.replace(":lib", "a").replace(":id", "abc");
      expect(tracePath(path), r).not.toBe("unknown_path");
    }
  });

  it("例外は番号と固定の種別だけを出し、message を出さない", () => {
    const secret = "private/secret-photo.jpg";
    expect(errorLabel(new HttpError(404, `not_in_library: ${secret}`))).toBe(
      "HttpError 404 not_in_library",
    );
    expect(errorLabel(new StoreError("hash_log_write_failed"))).toBe(
      "StoreError hash_log_write_failed",
    );
    expect(errorLabel(Object.assign(new Error(secret), { code: 10001 }))).toBe("Error 10001");
    expect(errorLabel(Object.assign(new Error(secret), { code: secret }))).toBe("Error");
    expect(errorLabel(new TypeError(secret))).toBe("TypeError");
    expect(errorLabel(secret)).toBe("error");
  });

  it("失敗種別は key を畳んだ動的な値から種別だけを残す", () => {
    expect(traceErrorCode("checksum_mismatch")).toBe("checksum_mismatch");
    expect(traceErrorCode("not_in_library: private/secret-photo.jpg")).toBe("not_in_library");
    expect(traceErrorCode("bad value/private-photo.jpg")).toBe("dynamic_error");
  });
});
