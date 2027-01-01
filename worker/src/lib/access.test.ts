import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";

import type { Env } from "./env";
import {
  captureAccessConfig,
  handleCaptureAccessLogin,
  handleCaptureAccessVerify,
  issueCaptureAccessPermit,
  validateCaptureAccessJwt,
  validateCaptureAccessPermit,
  type AccessJwk,
} from "./access";

const TEAM = "https://capture-test.example";
const AUD = "test-access-aud";
const EMAIL = "owner@example.com";

const b64urlText = (s: string) =>
  btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

function b64urlBytes(buf: ArrayBuffer): string {
  let s = "";
  for (const b of new Uint8Array(buf)) s += String.fromCharCode(b);
  return b64urlText(s);
}

async function makeKey() {
  const pair = (await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign", "verify"],
  )) as CryptoKeyPair;
  const jwk = (await crypto.subtle.exportKey("jwk", pair.publicKey)) as AccessJwk;
  jwk.kid = "test-key";
  return { pair, jwk };
}

async function signJwt(
  key: CryptoKey,
  claims: Record<string, unknown>,
  header: Record<string, unknown> = {},
): Promise<string> {
  const h = b64urlText(JSON.stringify({ alg: "RS256", kid: "test-key", typ: "JWT", ...header }));
  const p = b64urlText(JSON.stringify(claims));
  const sig = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(`${h}.${p}`),
  );
  return `${h}.${p}.${b64urlBytes(sig)}`;
}

function config(jwk: AccessJwk) {
  return {
    teamDomain: TEAM,
    audience: AUD,
    allowedEmails: new Set([EMAIL]),
    keys: [jwk],
  };
}

function testEnv(jwk: AccessJwk): Env {
  return {
    ...env,
    CAPTURE_ACCESS_TEAM: TEAM,
    CAPTURE_ACCESS_AUD: AUD,
    CAPTURE_ACCESS_EMAILS: EMAIL,
    CAPTURE_ACCESS_JWKS: JSON.stringify({ keys: [jwk] }),
  } as Env;
}

const claims = (extra: Record<string, unknown> = {}) => ({
  aud: [AUD],
  email: EMAIL,
  exp: Math.floor(Date.now() / 1000) + 600,
  iat: Math.floor(Date.now() / 1000),
  iss: `${TEAM}/`,
  type: "app",
  sub: "user-id",
  ...extra,
});

describe("capture access JWT", () => {
  it("accepts a signed token for an allowed email", async () => {
    const { pair, jwk } = await makeKey();
    const jwt = await signJwt(pair.privateKey, claims());
    const identity = await validateCaptureAccessJwt(jwt, config(jwk));
    expect(identity.email).toBe(EMAIL);
    expect(identity.expiresAtMs).toBeGreaterThan(Date.now());
  });

  it("rejects a token for another email even when the signature is valid", async () => {
    const { pair, jwk } = await makeKey();
    const jwt = await signJwt(pair.privateKey, claims({ email: "other@example.com" }));
    await expect(validateCaptureAccessJwt(jwt, config(jwk))).rejects.toMatchObject({
      code: "access_denied",
    });
  });

  it("rejects a tampered payload", async () => {
    const { pair, jwk } = await makeKey();
    const jwt = await signJwt(pair.privateKey, claims());
    const [h, , s] = jwt.split(".");
    const badPayload = b64urlText(JSON.stringify(claims({ email: "other@example.com" })));
    await expect(
      validateCaptureAccessJwt(`${h}.${badPayload}.${s}`, config(jwk)),
    ).rejects.toMatchObject({
      code: "bad_access_token",
    });
  });

  it("rejects an expired token", async () => {
    const { pair, jwk } = await makeKey();
    const jwt = await signJwt(pair.privateKey, claims({ exp: Math.floor(Date.now() / 1000) - 1 }));
    await expect(validateCaptureAccessJwt(jwt, config(jwk))).rejects.toMatchObject({
      code: "bad_access_token",
    });
  });

  it("login redirects the validated token to the app fragment", async () => {
    const { pair, jwk } = await makeKey();
    const jwt = await signJwt(pair.privateKey, claims());
    const res = await handleCaptureAccessLogin(
      new Request("https://api.example/access/capture-policy", {
        headers: { "cf-access-jwt-assertion": jwt },
      }),
      testEnv(jwk),
    );
    expect(res.status).toBe(302);
    const location = res.headers.get("location") ?? "";
    expect(location.startsWith("r2g://capture-access#token=")).toBe(true);
    const permit = decodeURIComponent(location.slice("r2g://capture-access#token=".length));
    expect(permit).not.toBe(jwt);
    const identity = await validateCaptureAccessPermit(testEnv(jwk), permit);
    expect(identity.email).toBe(EMAIL);
  });

  it("login redirects an authenticated but unlisted user without a token", async () => {
    const { pair, jwk } = await makeKey();
    const jwt = await signJwt(pair.privateKey, claims({ email: "other@example.com" }));
    const res = await handleCaptureAccessLogin(
      new Request("https://api.example/access/capture-policy", {
        headers: { "cf-access-jwt-assertion": jwt },
      }),
      testEnv(jwk),
    );
    expect(res.status).toBe(302);
    expect(res.headers.get("location")).toBe("r2g://capture-access#error=access_denied");
  });

  it("verify accepts the issued permit through the bearer-protected API handler", async () => {
    const { pair, jwk } = await makeKey();
    const jwt = await signJwt(pair.privateKey, claims());
    const e = testEnv(jwk);
    const identity = await validateCaptureAccessJwt(jwt, config(jwk));
    const permit = await issueCaptureAccessPermit(e, identity);
    const res = await handleCaptureAccessVerify(
      new Request("https://api.example/v1/access/capture-policy/verify", {
        method: "POST",
        body: JSON.stringify({ permit }),
      }),
      e,
    );
    expect(res.status).toBe(200);
    expect((await res.json()) as { allowed: boolean }).toMatchObject({ allowed: true });
  });

  it("verify rejects a permit whose email was changed", async () => {
    const { pair, jwk } = await makeKey();
    const jwt = await signJwt(pair.privateKey, claims());
    const e = testEnv(jwk);
    const identity = await validateCaptureAccessJwt(jwt, config(jwk));
    const permit = await issueCaptureAccessPermit(e, identity);
    const [exp, , sig] = permit.split(".");
    const other = `${exp}.${b64urlText("other@example.com")}.${sig}`;
    await expect(validateCaptureAccessPermit(e, other)).rejects.toMatchObject({
      code: "bad_access_token",
    });
  });

  it("ignores the fixed JWKS outside the disposable capture-test team", async () => {
    const { jwk } = await makeKey();
    const e = {
      ...testEnv(jwk),
      CAPTURE_ACCESS_TEAM: "https://team.example",
    } as Env;
    expect(captureAccessConfig(e).keys).toBeUndefined();
  });
});
