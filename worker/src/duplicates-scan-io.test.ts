import { createExecutionContext, env, waitOnExecutionContext } from "cloudflare:test";
import { describe, expect, it, vi } from "vitest";

import worker, { type Env } from "./index";

/*
 * 重複の走査（POST /duplicates/scan）が、ハッシュの記録ファイル（.system/hashes-<lib>.json）を
 * 1 回の呼び出しで何回読み書きするか。記録ファイルは件数に比例して太るので、呼び出しごとの
 * 読み書きの回数がそのまま「件数が増えるほど 1 回が遅くなる」度合いになる。
 *
 * 時間は手元の miniflare（R2 は手元のディスク）で測った参考値として出すだけで、assert には使わない。
 * assert は回数と量に置く（CI の速さで揺れないため）。
 *
 * LIB_B の `${id}/` の下だけが見える仮のライブラリを使う（similar.test.ts と同じ。a には置かない）。
 */

const ORIGIN = "https://example.test";
const TRASHED = /^\.trash\/\d+\//;

interface HashesIo {
  gets: number;
  getBytes: number;
  puts: number;
  putBytes: number;
}

const hashesPath = (lib: string) => `.system/hashes-${lib}.json`;

interface IoHooks {
  /** etag の競合で読み直す場面を作るため、書く直前に別の書き込みを挟む */
  beforePut?: () => Promise<void>;
  /** 実時間に左右されず途中保存を発火させるため、読む口から時計を進める */
  beforeObjectGet?: () => void;
}

/** 同じ LIB_B を使い回しても件数が他の走査に混ざらないよう、prefix の外を隠す */
function scopedBucket(prefix: string, hooks: IoHooks = {}): R2Bucket {
  const real = env.LIB_B;
  const belongs = (k: string) => k.replace(TRASHED, "").startsWith(prefix);
  return new Proxy(real, {
    get(target, prop) {
      if (prop === "list") {
        return async (o: R2ListOptions = {}) => {
          const p = o.prefix ?? "";
          if (prefix.startsWith(p)) return target.list({ ...o, prefix });
          const page = await target.list(o);
          return {
            ...page,
            objects: page.objects.filter((x) => belongs(x.key)),
            delimitedPrefixes: page.delimitedPrefixes.filter(belongs),
          };
        };
      }
      if (prop === "get") {
        return async (k: string, o?: R2GetOptions) => {
          hooks.beforeObjectGet?.();
          return target.get(k, o);
        };
      }
      const v = Reflect.get(target, prop) as unknown;
      return typeof v === "function" ? (v as (...a: unknown[]) => unknown).bind(target) : v;
    },
  });
}

/** 記録ファイル以外の読み書きを件数に混ぜないため */
function countedMeta(lib: string, io: HashesIo, hooks: IoHooks = {}): R2Bucket {
  const path = hashesPath(lib);
  return new Proxy(env.META, {
    get(target, prop) {
      if (prop === "get") {
        return async (k: string, o?: R2GetOptions) => {
          const got = await target.get(k, o);
          if (k === path) {
            io.gets++;
            if (got && "body" in got && got.body) io.getBytes += got.size;
          }
          return got;
        };
      }
      if (prop === "put") {
        return async (k: string, v: string, o?: R2PutOptions) => {
          if (k === path) {
            io.puts++;
            io.putBytes += v.length;
            await hooks.beforePut?.();
          }
          return target.put(k, v, o);
        };
      }
      const v = Reflect.get(target, prop) as unknown;
      return typeof v === "function" ? (v as (...a: unknown[]) => unknown).bind(target) : v;
    },
  });
}

function libEnv(id: string, io: HashesIo, hooks: IoHooks = {}): Env {
  const binding = `LIB_${id.toUpperCase()}`;
  return {
    ...env,
    LIBRARIES: JSON.stringify([
      { id: "a", binding: "LIB_A", title: "Test A" },
      { id, binding, title: id },
    ]),
    [binding]: scopedBucket(`${id}/`, hooks),
    META: countedMeta(id, io, hooks),
  } as Env;
}

async function scan(e: Env, lib: string) {
  const ctx = createExecutionContext();
  const res = await worker.fetch(
    new Request(`${ORIGIN}/v1/${lib}/duplicates/scan`, {
      method: "POST",
      headers: { authorization: "Bearer test-access-token", "content-type": "application/json" },
      body: "{}",
    }),
    e,
    ctx,
  );
  await waitOnExecutionContext(ctx);
  const text = await res.text();
  expect(res.status, text).toBe(200);
  return JSON.parse(text) as { pending: number; hashed: number; skipped: number };
}

/** seed ごとに中身が違うバイト列（先頭は PNG の印）。同じ seed・長さなら同じ中身 */
function bytesOf(seed: number, length: number): Uint8Array {
  const b = new Uint8Array(length);
  b.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], 0);
  for (let i = 8; i < length; i++) b[i] = (seed * 131 + i * 7 + (i >> 8) * seed) % 251;
  return b;
}

async function sha256Hex(data: Uint8Array): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

interface Library {
  /** 記録が既にある物（アップロード時・取り込み時に記録された物の代わり） */
  recorded: number;
  /** 記録の無い、中身が同じ 2 枚の組の数。走査はこれを計算する */
  pairs: number;
  /** 一覧に無い（もう消えた）物の記録。走査の終わりの掃除で落ちる */
  gone?: string[];
}

/**
 * 記録の多いライブラリを作る。記録済みの物はサイズがばらけて候補に入らないので、走査が読むのは
 * 組の 2 枚ずつだけになる。記録済みの物の記録は、本物と同じ形（size・etag・sha256）で置く
 */
async function seedLibrary(id: string, o: Library): Promise<void> {
  const items: Record<string, { size: number; etag: string; sha256: string }> = {};
  const tasks: Promise<void>[] = [];
  const flush = async () => {
    await Promise.all(tasks.splice(0));
  };
  for (let i = 0; i < o.recorded; i++) {
    const key = `${id}/rec/${String(i).padStart(6, "0")}.jpg`;
    const body = bytesOf(i, 600 + i);
    tasks.push(
      (async () => {
        const put = await env.LIB_B.put(key, body);
        items[key] = { size: put!.size, etag: put!.etag, sha256: await sha256Hex(body) };
      })(),
    );
    if (tasks.length >= 100) await flush();
  }
  for (let p = 0; p < o.pairs; p++) {
    // 記録済みの物とサイズが重ならない長さにする（候補は組だけにする）
    const body = bytesOf(1_000_000 + p, 600 + o.recorded + 10 + p);
    for (const side of ["a", "b"]) {
      tasks.push(
        env.LIB_B.put(`${id}/dup/${String(p).padStart(5, "0")}-${side}.jpg`, body).then(() => {}),
      );
    }
    if (tasks.length >= 100) await flush();
  }
  await flush();
  for (const key of o.gone ?? []) items[key] = { size: 1, etag: "gone", sha256: "0".repeat(64) };
  await env.META.put(hashesPath(id), JSON.stringify({ version: 1, items }));
}

/** CI の速さで途中保存の有無が変わらないよう、Date だけを止める */
async function withControlledDate<T>(fn: () => Promise<T>): Promise<T> {
  vi.useFakeTimers({ toFake: ["Date"] });
  try {
    return await fn();
  } finally {
    vi.useRealTimers();
  }
}

async function scanUntilDone(id: string) {
  const io: HashesIo = { gets: 0, getBytes: 0, puts: 0, putBytes: 0 };
  const e = libEnv(id, io);
  const perCall: HashesIo[] = [];
  let hashed = 0;
  const t = performance.now();
  for (let i = 0; i < 100; i++) {
    const before = { ...io };
    const r = await scan(e, id);
    hashed += r.hashed;
    perCall.push({
      gets: io.gets - before.gets,
      getBytes: io.getBytes - before.getBytes,
      puts: io.puts - before.puts,
      putBytes: io.putBytes - before.putBytes,
    });
    if (r.pending === 0) break;
  }
  return { calls: perCall.length, hashed, io, perCall, ms: Math.round(performance.now() - t) };
}

describe("重複の走査が記録ファイルを読み書きする回数", () => {
  it(
    "記録の多いライブラリで、1 回の呼び出しが記録ファイルを丸ごと読み書きする回数を抑える",
    {
      timeout: 300_000,
    },
    async () => {
      const id = "hio1";
      const gone = `${id}/gone.jpg`;
      // 200 組 = 400 件。既定の予算（1 回 200 件）で 2 回の呼び出しに分かれる
      await seedLibrary(id, { recorded: 3000, pairs: 200, gone: [gone] });
      const r = await withControlledDate(() => scanUntilDone(id));
      console.log("hashes-io", id, JSON.stringify({ ...r, perCall: undefined }), r.perCall);

      expect(r.hashed).toBe(400);
      // 読むのは呼び出しの頭の 1 回だけ（書いた後に読み直さない）。書くのは計算し終えた時の
      // 1 回だけで、走査を終える回だけ掃除の 1 回が足される（以前は 1 回の呼び出しで 6〜7 回読み、5 回書いた）
      expect(r.perCall.map((c) => [c.gets, c.puts])).toEqual([
        [1, 1],
        [1, 2],
      ]);
      // 掃除は直前に書いた時の etag を条件にして書けた（読み直していない）。消えた物の記録は落ち、
      // 計算した記録と元からの記録は残る
      const items = (
        (await (await env.META.get(hashesPath(id)))!.json()) as {
          items: Record<string, unknown>;
        }
      ).items;
      expect(items[gone]).toBeUndefined();
      expect(Object.keys(items).filter((k) => k.startsWith(`${id}/dup/`))).toHaveLength(400);
      expect(Object.keys(items).filter((k) => k.startsWith(`${id}/rec/`))).toHaveLength(3000);
    },
  );

  it("10 秒経った所では途中の記録を書く", async () => {
    const id = "hio3";
    await seedLibrary(id, { recorded: 0, pairs: 3 });
    const io: HashesIo = { gets: 0, getBytes: 0, puts: 0, putBytes: 0 };
    let advanced = false;
    const r = await withControlledDate(async () => {
      const e = libEnv(id, io, {
        beforeObjectGet: () => {
          if (advanced) return;
          advanced = true;
          vi.setSystemTime(Date.now() + 10_000);
        },
      });
      return scan(e, id);
    });

    expect(advanced).toBe(true);
    expect(r).toMatchObject({ pending: 0, hashed: 6 });
    // 最初の 4 件を読み終えた所で 1 回書き、残りを終わりで書く
    expect([io.gets, io.puts]).toEqual([1, 2]);
  });

  it("記録を書けなかった分は計算済みに数えず、残りに残す", async () => {
    const id = "hio4";
    await seedLibrary(id, { recorded: 0, pairs: 3 });
    const io: HashesIo = { gets: 0, getBytes: 0, puts: 0, putBytes: 0 };
    const base = libEnv(id, io, {
      beforePut: async () => {
        throw new Error("meta_down");
      },
    });
    const e = { ...base, DUP_SCAN_OBJECTS: "4" } as Env;
    const log = vi.spyOn(console, "error").mockImplementation(() => undefined);
    let r: Awaited<ReturnType<typeof scan>>;
    try {
      r = await withControlledDate(() => scan(e, id));
    } finally {
      log.mockRestore();
    }

    // 4 件は読めても記録できていないので、予算で残した 2 件と合わせて次の呼び出しへ残す
    expect(r).toMatchObject({ hashed: 0, pending: 6 });
    const items = (
      (await (await env.META.get(hashesPath(id)))!.json()) as {
        items: Record<string, unknown>;
      }
    ).items;
    expect(Object.keys(items).filter((k) => k.startsWith(`${id}/dup/`))).toHaveLength(0);
  });

  it("書く前に別の呼び出しが記録を書いていたら、読み直して両方の記録を残す", async () => {
    const id = "hio2";
    await seedLibrary(id, { recorded: 0, pairs: 2 });
    // 別の呼び出し（アップロード時の記録など）が足す、一覧に居る物の記録
    const other = `${id}/other.jpg`;
    const body = bytesOf(42, 77);
    const put = await env.LIB_B.put(other, body);
    const rec = { size: put!.size, etag: put!.etag, sha256: await sha256Hex(body) };
    let raced = false;
    const io: HashesIo = { gets: 0, getBytes: 0, puts: 0, putBytes: 0 };
    const e = libEnv(id, io, {
      beforePut: async () => {
        if (raced) return;
        raced = true;
        const cur = (await (await env.META.get(hashesPath(id)))?.json()) as {
          items: Record<string, unknown>;
        };
        await env.META.put(
          hashesPath(id),
          JSON.stringify({ version: 1, items: { ...cur.items, [other]: rec } }),
        );
      },
    });
    const r = await scan(e, id);
    expect(r).toMatchObject({ pending: 0, hashed: 4 });
    const items = (
      (await (await env.META.get(hashesPath(id)))!.json()) as {
        items: Record<string, unknown>;
      }
    ).items;
    expect(items[other]).toEqual(rec);
    expect(Object.keys(items).filter((k) => k.startsWith(`${id}/dup/`))).toHaveLength(4);
    // 1 回目の書き込みが etag で負け、読み直して書き直した
    expect(io.gets).toBe(2);
  });
});
