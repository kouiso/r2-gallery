import { jpegCopy, jpegCopyExt } from "../lib/jpeg-copy";
import { IMAGE_EXT, SYSTEM_PREFIX } from "../lib/const";
import { suggestTitle } from "../lib/deepseek";
import { imageSize } from "../lib/image-size";
import type { Env } from "../lib/env";
import { writable } from "../lib/env";
import { assertUserKey, HttpError, json, readJson } from "../lib/http";
import { mutateTitles, normalizeTitle } from "../lib/titles";
import { traceErrorCode, traceLog } from "../lib/trace";
import { sniffThumbType } from "./write";

/** 送る画像の上限。DeepSeek への転送量と費用を抑える（サムネ 512px の webp は数十 KB） */
const SEND_MAX_BYTES = 4 * 1024 * 1024;
const SEND_EDGE = 1024;
/** DeepSeek が受ける画像の 1 辺の上限（画素）。原本をそのまま送る時はここで先に断る */
const SEND_MAX_EDGE = 8192;

const MIME_BY_EXT: Record<string, string> = {
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  png: "image/png",
  gif: "image/gif",
  webp: "image/webp",
};

/** PUT /v1/:lib/title {key, title|null} — 表示名の保存。null で名前を外す */
export async function handleTitlePut(req: Request, env: Env, lib: string): Promise<Response> {
  const { bucket } = writable(env, lib);
  const body = await readJson(req);
  const key = assertUserKey(body.key);
  const title = body.title === null ? null : normalizeTitle(body.title);
  // 無い物に名前だけ残すと、後で同じ key で上げた別の物に名前が付いてしまう
  if (!(await bucket.head(key))) throw new HttpError(404, "not_found");
  await mutateTitles(env, lib, (m) => {
    if (title === null) {
      if (!(key in m)) return false;
      delete m[key];
      return;
    }
    if (m[key] === title) return false;
    m[key] = title;
  });
  return json({ ok: true, key, title });
}

/**
 * POST /v1/:lib/title/suggest {key, consent:true} — DeepSeek で名前の案を 1 つ返す。保存はしない。
 * consent が true でなければ画像を送らない（非公開の写真を第三者へ出すので、送る前に利用者の許可を取る）。
 * 書き込み側の口なので、読み取り専用のライブラリは 403 で断る。
 */
export async function handleTitleSuggest(
  req: Request,
  env: Env,
  lib: string,
  trace: string,
): Promise<Response> {
  const started = Date.now();
  try {
    const { bucket } = writable(env, lib);
    const body = await readJson(req);
    const key = assertUserKey(body.key);
    if (body.consent !== true) throw new HttpError(403, "consent_required");
    if (!env.DEEPSEEK_API_KEY) throw new HttpError(503, "ai_not_configured");

    const image = await imageToSend(env, bucket, lib, key);
    const title = await suggestTitle(env, image);
    traceLog("ai.title", { trace, ok: true, ms: Date.now() - started });
    return json({ key, title });
  } catch (e) {
    traceLog("ai.title", {
      trace,
      ok: false,
      ms: Date.now() - started,
      error: e instanceof HttpError ? traceErrorCode(e.code) : "internal",
    });
    throw e;
  }
}

async function imageToSend(
  env: Env,
  bucket: R2Bucket,
  lib: string,
  key: string,
): Promise<{ bytes: Uint8Array; mime: string }> {
  // 動画は代表のコマ（サムネ）だけを送る。画像もまずサムネ（縮小済みの webp）を使い、転送量を抑える
  const thumb = await env.META.get(`${SYSTEM_PREFIX}thumbs/${lib}/${key}.webp`);
  if (thumb && thumb.size <= SEND_MAX_BYTES) {
    const bytes = new Uint8Array(await thumb.arrayBuffer());
    // 置き場は .webp だが、JPEG のサムネが入る事がある（handleThumb）。中身で型を決める
    const mime = sniffThumbType(bytes);
    if (!mime) throw new HttpError(422, "image_format_unsupported");
    return { bytes, mime };
  }
  if (!IMAGE_EXT.test(key)) throw new HttpError(409, "thumb_missing");
  const orig = await bucket.get(key);
  if (!orig) throw new HttpError(404, "not_found");
  // HEIC 系は DeepSeek の対応形式に無いので JPEG へ縮小変換してから送る
  if (jpegCopyExt(key)) {
    const copy = await jpegCopy(env, orig, SEND_EDGE);
    if (!copy) throw new HttpError(422, "image_not_convertible");
    return { bytes: copy, mime: "image/jpeg" };
  }
  const ext = key.split(".").pop()?.toLowerCase() ?? "";
  const mime = MIME_BY_EXT[ext];
  if (!mime) throw new HttpError(422, "image_format_unsupported");
  if (orig.size > SEND_MAX_BYTES) throw new HttpError(413, "image_too_large");
  const bytes = new Uint8Array(await orig.arrayBuffer());
  const size = imageSize(bytes);
  if (size && Math.max(size.width, size.height) > SEND_MAX_EDGE) {
    throw new HttpError(422, "image_dimensions_too_large");
  }
  return { bytes, mime };
}
