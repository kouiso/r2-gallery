import { describe, expect, it, vi } from "vitest";
import { main, scanHashes } from "./hash-scan.mjs";

describe("hash-scan", () => {
  it("pending が 0 になるまで走査を呼び、件数を集計する", async () => {
    const post = vi
      .fn()
      .mockResolvedValueOnce({ pending: 7, hashed: 3, skipped: 1 })
      .mockResolvedValueOnce({ pending: 0, hashed: 7, skipped: 1 });
    const log = vi.fn();
    const r = await scanHashes({ post }, "a", { log });
    expect(post).toHaveBeenCalledTimes(2);
    expect(post).toHaveBeenCalledWith("/v1/a/duplicates/scan", {});
    expect(r).toMatchObject({ rounds: 2, hashed: 10, skipped: 1 });
    expect(log).toHaveBeenCalledWith(expect.stringMatching(/^中身の確認が終わった: 10 件を計算、skipped 1 件、\d+\.\d 秒$/));
  });

  it("進まない応答では終了せず失敗にする", async () => {
    const post = vi.fn().mockResolvedValue({ pending: 2, hashed: 0, skipped: 0 });
    await expect(scanHashes({ post }, "a", { maxRounds: 2 })).rejects.toThrow(
      "duplicates/scan が進まない",
    );
    expect(post).toHaveBeenCalledTimes(1);
  });

  it("library id を URL 用に encode する", async () => {
    const post = vi.fn().mockResolvedValue({ pending: 0, hashed: 0, skipped: 0 });
    await scanHashes({ post }, "lib/a");
    expect(post).toHaveBeenCalledWith("/v1/lib%2Fa/duplicates/scan", {});
  });

  it("env が無い時は通信前に使用方法を返す", async () => {
    const warn = vi.fn();
    const code = await main(["--lib", "a"], { env: {}, warn, log: () => {} });
    expect(code).toBe(1);
    expect(warn).toHaveBeenCalledWith("error: R2G_ENDPOINT と R2G_TOKEN を環境変数で渡す");
  });


  it("library id が無い時は通信前に止める", async () => {
    const warn = vi.fn();
    const code = await main([], {
      env: { R2G_ENDPOINT: "https://example.test", R2G_TOKEN: "x" },
      warn,
      log: () => {},
    });
    expect(code).toBe(1);
    expect(warn).toHaveBeenCalledWith("error: --lib <id> を渡す");
  });

  it("max-rounds は 1 以上の整数だけ受け付ける", async () => {
    const warn = vi.fn();
    const code = await main(["--lib", "a", "--max-rounds", "0"], {
      env: { R2G_ENDPOINT: "https://example.test", R2G_TOKEN: "x" },
      warn,
      log: () => {},
    });
    expect(code).toBe(1);
    expect(warn).toHaveBeenCalledWith("error: --max-rounds は 1 以上の整数で渡す");
  });
});
