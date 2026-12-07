import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";

import type { Env } from "./index";
import {
  dropHashBestEffort,
  loadHashes,
  mutateHashes,
  recordHashBestEffort,
  resetHashesMemory,
  type HashesFile,
} from "./lib/hashes";

const hashesPath = (lib: string) => `.system/hashes-${lib}.json`;
const hashLogPrefix = (lib: string) => `.system/hashes-${lib}/log/`;

describe("ハッシュ記録の畳み込み", () => {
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
