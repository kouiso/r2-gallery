#!/usr/bin/env node
/**
 * 既存ライブラリの中身ハッシュを PC から埋める走査の運転手。
 * 計算自体は Worker が行い、この道具は pending が 0 になるまで POST を続けるだけ。
 * トークンと接続先は環境変数で渡し、表示も保存もしない。
 *
 * Usage:
 *   R2G_ENDPOINT=https://... R2G_TOKEN=... node tools/hash-scan.mjs --lib <id> [--max-rounds 1000]
 */
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { makeApi } from "./similar-signatures.mjs";

const libPath = (lib) => `/v1/${encodeURIComponent(lib)}`;

/** pending が 0 になるまで走査を呼ぶ。進まない応答では止めて、終わらないまま成功にしない */
export async function scanHashes(api, lib, { maxRounds = 1000, log = () => {} } = {}) {
  const started = Date.now();
  let hashed = 0;
  let skipped = 0;
  for (let round = 1; round <= maxRounds; round++) {
    const r = await api.post(`${libPath(lib)}/duplicates/scan`, {});
    hashed += r.hashed ?? 0;
    skipped = r.skipped ?? skipped;
    const pending = r.pending ?? 0;
    if (round === 1 || round % 10 === 0 || pending === 0) {
      log(`走査 ${round} 回目: 今回 ${r.hashed ?? 0} 件、残り ${pending} 件`);
    }
    if (pending === 0) {
      const seconds = ((Date.now() - started) / 1000).toFixed(1);
      log(`中身の確認が終わった: ${hashed} 件を計算、skipped ${skipped} 件、${seconds} 秒`);
      return { rounds: round, hashed, skipped, elapsedMs: Date.now() - started };
    }
    if (!r.hashed) throw new Error(`duplicates/scan が進まない (pending ${pending})`);
  }
  throw new Error(`duplicates/scan が ${maxRounds} 回で終わらない`);
}

/** CLI の本体。テストから env と api を差し替えられる */
export async function main(
  argv,
  {
    env = process.env,
    fetchImpl = fetch,
    api = null,
    log = (m) => console.log(m),
    warn = (m) => console.error(m),
  } = {},
) {
  let args;
  try {
    ({ values: args } = parseArgs({
      args: argv,
      options: {
        lib: { type: "string" },
        "max-rounds": { type: "string", default: "1000" },
      },
    }));
  } catch (e) {
    warn(`error: ${e instanceof Error ? e.message : String(e)}`);
    return 1;
  }
  if (!args.lib) {
    warn("error: --lib <id> を渡す");
    return 1;
  }
  const maxRounds = Number(args["max-rounds"]);
  if (!Number.isInteger(maxRounds) || maxRounds < 1) {
    warn("error: --max-rounds は 1 以上の整数で渡す");
    return 1;
  }
  try {
    if (!api) {
      const endpoint = String(env.R2G_ENDPOINT ?? "").trim();
      const token = String(env.R2G_TOKEN ?? "").trim();
      if (!endpoint || !token) {
        warn("error: R2G_ENDPOINT と R2G_TOKEN を環境変数で渡す");
        return 1;
      }
      api = makeApi({ endpoint, token, fetchImpl });
    }
    await scanHashes(api, args.lib, { maxRounds, log });
    return 0;
  } catch (e) {
    warn(`error: ${e instanceof Error ? e.message : String(e)}`);
    return 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = await main(process.argv.slice(2));
}
