import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";

import type { Env } from "./index";
import {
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
});
