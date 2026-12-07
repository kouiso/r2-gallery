import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";

import type { Env } from "./index";
import {
  dropHashBestEffort,
  loadHashes,
  mutateHashes,
  recordHashBestEffort,
  resetHashesMemory,
  runReadPool,
  hashBudget,
  HASH_READ_PARALLEL,
  type HashesFile,
} from "./lib/hashes";

const hashesPath = (lib: string) => `.system/hashes-${lib}.json`;
const hashLogPrefix = (lib: string) => `.system/hashes-${lib}/log/`;

describe("ハッシュ記録の畳み込み", () => {
  it("走査の既定は本番で通る 32 MiB にする", () => {
    expect(hashBudget(env as Env).bytes).toBe(32 * 1024 * 1024);
  });

  it("log の片付けが残っても、消した記録を次の書き込みへ復活させない", async () => {
    const lib = `hrace${crypto.randomUUID().slice(0, 8)}`;
    const key = `${lib}/gone.jpg`;
    const rec = { size: 1, etag: "etag-gone", sha256: "0".repeat(64) };
    const realEnv = env as Env;
    const blockingMeta = new Proxy(env.META, {
      get(target, prop) {
        if (prop === "delete") return async () => undefined;
        const v = Reflect.get(target, prop) as unknown;
        return typeof v === "function" ? (v as (...a: unknown[]) => unknown).bind(target) : v;
      },
    });
    const blockedEnv = { ...env, META: blockingMeta } as Env;

    resetHashesMemory();
    await recordHashBestEffort(blockedEnv, lib, key, rec);
    await mutateHashes(blockedEnv, lib, (d) => {
      delete d.items[key];
    });

    // 失敗した片付けの代わりに、追加 log と削除 log を両方残した状態を作る
    expect((await env.META.list({ prefix: hashLogPrefix(lib) })).objects.length).toBeGreaterThan(0);

    resetHashesMemory();
    await mutateHashes(realEnv, lib, () => false);

    const data = await loadHashes(realEnv, lib);
    expect(data.items[key]).toBeUndefined();
    const base = (await (await env.META.get(hashesPath(lib)))!.json()) as HashesFile;
    expect(base.items[key]).toBeUndefined();
    expect((await env.META.list({ prefix: hashLogPrefix(lib) })).objects).toHaveLength(0);
  });

  it("読み込みは遅い物の束を待たず、空いた worker から次へ進む", async () => {
    let releaseSlow!: () => void;
    const slow = new Promise<void>((resolve) => {
      releaseSlow = resolve;
    });
    const started: string[] = [];
    let active = 0;
    let maxActive = 0;
    const rows = [
      "slow",
      ...Array.from({ length: HASH_READ_PARALLEL - 1 }, (_, i) => `fast-${i}`),
      "tail",
    ];

    const running = runReadPool(rows, HASH_READ_PARALLEL, async (row) => {
      started.push(row);
      active++;
      maxActive = Math.max(maxActive, active);
      if (row === "slow") await slow;
      else await Promise.resolve();
      active--;
    });
    for (let i = 0; i < 20 && !started.includes("tail"); i++) {
      await new Promise((resolve) => setTimeout(resolve, 0));
    }

    // 同時に読める本数まで読み始め、最初の遅い物を残したまま次の 1 件目へ進むこと。
    // 4 件ずつの束なら最後の 1 件は最初の遅い物の終わりまで始まらない
    expect(maxActive).toBe(HASH_READ_PARALLEL);
    expect(started).toContain("tail");
    expect(active).toBe(1);
    releaseSlow();
    await running;
    expect(active).toBe(0);
  });

  it("同名で入れ替わった記録は、ゴミ箱へ送った物の分だけ消す", async () => {
    const lib = `hrace${crypto.randomUUID().slice(0, 8)}`;
    const key = `${lib}/same.jpg`;
    const oldRec = { size: 1, etag: "etag-old", sha256: "0".repeat(64) };
    const newRec = { size: 2, etag: "etag-new", sha256: "1".repeat(64) };
    const realEnv = env as Env;

    resetHashesMemory();
    await recordHashBestEffort(realEnv, lib, key, oldRec);
    await recordHashBestEffort(realEnv, lib, key, newRec);

    await dropHashBestEffort(realEnv, lib, key, oldRec);

    resetHashesMemory();
    expect((await loadHashes(realEnv, lib)).items[key]).toEqual(newRec);

    await dropHashBestEffort(realEnv, lib, key, newRec);

    resetHashesMemory();
    expect((await loadHashes(realEnv, lib)).items[key]).toBeUndefined();
  });
});
