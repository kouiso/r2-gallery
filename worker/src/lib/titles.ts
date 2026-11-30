import { SYSTEM_PREFIX } from "./const";
import type { Env } from "./env";
import { HttpError } from "./http";

/**
 * 写真・動画の表示名の置き場。META の `.system/titles-<lib>.json`（key → 表示名）。
 *
 * key（ファイル名）は書き換えない。書き換えると移動扱いになり、アルバムの所属・重複判定の記録・
 * サムネの置き場がすべて key に結び付いているので、名前を付けるたびに整合が崩れるため。
 * ゴミ箱の間も key は変わらないので、戻した時に名前も付いたまま戻る。
 */
export interface TitlesFile {
  version: 1;
  items: Record<string, string>;
}

export const TITLE_MAX = 200;

const titlesPath = (lib: string) => `${SYSTEM_PREFIX}titles-${lib}.json`;

/** 空白を畳み、制御文字・長すぎる名前は拒む。空にしたい時は呼ぶ側が null を渡す */
export function normalizeTitle(raw: unknown): string {
  if (typeof raw !== "string") throw new HttpError(400, "bad_title");
  const t = raw.replace(/\s+/g, " ").trim();
  // eslint-disable-next-line no-control-regex
  if (!t || /[\u0000-\u001f\u007f]/.test(t)) throw new HttpError(400, "bad_title");
  if ([...t].length > TITLE_MAX) throw new HttpError(400, "title_too_long");
  return t;
}

export async function loadTitles(env: Env, lib: string): Promise<Record<string, string>> {
  const obj = await env.META.get(titlesPath(lib));
  const data = obj ? await obj.json<TitlesFile>() : null;
  return data?.items ?? {};
}

/** 一覧の応答に名前を足すための読み出し。読めなくても一覧は止めない（名前が出ないだけ） */
export async function loadTitlesBestEffort(env: Env, lib: string): Promise<Record<string, string>> {
  try {
    return await loadTitles(env, lib);
  } catch (e) {
    console.error("titles_unavailable", lib, e);
    return {};
  }
}

/** etag の条件付きで書く。負けたら読み直してやり直す（ハッシュ・アルバムの保存と同じ型） */
export async function mutateTitles(
  env: Env,
  lib: string,
  mutate: (items: Record<string, string>) => boolean | void,
): Promise<void> {
  const path = titlesPath(lib);
  for (let attempt = 0; attempt < 8; attempt++) {
    const obj = await env.META.get(path);
    const data: TitlesFile = obj ? await obj.json<TitlesFile>() : { version: 1, items: {} };
    data.items ??= {};
    if (mutate(data.items) === false) return;
    const put = await env.META.put(path, JSON.stringify(data), {
      httpMetadata: { contentType: "application/json" },
      onlyIf: new Headers(obj ? { "if-match": `"${obj.etag}"` } : { "if-none-match": "*" }),
    });
    if (put) return;
  }
  throw new HttpError(503, "titles_store_contended");
}

/** 移動で key が変わる時に名前を引き継ぐ。失敗しても移動は成功させる（名前が戻るだけ） */
export async function moveTitleBestEffort(
  env: Env,
  fromLib: string,
  fromKey: string,
  toLib: string,
  toKey: string,
): Promise<void> {
  try {
    const title = (await loadTitles(env, fromLib))[fromKey];
    if (!title) return;
    await mutateTitles(env, toLib, (m) => {
      m[toKey] = title;
    });
    await mutateTitles(env, fromLib, (m) => {
      if (!(fromKey in m)) return false;
      delete m[fromKey];
    });
  } catch (e) {
    console.error("title_move_failed", fromLib, fromKey, e);
  }
}
