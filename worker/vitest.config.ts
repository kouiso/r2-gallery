import { defineWorkersConfig } from "@cloudflare/vitest-pool-workers/config";

export default defineWorkersConfig({
  test: {
    // hosted runner では workerd を多数起動する集まりで CPU が競合し、正しさだけを見る
    // 普通の API 試験でも 5 秒の既定値に乗ることがある。時間そのものを要件にする試験は
    // 個別の timeout か ms の assertion を持つので、ここは途中で切られない幅だけ広げる
    testTimeout: 15_000,
    poolOptions: {
      workers: {
        wrangler: { configPath: "./wrangler.test.toml" },
        // Per-test storage isolation breaks on nested SELF.fetch() calls;
        // tests are written to coexist on the shared local R2 state instead.
        isolatedStorage: false,
      },
    },
  },
});
