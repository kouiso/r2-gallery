import type { Env } from "./env";
import { HttpError } from "./http";
import { errorLabel } from "./trace";

const DEFAULT_MODEL = "deepseek-flash";
const DEFAULT_BASE = "https://api.deepseek.com";

const PROMPT =
  "この写真（または動画の代表の1コマ）に、短い日本語の名前を1つ付けてください。" +
  "20文字以内、名詞中心で、記号や引用符や説明は付けず、名前だけを答えてください。";

/** 応答の1行目から名前だけを取り出す。引用符・句点・「名前:」の前置きを落とす */
export function cleanSuggestion(raw: string): string {
  const line = raw.split(/\r?\n/).find((l) => l.trim()) ?? "";
  const t = line
    .trim()
    .replace(/^(名前|タイトル)\s*[:：]\s*/, "")
    .replace(/^["'「『“]+|["'」』”。.]+$/g, "")
    .trim();
  return [...t].slice(0, 40).join("");
}

function toBase64(bytes: Uint8Array): string {
  let s = "";
  for (let i = 0; i < bytes.length; i += 0x8000) {
    s += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  }
  return btoa(s);
}

/**
 * DeepSeek の chat completions へ画像を 1 枚送り、名前の案を 1 つ返す。
 * キーは Worker の secret（DEEPSEEK_API_KEY）だけから読み、応答にもログにも出さない。
 */
export async function suggestTitle(
  env: Env,
  image: { bytes: Uint8Array; mime: string },
): Promise<string> {
  const apiKey = env.DEEPSEEK_API_KEY;
  if (!apiKey) throw new HttpError(503, "ai_not_configured");
  const base = (env.DEEPSEEK_BASE_URL || DEFAULT_BASE).replace(/\/+$/, "");
  let res: Response;
  try {
    res = await fetch(`${base}/chat/completions`, {
      method: "POST",
      headers: { "content-type": "application/json", authorization: `Bearer ${apiKey}` },
      body: JSON.stringify({
        model: env.DEEPSEEK_MODEL || DEFAULT_MODEL,
        max_tokens: 60,
        // 既定の思考モードだと思考が max_tokens を使い切り、本文が空（ai_empty）になる。短い名前だけなので切る
        thinking: { type: "disabled" },
        messages: [
          {
            role: "user",
            content: [
              { type: "text", text: PROMPT },
              {
                type: "image_url",
                image_url: { url: `data:${image.mime};base64,${toBase64(image.bytes)}` },
              },
            ],
          },
        ],
      }),
    });
  } catch (e) {
    console.error("deepseek_network", errorLabel(e));
    throw new HttpError(502, "ai_unreachable");
  }
  if (res.status === 429) throw new HttpError(429, "ai_rate_limited");
  if (!res.ok) {
    // 本文は出さない（リクエストの内容や詳細を含み得る）。状態だけ残す
    console.error("deepseek_status", res.status);
    throw new HttpError(502, "ai_failed");
  }
  const data = (await res.json().catch(() => null)) as {
    choices?: { message?: { content?: unknown } }[];
  } | null;
  const content = data?.choices?.[0]?.message?.content;
  const title = typeof content === "string" ? cleanSuggestion(content) : "";
  if (!title) throw new HttpError(502, "ai_empty");
  return title;
}
