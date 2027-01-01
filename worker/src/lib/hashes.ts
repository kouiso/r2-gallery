import type { Catalog, CatalogRow } from "./catalog";
import { SYSTEM_PREFIX } from "./const";
import type { Env } from "./env";
import { errorLabel, StoreError } from "./trace";

/**
 * 中身のハッシュ(SHA-256)の置き場。META の `.system/hashes-<lib>.json`（base）と、
 * `.system/hashes-<lib>/log/` の小さな追記。
 *
 * オブジェクトのメタデータには置かない: 既にある物へ後から足すには書き直しが要り、
 * 書き直すと uploaded が変わって一覧の並びが崩れる。
 * 記録は key と etag の組に付く。上書きを許さない作りなので、key と etag が同じなら中身も同じ。
 */
export interface HashRecord {
  size: number;
  etag: string;
  sha256: string;
}

export interface HashesFile {
  version: 1;
  items: Record<string, HashRecord>;
}

interface HashLogFile {
  version: 1;
  items: Record<string, HashRecord>;
  deleted?: Record<string, HashRecord>;
}

const hashesPath = (lib: string) => `${SYSTEM_PREFIX}hashes-${lib}.json`;
const hashLogPrefix = (lib: string) => `${SYSTEM_PREFIX}hashes-${lib}/log/`;
const HASH_LOG_COMPACT_THRESHOLD = 32;
const SHA256_HEX = /^[0-9a-f]{64}$/;

interface HashStoreSnapshot {
  data: HashesFile;
  baseEtag: string | null;
  logEtags: Map<string, string>;
  fingerprint: string;
}

interface HashCacheEntry extends HashStoreSnapshot {
  etag: string;
}

const hashesMem = new Map<string, HashCacheEntry>();

/** テスト用: isolate が持つ写しを捨てる */
export function resetHashesMemory(): void {
  hashesMem.clear();
}

/** 別のライブラリの写しを捨て、1 つの大きなライブラリ分だけに抑える */
export function focusHashesMemory(lib: string): void {
  for (const id of hashesMem.keys()) if (id !== lib) hashesMem.delete(id);
}

const hashLogFingerprint = (logs: readonly R2Object[]): string =>
  JSON.stringify(
    logs
      .map((o): [string, string] => [o.key, o.etag])
      .sort((a, b) =>
        a[0] === b[0] ? (a[1] === b[1] ? 0 : a[1] < b[1] ? -1 : 1) : a[0] < b[0] ? -1 : 1,
      ),
  );

async function listHashLogs(env: Env, lib: string): Promise<R2Object[]> {
  const prefix = hashLogPrefix(lib);
  const out: R2Object[] = [];
  let cursor: string | undefined;
  do {
    const page = await env.META.list({ prefix, cursor, limit: 1000 });
    out.push(...page.objects);
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  return out;
}

const parseHashesFile = async (obj: R2ObjectBody | null): Promise<HashesFile> => {
  const data: HashesFile = obj ? await obj.json<HashesFile>() : { version: 1, items: {} };
  data.items ??= {};
  return data;
};

const parseHashLogFile = async (obj: R2ObjectBody): Promise<HashLogFile> => {
  const data = await obj.json<HashLogFile>();
  data.items ??= {};
  return data;
};

async function mergeHashLogs(
  base: HashesFile,
  logs: readonly R2Object[],
  env: Env,
): Promise<HashesFile> {
  const ordered = [...logs].sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
  // 同時に数十件を開くと R2 の接続を使い切ることがあるので、小さく区切って読む
  for (let i = 0; i < ordered.length; i += 16) {
    const bodies = await Promise.all(
      ordered.slice(i, i + 16).map(async (o) => {
        const got = await env.META.get(o.key);
        return got ? parseHashLogFile(got) : null;
      }),
    );
    for (const log of bodies) {
      if (!log) throw new StoreError("hash_log_missing");
      for (const [key, rec] of Object.entries(log.deleted ?? {})) {
        const current = base.items[key];
        if (
          current?.size === rec.size &&
          current.etag === rec.etag &&
          current.sha256 === rec.sha256
        ) {
          delete base.items[key];
        }
      }
      Object.assign(base.items, log.items);
    }
  }
  return base;
}

async function readHashStore(env: Env, lib: string): Promise<HashStoreSnapshot> {
  // log は消えずに残るのが普通だが、畳み込みと同時に走ると一覧にあった物を読む前に消える。
  // 欠けたまま写しを貯えると無かったことになるので、その時だけ読み直す
  for (let attempt = 0; attempt < 4; attempt++) {
    const [baseObj, logs] = await Promise.all([
      env.META.get(hashesPath(lib)),
      listHashLogs(env, lib),
    ]);
    try {
      const data = await mergeHashLogs(await parseHashesFile(baseObj), logs, env);
      const logEtags = new Map(logs.map((o) => [o.key, o.etag]));
      const baseEtag = baseObj?.etag ?? null;
      return {
        data,
        baseEtag,
        logEtags,
        fingerprint: `${baseEtag ?? "-"}\n${hashLogFingerprint(logs)}`,
      };
    } catch (e) {
      if (!(e instanceof Error) || e.message !== "hash_log_missing") throw e;
    }
  }
  throw new StoreError("hashes_store_contended");
}

export const isSha256Hex = (v: unknown): v is string => typeof v === "string" && SHA256_HEX.test(v);

const hex = (buf: ArrayBuffer): string =>
  [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");

export async function sha256OfBytes(data: ArrayBuffer | Uint8Array): Promise<string> {
  return hex(await crypto.subtle.digest("SHA-256", data));
}

/** R2 の中身をストリームのまま読んで SHA-256 を返す。大きい動画をメモリに載せない。 */
export async function sha256OfObject(
  bucket: R2Bucket,
  key: string,
): Promise<{ sha256: string; size: number; etag: string } | null> {
  const obj = await bucket.get(key);
  if (!obj) return null;
  const digest = new crypto.DigestStream("SHA-256");
  await obj.body.pipeTo(digest);
  return { sha256: hex(await digest.digest), size: obj.size, etag: obj.etag };
}

// アルバムと違い、この一覧は利用者の操作ではなく計算結果。新しい記録は小さな log に足し、
// 大きな base はまとめ直す時だけ書き直す。走査のたびに全件分の JSON を読み書きすると、
// 記録が増えたライブラリほど計算そのものより保存の方が長くなる。
export async function loadHashes(env: Env, lib: string): Promise<HashesFile> {
  return (await readHashStore(env, lib)).data;
}

/**
 * SHA-256 の記録を fingerprint 付きで読む。base と log の etag が同じなら手元の写しを使う。
 * 返す中身は共有なので書き換えないこと（書くのはこのファイルの mutateHashes だけ）。
 */
export async function loadHashesCached(
  env: Env,
  lib: string,
): Promise<{ etag: string; data: HashesFile }> {
  const have = hashesMem.get(lib);
  if (!have) {
    const snapshot = await readHashStore(env, lib);
    const entry: HashCacheEntry = { ...snapshot, etag: snapshot.fingerprint };
    hashesMem.set(lib, entry);
    return { etag: entry.etag, data: entry.data };
  }
  const path = hashesPath(lib);
  const [baseObj, logs] = await Promise.all([
    env.META.get(path, have.baseEtag ? { onlyIf: { etagDoesNotMatch: have.baseEtag } } : undefined),
    listHashLogs(env, lib),
  ]);
  const baseUnchanged = Boolean(
    have.baseEtag ? baseObj && (!("body" in baseObj) || !baseObj.body) : baseObj === null,
  );
  const baseEtag = baseUnchanged ? have.baseEtag : (baseObj?.etag ?? null);
  const fingerprint = `${baseEtag ?? "-"}\n${hashLogFingerprint(logs)}`;
  if (have.fingerprint === fingerprint) return { etag: have.etag, data: have.data };

  // base が同じまま log だけ増えた時は、手元の写しに新しい log だけ足す。走査の2回目以降で
  // 変わっていない全件分の base を取り直さない。base が変わる畳み込みの時だけ全部を読み直す
  if (baseUnchanged) {
    const current = new Map(logs.map((o) => [o.key, o.etag]));
    const missingOldLog = [...have.logEtags.keys()].some((key) => !current.has(key));
    const changedOldLog = [...have.logEtags.entries()].some(
      ([key, etag]) => current.get(key) !== undefined && current.get(key) !== etag,
    );
    if (!missingOldLog && !changedOldLog) {
      const freshLogs = logs.filter((o) => !have.logEtags.has(o.key));
      let data: HashesFile | null = null;
      try {
        data = await mergeHashLogs({ version: 1, items: { ...have.data.items } }, freshLogs, env);
      } catch (e) {
        if (!(e instanceof Error) || e.message !== "hash_log_missing") throw e;
      }
      if (data) {
        const entry: HashCacheEntry = {
          data,
          baseEtag,
          logEtags: new Map(logs.map((o) => [o.key, o.etag])),
          fingerprint,
          etag: fingerprint,
        };
        hashesMem.set(lib, entry);
        return { etag: entry.etag, data: entry.data };
      }
    }
  }

  // 変わった時だけ base と log を読み直す。変わらない呼び出しでは、base の条件付き GET と
  // log の一覧だけで手元の写しを使う
  const snapshot = await readHashStore(env, lib);
  const entry: HashCacheEntry = { ...snapshot, etag: snapshot.fingerprint };
  hashesMem.set(lib, entry);
  return { etag: entry.etag, data: entry.data };
}

/** base を etag の条件付きで書き、読み込んだ log を消す。負けたら読み直してやり直す。
 * 変更は先に小さな log へも残す。base へ畳んでから古い log を消すまでの間に読まれても、
 * 畳んだ変更が古い追記の再適用で巻き戻らないようにするため。 */
export async function mutateHashes(
  env: Env,
  lib: string,
  mutate: (data: HashesFile) => boolean | void,
): Promise<HashesFile> {
  const path = hashesPath(lib);
  for (let attempt = 0; attempt < 8; attempt++) {
    const snapshot = await readHashStore(env, lib);
    const { data } = snapshot;
    const before = new Map(Object.entries(data.items));
    const changed = mutate(data) !== false;
    // 変える物が無くても log を抱えている時は、この機会に base へ畳む。畳まないと
    // 読むたびに小さな log の一覧と中身を取り続ける
    if (!changed && snapshot.logEtags.size === 0) return data;

    let mutationLogKey: string | null = null;
    if (changed) {
      const upserts: Record<string, HashRecord> = {};
      for (const [key, rec] of Object.entries(data.items)) {
        if (JSON.stringify(before.get(key)) !== JSON.stringify(rec)) upserts[key] = rec;
      }
      const deleted = Object.fromEntries(
        [...before.entries()].filter(([key]) => !(key in data.items)),
      );
      // 削除を base へ畳む書き込みと log の片付けは分かれている。片付け前に読まれた
      // 追加 log だけで削除が無かったことにならないよう、消した記録の中身ごと log へ残す
      mutationLogKey = await appendHashLog(env, lib, upserts, deleted, snapshot.logEtags.keys());
    }

    const put = await env.META.put(path, JSON.stringify(data), {
      httpMetadata: { contentType: "application/json" },
      onlyIf: new Headers(
        snapshot.baseEtag ? { "if-match": `"${snapshot.baseEtag}"` } : { "if-none-match": "*" },
      ),
    });
    if (!put) continue;
    hashesMem.delete(lib);
    const keys = [...snapshot.logEtags.keys(), ...(mutationLogKey ? [mutationLogKey] : [])];
    try {
      for (let i = 0; i < keys.length; i += 1000) {
        await env.META.delete(keys.slice(i, i + 1000));
      }
    } catch (e) {
      // base にはもう入っている。消えなかった log は次の畳み込みで消す
      console.error(
        "hash_log_cleanup_failed",
        lib,
        keys.length,
        e instanceof Error ? e.name : "error",
      );
    }
    return data;
  }
  throw new StoreError("hashes_store_contended");
}

const hashLogKey = (lib: string, afterKeys: Iterable<string> = []): string => {
  const prefix = hashLogPrefix(lib);
  let time = Date.now();
  for (const key of afterKeys) {
    const match = /^(\d+)-/.exec(key.startsWith(prefix) ? key.slice(prefix.length) : key);
    const existing = match?.[1] ? Number(match[1]) : Number.NaN;
    if (Number.isFinite(existing)) time = Math.max(time, existing + 1);
  }
  return `${prefix}${time}-${crypto.randomUUID()}.json`;
};

async function appendHashLog(
  env: Env,
  lib: string,
  items: Record<string, HashRecord>,
  deleted: Record<string, HashRecord> = {},
  afterKeys: Iterable<string> = [],
): Promise<string | null> {
  if (!Object.keys(items).length && !Object.keys(deleted).length) return null;
  const key = hashLogKey(lib, afterKeys);
  const body: HashLogFile = { version: 1, items };
  if (Object.keys(deleted).length) body.deleted = { ...deleted };
  const put = await env.META.put(key, JSON.stringify(body), {
    httpMetadata: { contentType: "application/json" },
  });
  if (!put) throw new StoreError("hash_log_write_failed");
  return key;
}

async function appendHashes(
  env: Env,
  lib: string,
  items: Record<string, HashRecord>,
): Promise<void> {
  if (!Object.keys(items).length) return;
  const key = await appendHashLog(env, lib, items);
  if (!key) throw new StoreError("hash_log_write_failed");

  // log が増えたままだと読み込みの外部呼び出しが増える。閾値ごとに 1 回だけ base へ畳めば、
  // 1 件ずつ全件を書き直さずに済む
  if ((await listHashLogs(env, lib)).length >= HASH_LOG_COMPACT_THRESHOLD) {
    try {
      await mutateHashes(env, lib, () => false);
    } catch (e) {
      console.error("hash_compact_failed", lib, errorLabel(e));
    }
  }
}

/**
 * アップロードが成功した後の記録。失敗を 5xx にすると、保存済みなのにアプリがやり直して
 * 409 になり「名前 (2)」で二重保存される。なので握りつぶして記録だけ残す。
 */
export async function recordHashBestEffort(
  env: Env,
  lib: string,
  key: string,
  rec: HashRecord,
): Promise<void> {
  try {
    await appendHashes(env, lib, { [key]: rec });
  } catch (e) {
    console.error("hash_record_failed", lib, errorLabel(e));
  }
}

export async function dropHashBestEffort(
  env: Env,
  lib: string,
  key: string,
  expected: Pick<R2Object, "size" | "etag">,
): Promise<void> {
  try {
    await mutateHashes(env, lib, (d) => {
      const rec = d.items[key];
      if (!rec || rec.size !== expected.size || rec.etag !== expected.etag) return false;
      delete d.items[key];
    });
  } catch (e) {
    console.error("hash_drop_failed", lib, e instanceof Error ? e.name : "error");
  }
}

/**
 * まとめてゴミ箱へ送った物の記録を 1 回の書き込みで落とす。1 件ずつ落とすと、40 件で
 * 数 MB のファイルを 40 回読み書きすることになり、外部呼び出しの上限と CPU 時間を食う。
 * 落とす物が無ければ書かない。同名で入れ替わった物を消さないよう、送った物の etag と
 * 変わった記録は残す。落とせたら true、変える物が無い・失敗した時は false
 * （失敗は握りつぶす: 一覧に無い key の記録は使われず、走査を終えた時の掃除で消える）。
 */
export async function dropHashesBestEffort(
  env: Env,
  lib: string,
  keys: readonly (Pick<R2Object, "size" | "etag"> & { key: string })[],
): Promise<boolean> {
  if (!keys.length) return false;
  let dropped = false;
  try {
    await mutateHashes(env, lib, (d) => {
      dropped = false;
      for (const expected of keys) {
        const rec = d.items[expected.key];
        if (!rec || rec.size !== expected.size || rec.etag !== expected.etag) continue;
        delete d.items[expected.key];
        dropped = true;
      }
      return dropped;
    });
    return dropped;
  } catch (e) {
    console.error("hash_drop_failed", lib, keys.length, e instanceof Error ? e.name : "error");
    return false;
  }
}

/** 今ある物と etag・サイズが合う記録だけを有効とする。合わない記録は古い中身の物。 */
export function validHash(hashes: HashesFile, row: CatalogRow): string | null {
  const rec = hashes.items[row[0]];
  return rec && rec.etag === row[3] && rec.size === row[1] ? rec.sha256 : null;
}

const PLAIN_MD5 = /^[0-9a-f]{32}$/;

/**
 * サイズが同じ物の束のうち、SHA-256 を比べる必要がある物を返す。
 *
 * 単発 PUT の etag は中身の MD5 なので、etag が違う 2 つは中身も違う。5 万件あると
 * たまたま同じサイズになる別の写真が数百組あり、全部読んで計算すると何 GB にもなる。
 * 「同じ」と決めるのは SHA-256 のまま、違うと分かる物だけを先に外す。
 * 複数パートで上げた物の etag は MD5 ではないので、束に 1 つでもあれば全員を比べる。
 */
export function needsHash(group: CatalogRow[]): CatalogRow[] {
  if (group.length < 2) return [];
  if (group.some((r) => !PLAIN_MD5.test(r[3]))) return group;
  const count = new Map<string, number>();
  for (const r of group) count.set(r[3], (count.get(r[3]) ?? 0) + 1);
  return group.filter((r) => (count.get(r[3]) ?? 0) > 1);
}

export interface HashBudget {
  /** 1 回の呼び出しで読む量の目安。超えた所で止め、残りは次の呼び出しに回す */
  bytes: number;
  /** これより大きい物は計算しない（Worker の CPU 時間に収まらない） */
  maxObjectBytes: number;
  /**
   * 1 回の呼び出しで読む件数の上限。小さい物ばかりだと量の目安に届く前に、
   * 1 リクエストの外部呼び出しの上限（1000 回）を超えて落ちる
   */
  objects: number;
}

export function hashBudget(env: Env): HashBudget {
  // 96 MiB では本番の大きい物が残る帯で error 1102 になり、32 MiB では通った。
  // 1 回を小さくしても合計の読む量は変わらないので、確実に終わる幅を既定にする
  const num = (raw: string | undefined, fallback: number) => {
    const n = Number(raw);
    return raw !== undefined && raw !== "" && Number.isFinite(n) && n > 0 ? n : fallback;
  };
  return {
    bytes: num(env.DUP_SCAN_BYTES, 32 * 1024 * 1024),
    maxObjectBytes: num(env.DUP_MAX_OBJECT_BYTES, 1024 * 1024 * 1024),
    objects: Math.min(400, num(env.DUP_SCAN_OBJECTS, 200)),
  };
}

export interface EnsureResult {
  /** key → sha256（有効な記録がある物・今計算した物） */
  known: Map<string, string>;
  hashed: number;
  /** 記録が残らず次の呼び出しでも計算が要る数（予算で残した物と、書き込めなかった物） */
  pending: number;
  /** 大きすぎて計算しない数 */
  skipped: number;
}

/**
 * 計算した記録をここまで溜めたら書く。小さい写真ばかりの回に 40 件ごとの小さな log を
 * いくつも作ると、読む時の外部呼び出しが増える。量で区切れば、終わりの 1 個にまとまり、
 * 大きい動画の回は 1 本ごとに残る
 */
const FLUSH_BYTES = 32 * 1024 * 1024;
/**
 * 量に届かなくても、前に書いてからこれだけ経ったら書く。小さい物でも読むのが遅い回に途中で
 * 切られると、終わりの 1 個だけでは 1 回ぶんの計算が全部残らないため。アプリの受け取りの
 * 待ち時間（5 分）よりずっと短くする
 */
const FLUSH_MS = 10_000;

// 読み出しは待ち時間が大部分で、本体をメモリへ溜めずに流せる。16 本は本番の走査で
// error 1102 になり、12 本まで速さが頭打ちだったので、余裕を残して 8 本にする
export const HASH_READ_PARALLEL = 8;

/** 決まった本数だけ平行して走らせ、早く終わった所から次の物を読む */
export async function runReadPool<T>(
  items: readonly T[],
  parallel: number,
  fn: (item: T) => Promise<void>,
): Promise<void> {
  let next = 0;
  const workers = Array.from({ length: Math.min(parallel, items.length) }, async () => {
    while (next < items.length) {
      const item = items[next++]!;
      await fn(item);
    }
  });
  await Promise.all(workers);
}

/**
 * 渡された物のうち、有効な記録が無い物を計算して記録する。小さい物から進める
 * （大きい動画 1 本で予算を使い切って、写真が 1 枚も進まないのを避ける）。
 */
export async function ensureHashes(
  env: Env,
  lib: string,
  bucket: R2Bucket,
  rows: CatalogRow[],
  budget: HashBudget,
): Promise<EnsureResult> {
  const hashes = (await loadHashesCached(env, lib)).data;
  const known = new Map<string, string>();
  const todo: CatalogRow[] = [];
  let skipped = 0;
  for (const row of rows) {
    const have = validHash(hashes, row);
    if (have) known.set(row[0], have);
    else if (row[1] > budget.maxObjectBytes) skipped++;
    else todo.push(row);
  }
  todo.sort((a, b) => a[1] - b[1]);
  const picked: CatalogRow[] = [];
  let bytes = 0;
  for (const row of todo) {
    if (picked.length >= budget.objects) break;
    if (picked.length && bytes + row[1] > budget.bytes) break;
    picked.push(row);
    bytes += row[1];
  }
  let hashed = 0;
  let unsaved = 0;
  let fresh = new Map<string, HashRecord>();
  let freshBytes = 0;
  let flushedAt = Date.now();
  const flush = async () => {
    flushedAt = Date.now();
    if (!fresh.size) return;
    const batch = fresh;
    fresh = new Map();
    freshBytes = 0;
    try {
      await appendHashes(env, lib, Object.fromEntries(batch));
      hashed += batch.size;
    } catch (e) {
      // 記録できなくても今回の答えは出せる。次回また計算するだけ
      unsaved += batch.size;
      console.error("hash_record_failed", lib, errorLabel(e));
    }
  };
  // 溜まった量か経った時間ごとに記録する。最後にまとめて書くと、途中で落ちた時に 1 件も残らず、
  // 次の呼び出しも同じ所で落ち続ける
  await runReadPool(picked, HASH_READ_PARALLEL, async (row) => {
    const got = await sha256OfObject(bucket, row[0]);
    // 一覧の後に消えた・入れ替わった物は記録しない（次の一覧で改めて見る）
    if (!got || got.etag !== row[3]) return;
    fresh.set(row[0], { size: got.size, etag: got.etag, sha256: got.sha256 });
    freshBytes += got.size;
    known.set(row[0], got.sha256);
    if (freshBytes >= FLUSH_BYTES || Date.now() - flushedAt >= FLUSH_MS) await flush();
  });
  await flush();
  return { known, hashed, pending: todo.length - picked.length + unsaved, skipped };
}

export interface DuplicateGroup {
  sha256: string;
  size: number;
  rows: CatalogRow[];
}

export interface DuplicateScanState {
  groups: DuplicateGroup[];
  /** 比べる必要があるのに、まだ計算していない物 */
  pending: CatalogRow[];
  skipped: number;
}

/** 記録済みのハッシュから重複の束を作る。計算はしない。 */
export function duplicateState(
  catalog: Catalog,
  hashes: HashesFile,
  maxObjectBytes: number,
): DuplicateScanState {
  const groups: DuplicateGroup[] = [];
  const pending: CatalogRow[] = [];
  let skipped = 0;
  for (const [size, sameSize] of catalog.bySize()) {
    const bySha = new Map<string, CatalogRow[]>();
    for (const row of needsHash(sameSize)) {
      const sha = validHash(hashes, row);
      if (!sha) {
        if (size > maxObjectBytes) skipped++;
        else pending.push(row);
        continue;
      }
      const list = bySha.get(sha);
      if (list) list.push(row);
      else bySha.set(sha, [row]);
    }
    for (const [sha256, rows] of bySha) {
      if (rows.length < 2) continue;
      // 古い物を先頭に置く。先頭が「残す」の初期値になる
      rows.sort((a, b) => a[2] - b[2] || (a[0] < b[0] ? -1 : 1));
      groups.push({ sha256, size, rows });
    }
  }
  const reclaim = (g: DuplicateGroup) => (g.rows.length - 1) * g.size;
  groups.sort((a, b) => reclaim(b) - reclaim(a) || (a.sha256 < b.sha256 ? -1 : 1));
  return { groups, pending, skipped };
}
