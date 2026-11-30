#!/usr/bin/env node
/**
 * 保存済みの物の中身のハッシュ（SHA-256）を、PC から後で埋める道具。
 *
 * アプリの「重複・似ている写真を探す」は、開くたびに POST /v1/:lib/duplicates/scan を
 * pending が 0 になるまで呼ぶ（中身を確認中… あと N 件）。重複の多いライブラリだと、これが
 * 終わるまで画面を開いたまま待つことになるので、先に PC から同じ呼び出しを最後まで回しておく。
 * 計算と記録は Worker が行う（端末の申告値は記録しない作り）。この道具は呼ぶだけで、R2 にも
 * META にも直接は書かない。終わった後にアプリで開くと、走査は 1 回の呼び出しで終わる。
 *
 * Usage:
 *   R2G_ENDPOINT=https://... R2G_TOKEN=... node tools/duplicate-scan.mjs --lib <id>
 *
 * R2G_ENDPOINT と R2G_TOKEN は表示も保存もしない（makeApi が失敗の文言にホストもトークンも入れない）。
 */
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { makeApi } from "./similar-signatures.mjs";

/** 何度呼んでも計算が進まない時に打ち切る回数（アプリの DuplicatesController.stallLimit と同じ） */
export const STALL_LIMIT = 3;

/**
 * pending が 0 になるまで走査を呼ぶ。戻り値は最後の応答と、呼んだ回数・計算した件数。
 * 進まなくなったら stalled を立てて止める（同じ物で詰まり続けて呼び続けない）
 */
export async function runScan(api, lib, { log = () => {}, maxCalls = 100_000 } = {}) {
  let idle = 0;
  let calls = 0;
  let hashed = 0;
  let last = { pending: 0, hashed: 0, skipped: 0 };
  while (calls < maxCalls) {
    last = await api.post(`/v1/${encodeURIComponent(lib)}/duplicates/scan`, {});
    calls++;
    hashed += last.hashed;
    log(
      `あと ${last.pending} 件（今回 ${last.hashed} 件・大きすぎて飛ばした物 ${last.skipped} 件）`,
    );
    if (last.pending === 0) return { ...last, calls, hashed, stalled: false };
    idle = last.hashed === 0 ? idle + 1 : 0;
    if (idle >= STALL_LIMIT) return { ...last, calls, hashed, stalled: true };
  }
  return { ...last, calls, hashed, stalled: true };
}

/** CLI の本体。テストから環境と fetch を差し替えて呼べる。戻り値は終了コード */
export async function main(
  argv,
  {
    env = process.env,
    fetchImpl = fetch,
    log = (m) => console.log(m),
    warn = (m) => console.error(m),
  } = {},
) {
  let lib;
  try {
    lib = parseArgs({ args: argv, options: { lib: { type: "string" } } }).values.lib;
  } catch (e) {
    warn(`error: ${e instanceof Error ? e.message : String(e)}`);
    return 1;
  }
  if (!lib) {
    warn("usage: duplicate-scan.mjs --lib <id>");
    return 1;
  }
  const endpoint = String(env.R2G_ENDPOINT ?? "").trim();
  const token = String(env.R2G_TOKEN ?? "").trim();
  if (!endpoint || !token) {
    warn("error: R2G_ENDPOINT と R2G_TOKEN を環境変数で渡す");
    return 1;
  }
  try {
    const r = await runScan(makeApi({ endpoint, token, fetchImpl }), lib, { log });
    if (r.stalled) {
      warn(`止めた: ${STALL_LIMIT} 回続けて 1 件も進まなかった（残り ${r.pending} 件）`);
      return 2;
    }
    log(`終わった: ${r.calls} 回の呼び出しで ${r.hashed} 件を計算した`);
    return 0;
  } catch (e) {
    warn(`error: ${e instanceof Error ? e.message : String(e)}`);
    return 1;
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = await main(process.argv.slice(2));
}
