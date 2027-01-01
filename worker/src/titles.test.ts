import { createExecutionContext, env, fetchMock, SELF } from "cloudflare:test";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

import type { Env } from "./lib/env";
import { cleanSuggestion } from "./lib/deepseek";
import { imageSize } from "./lib/image-size";
import worker from "./index";

declare module "cloudflare:test" {
  interface ProvidedEnv extends Env {
    LIB_A: R2Bucket;
    LIB_B: R2Bucket;
  }
}

const ORIGIN = "https://titles.test";
const PHOTO = "titles/photo.jpg";
const MOVIE = "titles/movie.mp4";
const PNG = "titles/shot.png";
const HEIC = "titles/live.heic";
const READONLY = "titles/ro.jpg";

function api(path: string, init: RequestInit = {}): Promise<Response> {
  const headers = new Headers(init.headers);
  headers.set("authorization", "Bearer test-access-token");
  return SELF.fetch(`${ORIGIN}${path}`, { ...init, headers });
}

const put = (lib: string, body: unknown) =>
  api(`/v1/${lib}/title`, { method: "PUT", body: JSON.stringify(body) });

// 差し替えた env（キー・向け先）で本物の経路（認証・エラー変換）を通す
const suggest = (e: Env, body: unknown, lib = "a", extraHeaders: Record<string, string> = {}) =>
  worker.fetch(
    new Request(`${ORIGIN}/v1/${lib}/title/suggest`, {
      method: "POST",
      headers: { authorization: "Bearer test-access-token", ...extraHeaders },
      body: JSON.stringify(body),
    }),
    e,
    createExecutionContext(),
  );

const AI_ENV = {
  ...env,
  DEEPSEEK_API_KEY: "test-deepseek-key",
  DEEPSEEK_BASE_URL: "https://deepseek.test",
} as Env;

const WEBP = new Uint8Array([
  0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50,
]);
const JPEG_HEAD = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0]);

/** 幅と高さだけ持つ最小の PNG（画素は無い。先頭の数バイトだけ読む確認用） */
function pngOf(width: number, height: number): Uint8Array {
  const b = new Uint8Array(33);
  b.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  new DataView(b.buffer).setUint32(16, width);
  new DataView(b.buffer).setUint32(20, height);
  return b;
}

const thumbPath = (key: string) => `.system/thumbs/a/${key}.webp`;

async function errorOf(res: Response): Promise<string> {
  return ((await res.json()) as { error: string }).error;
}

beforeAll(async () => {
  await env.LIB_A.put(PHOTO, new Uint8Array([0xff, 0xd8, 0xff, 1, 2, 3]));
  await env.LIB_A.put(MOVIE, new Uint8Array([0, 0, 0, 1]));
  await env.LIB_A.put(PNG, new Uint8Array([0x89, 0x50, 0x4e, 0x47]));
  await env.LIB_A.put(HEIC, new Uint8Array([0, 0, 0, 24]));
  await env.LIB_B.put(READONLY, new Uint8Array([0xff, 0xd8, 0xff]));
  await env.META.put(thumbPath(MOVIE), WEBP);
});

describe("表示名の保存 PUT /v1/:lib/title", () => {
  it("保存した名前が一覧に出て、外すと key の末尾に戻る", async () => {
    const saved = await put("a", { key: PHOTO, title: "  海 の　夕焼け " });
    expect(saved.status).toBe(200);
    expect(((await saved.json()) as { title: string }).title).toBe("海 の 夕焼け");

    const list = await api("/v1/a/folders?prefix=titles/");
    const items = ((await list.json()) as { items: { key: string; title?: string }[] }).items;
    expect(items.find((i) => i.key === PHOTO)?.title).toBe("海 の 夕焼け");
    expect(items.find((i) => i.key === MOVIE)?.title).toBeUndefined();

    const cleared = await put("a", { key: PHOTO, title: null });
    expect(cleared.status).toBe(200);
    const again = await api("/v1/a/folders?prefix=titles/");
    const after = ((await again.json()) as { items: { key: string; title?: string }[] }).items;
    expect(after.find((i) => i.key === PHOTO)?.title).toBeUndefined();
  });

  it("並び順つきの一覧（索引から返す口）にも名前が出る", async () => {
    await put("a", { key: MOVIE, title: "運動会" });
    const res = await api("/v1/a/folders?prefix=titles/&sort=name");
    const items = ((await res.json()) as { items: { key: string; title?: string }[] }).items;
    expect(items.find((i) => i.key === MOVIE)?.title).toBe("運動会");
    await put("a", { key: MOVIE, title: null });
  });

  it("空・長すぎ・制御文字・存在しない key は断る", async () => {
    expect((await put("a", { key: PHOTO, title: "   " })).status).toBe(400);
    expect((await put("a", { key: PHOTO, title: "あ".repeat(201) })).status).toBe(400);
    expect((await put("a", { key: PHOTO, title: "a\u0000b" })).status).toBe(400);
    expect((await put("a", { key: PHOTO })).status).toBe(400);
    expect((await put("a", { key: "titles/none.jpg", title: "x" })).status).toBe(404);
    expect((await put("a", { key: ".system/albums.json", title: "x" })).status).toBe(400);
  });

  it("読み取り専用のライブラリでは拒否する", async () => {
    const res = await put("b", { key: READONLY, title: "x" });
    expect(res.status).toBe(403);
    expect(await errorOf(res)).toBe("read_only_library");
  });

  it("move で名前が新しい key へ付いて来る", async () => {
    await env.LIB_A.put("titles/before.jpg", new Uint8Array([0xff, 0xd8, 0xff]));
    await put("a", { key: "titles/before.jpg", title: "引っ越し" });
    const moved = await api("/v1/ops/move", {
      method: "POST",
      body: JSON.stringify({
        from: { lib: "a", key: "titles/before.jpg" },
        to: { lib: "a", key: "titles/after.jpg" },
      }),
    });
    expect(moved.status).toBe(200);
    const res = await api("/v1/a/folders?prefix=titles/");
    const items = ((await res.json()) as { items: { key: string; title?: string }[] }).items;
    expect(items.find((i) => i.key === "titles/after.jpg")?.title).toBe("引っ越し");
    expect(items.find((i) => i.key === "titles/before.jpg")).toBeUndefined();
  });

  it("move の後に空いた key へ別の物が上がって名前を付けても、その名前は消えない", async () => {
    await env.LIB_A.put("titles/m1.jpg", new Uint8Array([0xff, 0xd8, 0xff, 1]));
    await put("a", { key: "titles/m1.jpg", title: "元の物" });
    const move = () =>
      api("/v1/ops/move", {
        method: "POST",
        body: JSON.stringify({
          from: { lib: "a", key: "titles/m1.jpg" },
          to: { lib: "a", key: "titles/m2.jpg" },
        }),
      });
    expect((await move()).status).toBe(200);
    // 空いた key へ別の物が上がり、名前が付く。移した物の名前とは混ざらない
    await env.LIB_A.put("titles/m1.jpg", new Uint8Array([0xff, 0xd8, 0xff, 2]));
    await put("a", { key: "titles/m1.jpg", title: "新しい物" });
    const res = await api("/v1/a/folders?prefix=titles/");
    const items = ((await res.json()) as { items: { key: string; title?: string }[] }).items;
    expect(items.find((i) => i.key === "titles/m2.jpg")?.title).toBe("元の物");
    expect(items.find((i) => i.key === "titles/m1.jpg")?.title).toBe("新しい物");
  });

  it("ゴミ箱の間も名前は持ち主に付き、同じ key の別の物へ引き継がれず、戻すと元の名前が戻る", async () => {
    const key = "titles/t1.jpg";
    await env.LIB_A.put(key, new Uint8Array([0xff, 0xd8, 0xff, 3]));
    await put("a", { key, title: "ゴミ箱の物" });
    const trashed = await api("/v1/a/ops/trash", { method: "POST", body: JSON.stringify({ key }) });
    expect(trashed.status).toBe(200);
    const { trashKey } = (await trashed.json()) as { trashKey: string };
    // 同じ key へ別の物が上がっても、名前は引き継がれない
    await env.LIB_A.put(key, new Uint8Array([0xff, 0xd8, 0xff, 4]));
    let list = await api("/v1/a/folders?prefix=titles/");
    let items = ((await list.json()) as { items: { key: string; title?: string }[] }).items;
    expect(items.find((i) => i.key === key)?.title).toBeUndefined();
    // その物へ付けた名前は、ゴミ箱の物の名前を上書きしない
    await put("a", { key, title: "上がった別の物" });
    await env.LIB_A.delete(key);
    await put("a", { key, title: "x" }).then((r) => expect(r.status).toBe(404));
    // 戻すと元の名前が付いて戻る
    const restored = await api("/v1/a/ops/restore", {
      method: "POST",
      body: JSON.stringify({ trashKey }),
    });
    expect(restored.status).toBe(200);
    list = await api("/v1/a/folders?prefix=titles/");
    items = ((await list.json()) as { items: { key: string; title?: string }[] }).items;
    expect(items.find((i) => i.key === key)?.title).toBe("ゴミ箱の物");
  });
});

describe("名前の案 POST /v1/:lib/title/suggest", () => {
  beforeEach(() => {
    fetchMock.activate();
    fetchMock.disableNetConnect();
  });
  afterEach(() => fetchMock.deactivate());

  const reply = (content: string) =>
    fetchMock
      .get("https://deepseek.test")
      .intercept({ path: "/chat/completions", method: "POST" })
      .reply(200, JSON.stringify({ choices: [{ message: { content } }] }));

  it("DeepSeek の成功を Trace ID・応答時間つきで残す", async () => {
    const spy = vi.spyOn(console, "log").mockImplementation(() => {});
    fetchMock
      .get("https://deepseek.test")
      .intercept({ path: "/chat/completions", method: "POST" })
      .reply(200, JSON.stringify({ choices: [{ message: { content: "夕焼け" } }] }));
    const trace = "title-trace-123456";
    const res = await suggest(AI_ENV, { key: MOVIE, consent: true }, "a", {
      "x-r2g-trace-id": trace,
    });
    expect(res.status).toBe(200);
    const line = spy.mock.calls
      .map((args) => String(args[0]))
      .find((v) => v.startsWith("r2g.trace ") && v.includes('"ev":"ai.title"'));
    expect(line).toBeDefined();
    const j = JSON.parse(line!.slice("r2g.trace ".length)) as Record<string, unknown>;
    expect(j.trace).toBe(trace);
    expect(j.ok).toBe(true);
    expect(j.ms).toEqual(expect.any(Number));
    expect(JSON.stringify(j)).not.toContain(MOVIE);
  });

  it("inbound が無い時も AI の記録と応答ヘッダの Trace ID は同じ", async () => {
    const spy = vi.spyOn(console, "log").mockImplementation(() => {});
    fetchMock
      .get("https://deepseek.test")
      .intercept({ path: "/chat/completions", method: "POST" })
      .reply(200, JSON.stringify({ choices: [{ message: { content: "夕焼け" } }] }));
    const res = await suggest(AI_ENV, { key: MOVIE, consent: true });
    expect(res.status).toBe(200);
    const trace = res.headers.get("x-r2g-trace-id");
    expect(trace).toMatch(/^[A-Za-z0-9_-]{16,80}$/);
    const line = spy.mock.calls
      .map((args) => String(args[0]))
      .find((v) => v.startsWith("r2g.trace ") && v.includes('"ev":"ai.title"'));
    expect(line).toBeDefined();
    expect(line).toContain(`"trace":"${trace}"`);
  });

  it("DeepSeek の失敗は種別を Trace ID・応答時間つきで残す", async () => {
    const spy = vi.spyOn(console, "log").mockImplementation(() => {});
    fetchMock
      .get("https://deepseek.test")
      .intercept({ path: "/chat/completions", method: "POST" })
      .reply(429, "rate limited");
    const trace = "title-trace-654321";
    const res = await suggest(AI_ENV, { key: MOVIE, consent: true }, "a", {
      "x-r2g-trace-id": trace,
    });
    expect(res.status).toBe(429);
    const line = spy.mock.calls
      .map((args) => String(args[0]))
      .find((v) => v.startsWith("r2g.trace ") && v.includes('"ev":"ai.title"'));
    expect(line).toBeDefined();
    const j = JSON.parse(line!.slice("r2g.trace ".length)) as Record<string, unknown>;
    expect(j.trace).toBe(trace);
    expect(j.ok).toBe(false);
    expect(j.error).toBe("ai_rate_limited");
    expect(j.ms).toEqual(expect.any(Number));
    expect(JSON.stringify(j)).not.toContain(MOVIE);
  });

  it("許可が無ければ DeepSeek へ送らない", async () => {
    const res = await suggest(AI_ENV, { key: MOVIE });
    expect(res.status).toBe(403);
    expect(await errorOf(res)).toBe("consent_required");
    const no = await suggest(AI_ENV, { key: MOVIE, consent: "yes" });
    expect(no.status).toBe(403);
  });

  it("キーが無ければ 503 ai_not_configured（手動で付けられる）", async () => {
    const res = await suggest(env as Env, { key: MOVIE, consent: true });
    expect(res.status).toBe(503);
    expect(await errorOf(res)).toBe("ai_not_configured");
  });

  it("動画はサムネを送り、案を返すだけで保存しない", async () => {
    let sent: {
      model: string;
      thinking?: unknown;
      messages: { content: { type: string; image_url?: { url: string } }[] }[];
    } | null = null;
    let auth: string | null = null;
    fetchMock
      .get("https://deepseek.test")
      .intercept({ path: "/chat/completions", method: "POST" })
      .reply((opts) => {
        sent = JSON.parse(opts.body as string);
        auth = new Headers(opts.headers as HeadersInit).get("authorization");
        return {
          statusCode: 200,
          data: JSON.stringify({ choices: [{ message: { content: "「運動会の徒競走」\n補足" } }] }),
        };
      });
    const res = await suggest(AI_ENV, { key: MOVIE, consent: true });
    expect(res.status).toBe(200);
    expect(((await res.json()) as { title: string }).title).toBe("運動会の徒競走");
    expect(sent!.model).toBe("deepseek-flash");
    expect(auth).toBe("Bearer test-deepseek-key");
    const part = sent!.messages[0]!.content.find((c) => c.type === "image_url");
    expect(part!.image_url!.url.startsWith("data:image/webp;base64,")).toBe(true);
    // 思考を切る（切らないと思考が max_tokens を使い切って本文が空になる）
    expect(sent!.thinking).toEqual({ type: "disabled" });
    // 応答は案だけで、名前は保存されていない
    const list = await api("/v1/a/folders?prefix=titles/");
    const items = ((await list.json()) as { items: { key: string; title?: string }[] }).items;
    expect(items.find((i) => i.key === MOVIE)?.title).toBeUndefined();
  });

  it("サムネの無い画像は原本（PNG）をそのまま送る", async () => {
    reply("スクリーンショット");
    const res = await suggest(AI_ENV, { key: PNG, consent: true });
    expect(res.status).toBe(200);
  });

  it("JPEG のサムネが .webp の置き場にあっても、実際の型で送る", async () => {
    await env.LIB_A.put("titles/jpegthumb.jpg", new Uint8Array([0xff, 0xd8, 0xff]));
    await env.META.put(thumbPath("titles/jpegthumb.jpg"), JPEG_HEAD);
    let url = "";
    fetchMock
      .get("https://deepseek.test")
      .intercept({ path: "/chat/completions", method: "POST" })
      .reply((opts) => {
        const body = JSON.parse(opts.body as string) as {
          messages: { content: { image_url?: { url: string } }[] }[];
        };
        url = body.messages[0]!.content.find((c) => c.image_url)!.image_url!.url;
        return {
          statusCode: 200,
          data: JSON.stringify({ choices: [{ message: { content: "海" } }] }),
        };
      });
    const res = await suggest(AI_ENV, { key: "titles/jpegthumb.jpg", consent: true });
    expect(res.status).toBe(200);
    expect(url.startsWith("data:image/jpeg;base64,")).toBe(true);
  });

  it("原本を送る時、1 辺が 8192 画素を超える画像は送らずに断る", async () => {
    await env.LIB_A.put("titles/wide.png", pngOf(10000, 1000));
    const res = await suggest(AI_ENV, { key: "titles/wide.png", consent: true });
    expect(res.status).toBe(422);
    expect(await errorOf(res)).toBe("image_dimensions_too_large");
    // 上限ちょうどは送る
    await env.LIB_A.put("titles/edge.png", pngOf(8192, 100));
    reply("細長い画像");
    expect((await suggest(AI_ENV, { key: "titles/edge.png", consent: true })).status).toBe(200);
  });

  it("サムネの無い動画は 409、HEIC は変換できなければ 422", async () => {
    const m = await suggest(AI_ENV, { key: "titles/nothumb.mp4", consent: true });
    expect(m.status).toBe(409);
    expect(await errorOf(m)).toBe("thumb_missing");
    const h = await suggest(AI_ENV, { key: HEIC, consent: true });
    expect(h.status).toBe(422);
    expect(await errorOf(h)).toBe("image_not_convertible");
  });

  it("DeepSeek の失敗は 502・上限は 429 で返し、キーを応答に出さない", async () => {
    fetchMock
      .get("https://deepseek.test")
      .intercept({ path: "/chat/completions", method: "POST" })
      .reply(500, "boom test-deepseek-key");
    const bad = await suggest(AI_ENV, { key: MOVIE, consent: true });
    expect(bad.status).toBe(502);
    expect(await bad.text()).not.toContain("test-deepseek-key");

    fetchMock
      .get("https://deepseek.test")
      .intercept({ path: "/chat/completions", method: "POST" })
      .reply(429, "slow down");
    const limited = await suggest(AI_ENV, { key: MOVIE, consent: true });
    expect(limited.status).toBe(429);
    expect(await errorOf(limited)).toBe("ai_rate_limited");
  });

  it("読み取り専用のライブラリでは案の口も拒否する", async () => {
    const res = await suggest(AI_ENV, { key: READONLY, consent: true }, "b");
    expect(res.status).toBe(403);
    expect(await errorOf(res)).toBe("read_only_library");
  });
});

describe("imageSize", () => {
  it("PNG の幅と高さを読み、読めない形は null", () => {
    expect(imageSize(pngOf(640, 480))).toEqual({ width: 640, height: 480 });
    expect(imageSize(new Uint8Array([1, 2, 3]))).toBeNull();
  });
});

describe("cleanSuggestion", () => {
  it("引用符・前置き・句点・2行目以降を落とす", () => {
    expect(cleanSuggestion("名前: 「桜並木」。")).toBe("桜並木");
    expect(cleanSuggestion('\n"Sunset"\nextra')).toBe("Sunset");
    expect(cleanSuggestion("   ")).toBe("");
  });
});
