/**
 * PC ツールから Worker へ送る通信だけを置く。duplicate-scan は画像処理を使わないので、
 * 通信のために similar-signatures.mjs を読むと、最小対応版の Node が読めない .ts と sharp まで
 * 必要になってしまうため切り離す。
 */

export class TooLargeError extends Error {}
export class ApiError extends Error {
  constructor(status, code, path) {
    super(`HTTP ${status} ${code ?? ""} ${path}`.replace(/\s+/g, " ").trim());
    this.status = status;
    this.code = code;
  }
}

/**
 * Worker との通信。トークンは endpoint への要求にだけ付け、署名付き URL には付けない。
 * 失敗の文言には経路だけを入れ、ホスト名・クエリ（署名）は入れない。
 */
export function makeApi({ endpoint, token, fetchImpl = fetch }) {
  const base = endpoint.replace(/\/+$/, "");
  const stats = { bytes: 0 };
  const pathOf = (u) => {
    try {
      return new URL(u, base).pathname;
    } catch {
      return "(url)";
    }
  };
  async function send(url, init, authed) {
    for (let attempt = 0; ; attempt++) {
      let res;
      try {
        res = await fetchImpl(url, {
          ...init,
          headers: authed
            ? {
                authorization: `Bearer ${token}`,
                "content-type": "application/json",
                ...init.headers,
              }
            : { ...init.headers },
        });
      } catch (e) {
        // fetch の例外は接続先の住所を含み得るので、経路と種類だけに言い換える
        if (attempt < 3) {
          await sleep(1000 * (attempt + 1));
          continue;
        }
        const code = e?.cause?.code ?? e?.name ?? "error";
        throw new Error(`network ${code} ${authed ? pathOf(url) : "(signed url)"}`);
      }
      if (res.ok) return res;
      // 一覧の途中で Worker が 503 を返すことがあるので、少し待って取り直す
      if ((res.status === 503 || res.status === 429) && attempt < 4) {
        await res.body?.cancel();
        await sleep(1500 * (attempt + 1));
        continue;
      }
      let code = null;
      try {
        code = (await res.json())?.error ?? null;
      } catch {
        code = null;
      }
      throw new ApiError(res.status, code, authed ? pathOf(url) : "(signed url)");
    }
  }
  return {
    stats,
    async get(path) {
      return (await send(base + path, { method: "GET" }, true)).json();
    },
    async post(path, body) {
      return (await send(base + path, { method: "POST", body: JSON.stringify(body) }, true)).json();
    },
    /** 署名付き URL を読む。max を超える物は読み切らずに TooLargeError にする */
    async bytes(url, { max, range } = {}) {
      const res = await send(url, { method: "GET", headers: range ? { range } : {} }, false);
      const len = Number(res.headers.get("content-length"));
      if (max && Number.isFinite(len) && len > max) {
        await res.body?.cancel();
        throw new TooLargeError(`${len}`);
      }
      const buf = Buffer.from(await res.arrayBuffer());
      stats.bytes += buf.length;
      if (max && buf.length > max) throw new TooLargeError(`${buf.length}`);
      return buf;
    },
  };
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
