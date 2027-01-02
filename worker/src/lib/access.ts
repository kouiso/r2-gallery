import type { Env } from "./env";
import { HttpError, json, readJson, timingSafeEqual } from "./http";
import { sign } from "./sign";

export interface AccessJwk {
  kid?: string;
  kty?: string;
  alg?: string;
  use?: string;
  n?: string;
  e?: string;
}

export interface CaptureAccessConfig {
  teamDomain: string;
  audience: string;
  allowedEmails: Set<string>;
  keys?: AccessJwk[];
}

export interface CaptureAccessIdentity {
  email: string;
  expiresAtMs: number;
  stateHash?: string;
}

const text = new TextEncoder();

function b64urlBytes(s: string): Uint8Array {
  const b64 = s.replace(/-/g, "+").replace(/_/g, "/");
  const pad = b64.length % 4 === 0 ? "" : "=".repeat(4 - (b64.length % 4));
  const bin = atob(b64 + pad);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function b64urlText(s: string): string {
  let bin = "";
  for (const b of text.encode(s)) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function textFromB64url(s: string): string | null {
  try {
    return new TextDecoder().decode(b64urlBytes(s));
  } catch {
    return null;
  }
}

function jsonPart<T>(s: string): T {
  try {
    return JSON.parse(new TextDecoder().decode(b64urlBytes(s))) as T;
  } catch {
    throw new HttpError(403, "bad_access_token");
  }
}

function normalizeTeam(raw: string): string {
  const trimmed = raw.trim().replace(/\/+$/, "");
  if (!trimmed) return "";
  return trimmed.startsWith("https://") ? trimmed : `https://${trimmed}`;
}

const CAPTURE_ACCESS_TEST_TEAM = "https://capture-test.example";

export function captureAccessConfig(env: Env): CaptureAccessConfig {
  const teamDomain = normalizeTeam(env.CAPTURE_ACCESS_TEAM ?? "");
  let keys: AccessJwk[] | undefined;
  // 固定鍵は使い捨て検証だけに閉じる。本番の team へ誤って残ると Access を通らずに済む逃げ道になる。
  if (
    teamDomain === CAPTURE_ACCESS_TEST_TEAM &&
    typeof env.CAPTURE_ACCESS_JWKS === "string" &&
    env.CAPTURE_ACCESS_JWKS
  ) {
    try {
      const parsed = JSON.parse(env.CAPTURE_ACCESS_JWKS) as { keys?: AccessJwk[] } | AccessJwk[];
      keys = Array.isArray(parsed) ? parsed : parsed.keys;
    } catch {
      keys = undefined;
    }
  }
  return {
    teamDomain,
    audience: (env.CAPTURE_ACCESS_AUD ?? "").trim(),
    allowedEmails: new Set(
      (env.CAPTURE_ACCESS_EMAILS ?? "")
        .split(",")
        .map((v) => v.trim().toLowerCase())
        .filter(Boolean),
    ),
    keys,
  };
}

async function fetchJwks(teamDomain: string): Promise<AccessJwk[]> {
  // 利用頻度は低いので、その度に鍵を取る。Access 側の鍵の入れ替わりで古い鍵を抱えない。
  const res = await fetch(`${teamDomain}/cdn-cgi/access/certs`, {
    headers: { accept: "application/json" },
  });
  if (!res.ok) throw new HttpError(502, "access_certs_unavailable");
  const body = (await res.json()) as { keys?: AccessJwk[] };
  if (!Array.isArray(body.keys)) throw new HttpError(502, "access_certs_unavailable");
  return body.keys;
}

/** Cloudflare Access の application JWT を署名・期限・対象・利用者まで確かめる。 */
export async function validateCaptureAccessJwt(
  token: string,
  config: CaptureAccessConfig,
  nowMs = Date.now(),
): Promise<CaptureAccessIdentity> {
  if (!config.teamDomain || !config.audience || config.allowedEmails.size === 0) {
    throw new HttpError(503, "access_not_configured");
  }
  const parts = token.split(".");
  const [headerPart, payloadPart, signaturePart] = parts;
  if (parts.length !== 3 || !headerPart || !payloadPart || !signaturePart) {
    throw new HttpError(403, "bad_access_token");
  }
  const header = jsonPart<{ alg?: string; kid?: string }>(headerPart);
  if (header.alg !== "RS256" || !header.kid) throw new HttpError(403, "bad_access_token");
  const keys = config.keys ?? (await fetchJwks(config.teamDomain));
  const jwk = keys.find((k) => k.kid === header.kid && k.kty === "RSA" && k.n && k.e);
  if (!jwk) throw new HttpError(403, "bad_access_token");
  const key = await crypto.subtle.importKey(
    "jwk",
    { kty: "RSA", n: jwk.n, e: jwk.e, alg: "RS256", ext: false },
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const ok = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5",
    key,
    b64urlBytes(signaturePart),
    text.encode(`${headerPart}.${payloadPart}`),
  );
  if (!ok) throw new HttpError(403, "bad_access_token");

  const payload = jsonPart<{
    aud?: string | string[];
    email?: string;
    exp?: number;
    nbf?: number;
    iss?: string;
  }>(payloadPart);
  const iss = (payload.iss ?? "").replace(/\/+$/, "");
  if (iss !== config.teamDomain) throw new HttpError(403, "bad_access_token");
  const aud = Array.isArray(payload.aud) ? payload.aud : [payload.aud];
  if (!aud.includes(config.audience)) throw new HttpError(403, "bad_access_token");
  const now = Math.floor(nowMs / 1000);
  if (typeof payload.exp !== "number" || payload.exp <= now)
    throw new HttpError(403, "bad_access_token");
  if (typeof payload.nbf === "number" && payload.nbf > now)
    throw new HttpError(403, "bad_access_token");
  const email = (payload.email ?? "").toLowerCase();
  if (!email) throw new HttpError(403, "bad_access_token");
  if (!config.allowedEmails.has(email)) throw new HttpError(403, "access_denied");
  return { email, expiresAtMs: payload.exp * 1000 };
}

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", text.encode(value));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** Access JWT そのものではなく、この用途だけに使える証しをアプリへ渡す。 */
export async function issueCaptureAccessPermit(
  env: Env,
  identity: CaptureAccessIdentity,
  stateHash: string,
): Promise<string> {
  const exp = Math.floor(identity.expiresAtMs / 1000);
  const sig = await sign(env, "capture-access", `${identity.email}\n${stateHash}`, exp);
  return `${exp}.${b64urlText(identity.email)}.${stateHash}.${sig}`;
}

/** アプリが保存した証しを確かめる。署名だけでなく、今の許可一覧にもまだ居ることを見る。 */
export async function validateCaptureAccessPermit(
  env: Env,
  permit: string,
  nowMs = Date.now(),
): Promise<CaptureAccessIdentity> {
  const [expText, emailPart, stateHash, sig, extra] = permit.split(".");
  if (!expText || !emailPart || !stateHash || !sig || extra !== undefined)
    throw new HttpError(403, "bad_access_token");
  const exp = Number(expText);
  if (!Number.isInteger(exp) || exp * 1000 <= nowMs) throw new HttpError(403, "bad_access_token");
  const email = textFromB64url(emailPart)?.toLowerCase();
  if (!email) throw new HttpError(403, "bad_access_token");
  const expected = await sign(env, "capture-access", `${email}\n${stateHash}`, exp);
  if (!timingSafeEqual(sig, expected)) throw new HttpError(403, "bad_access_token");
  const config = captureAccessConfig(env);
  // 許可一覧を空にした時は設定不備として残さず、既存の証しも切る。権限の取り消しは常に保護ONへ倒す。
  if (!config.allowedEmails.has(email)) throw new HttpError(403, "access_denied");
  return { email, expiresAtMs: exp * 1000, stateHash };
}

const redirect = (fragment: string): Response =>
  new Response(null, {
    status: 302,
    headers: {
      location: `r2g://capture-access#${fragment}`,
      "cache-control": "no-store",
    },
  });

/** Access が通した JWT をアプリへ返す。JWT はフラグメントへ置き、URL ログへ残さない。 */
export async function handleCaptureAccessLogin(req: Request, env: Env): Promise<Response> {
  const jwt = req.headers.get("cf-access-jwt-assertion") ?? "";
  if (!jwt) throw new HttpError(403, "access_required");
  const stateHash = new URL(req.url).searchParams.get("state_hash") ?? "";
  if (!/^[a-f0-9]{64}$/.test(stateHash)) throw new HttpError(400, "bad_access_state");
  try {
    const identity = await validateCaptureAccessJwt(jwt, captureAccessConfig(env));
    const permit = await issueCaptureAccessPermit(env, identity, stateHash);
    return redirect(`token=${encodeURIComponent(permit)}`);
  } catch (e) {
    if (e instanceof HttpError && e.code === "access_denied")
      return redirect("error=access_denied");
    throw e;
  }
}

/** アプリが受け取った証しを、設定の表示前にもう一度 Worker で確かめる。 */
export async function handleCaptureAccessVerify(req: Request, env: Env): Promise<Response> {
  const body = await readJson(req);
  const permit = typeof body.permit === "string" ? body.permit : "";
  const state = typeof body.state === "string" ? body.state : "";
  if (!permit) throw new HttpError(400, "bad_access_token");
  if (!/^[A-Za-z0-9_-]{32,128}$/.test(state)) throw new HttpError(400, "bad_access_state");
  const identity = await validateCaptureAccessPermit(env, permit);
  if (identity.stateHash !== (await sha256Hex(state))) throw new HttpError(403, "bad_access_token");
  return json({ allowed: true, expiresAt: identity.expiresAtMs });
}
