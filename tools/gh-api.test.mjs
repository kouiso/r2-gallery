// gh-api.mjs の単体試験。実際の GitHub へは出さず、URL・ヘッダ・ページ送りだけを確かめる。
import { describe, expect, it } from "vitest";
import { gh, ghPaged } from "./gh-api.mjs";

function responseJson(data, { status = 200, link = null } = {}) {
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: new Headers(link ? { link } : {}),
    text: async () => JSON.stringify(data),
  };
}

describe("gh", () => {
  it("sends the token without putting it in errors", async () => {
    const calls = [];
    const data = await gh(
      "POST",
      "/repos/x/y/labels",
      { name: "ci" },
      {
        env: { GITHUB_TOKEN: "secret-token", GITHUB_API_URL: "https://api.example" },
        fetchImpl: async (url, init) => {
          calls.push([url, init]);
          return responseJson({ ok: true });
        },
      },
    );
    expect(data).toEqual({ ok: true });
    expect(calls[0][0]).toBe("https://api.example/repos/x/y/labels");
    expect(calls[0][1].headers.authorization).toBe("Bearer secret-token");
    expect(calls[0][1].body).toBe('{"name":"ci"}');
  });

  it("keeps the status on API failures", async () => {
    await expect(
      gh("GET", "/repos/x/y", undefined, {
        env: {},
        fetchImpl: async () => responseJson({ message: "missing" }, { status: 404 }),
      }),
    ).rejects.toMatchObject({ status: 404, body: { message: "missing" } });
  });
});

describe("ghPaged", () => {
  it("follows Link headers to the last page", async () => {
    const urls = [];
    const items = await ghPaged("/repos/x/y/labels?per_page=100", {
      env: { GITHUB_API_URL: "https://api.example" },
      fetchImpl: async (url) => {
        urls.push(url);
        if (urls.length === 1) {
          return responseJson([{ name: "a" }], {
            link: '<https://api.example/repos/x/y/labels?per_page=100&page=2>; rel="next"',
          });
        }
        return responseJson([{ name: "b" }]);
      },
    });
    expect(items).toEqual([{ name: "a" }, { name: "b" }]);
    expect(urls).toEqual([
      "https://api.example/repos/x/y/labels?per_page=100",
      "https://api.example/repos/x/y/labels?per_page=100&page=2",
    ]);
  });
});
