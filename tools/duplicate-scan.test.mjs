import { describe, expect, it } from "vitest";
import { main, runScan, STALL_LIMIT } from "./duplicate-scan.mjs";

/** Worker を立てずに CLI の進行判定だけを確かめるため */
function fakeApi(responses) {
  const paths = [];
  return {
    paths,
    async post(path, body) {
      expect(body).toEqual({});
      paths.push(path);
      const r = responses[Math.min(paths.length - 1, responses.length - 1)];
      return { skipped: 0, ...r };
    },
  };
}

describe("duplicate-scan", () => {
  it("pending が 0 になるまで呼び、呼んだ回数と計算した件数を返す", async () => {
    const api = fakeApi([
      { pending: 300, hashed: 200 },
      { pending: 100, hashed: 200 },
      { pending: 0, hashed: 100 },
    ]);
    const r = await runScan(api, "personal");
    expect(r).toMatchObject({ calls: 3, hashed: 500, pending: 0, stalled: false });
    expect(api.paths).toEqual(Array(3).fill("/v1/personal/duplicates/scan"));
  });

  it("続けて 1 件も進まなければ止める（呼び続けない）", async () => {
    const api = fakeApi([
      { pending: 5, hashed: 2 },
      { pending: 3, hashed: 0 },
    ]);
    const r = await runScan(api, "p");
    expect(r.stalled).toBe(true);
    // 1 回目は進んだので数えず、2 回目から STALL_LIMIT 回で止まる
    expect(r.calls).toBe(1 + STALL_LIMIT);
  });

  it("CLI はトークンを出さず、Worker へは Bearer で送る", async () => {
    const seen = [];
    const out = [];
    const fetchImpl = async (url, init) => {
      seen.push({ url, auth: init.headers.authorization, method: init.method });
      return new Response(JSON.stringify({ pending: 0, hashed: 4, skipped: 0 }), { status: 200 });
    };
    const code = await main(["--lib", "a"], {
      env: { R2G_ENDPOINT: "https://worker.example/", R2G_TOKEN: "tok-secret" },
      fetchImpl,
      log: (m) => out.push(m),
      warn: (m) => out.push(m),
    });
    expect(code).toBe(0);
    expect(seen).toEqual([
      {
        url: "https://worker.example/v1/a/duplicates/scan",
        auth: "Bearer tok-secret",
        method: "POST",
      },
    ]);
    expect(out.join("\n")).not.toContain("tok-secret");
    expect(out.join("\n")).not.toContain("worker.example");
  });

  it("--lib と接続先が無ければ 1 を返して何も呼ばない", async () => {
    const fetchImpl = async () => {
      throw new Error("呼ばれない");
    };
    const quiet = { fetchImpl, log: () => {}, warn: () => {} };
    expect(await main([], { ...quiet, env: { R2G_ENDPOINT: "x", R2G_TOKEN: "y" } })).toBe(1);
    expect(await main(["--lib", "a"], { ...quiet, env: {} })).toBe(1);
  });
});
