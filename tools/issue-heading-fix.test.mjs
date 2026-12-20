// issue-heading-fix.mjs の単体試験（#11）。GitHub へは書かず、変換と呼び出し分岐だけを確かめる。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { describe, expect, test } from "vitest";

import { fixIssueHeadings, mergeFixedHeadings, run, runFromEnv } from "./issue-heading-fix.mjs";

describe("issue 見出しの自動修正", () => {
  test("### は ##、#### は ### へ戻す", () => {
    const body = "### 背景\n書いた\n\n#### 細かい条件\n- ある\n\n## もともと2段\nそのまま\n";
    expect(fixIssueHeadings(body)).toBe(
      "## 背景\n書いた\n\n### 細かい条件\n- ある\n\n## もともと2段\nそのまま\n",
    );
  });

  test("3桁までの字下げの見出しも戻す", () => {
    expect(fixIssueHeadings("  ### 背景\n書いた\n")).toBe("  ## 背景\n書いた\n");
  });

  test("変わらない本文はそのまま返す", () => {
    const body = "## 背景\n書いた\n";
    expect(fixIssueHeadings(body)).toBe(body);
    expect(fixIssueHeadings("")).toBe("");
  });

  test("fenced code の中の見出し例は書き換えない", () => {
    const body = "### 背景\n```md\n### 例\n#### 例の細部\n```\n### 完了条件\n";
    expect(fixIssueHeadings(body)).toBe(
      "## 背景\n```md\n### 例\n#### 例の細部\n```\n## 完了条件\n",
    );
  });

  test("フェンスの中の言語名付きフェンス例は閉じ印にしない", () => {
    const body = "### 背景\n````md\n```js\n### 例\n```\n### 例の外\n````\n### 完了条件\n";
    expect(fixIssueHeadings(body)).toBe(
      "## 背景\n````md\n```js\n### 例\n```\n### 例の外\n````\n## 完了条件\n",
    );
  });

  test("タブで字下げしたコード例は見出しにしない", () => {
    expect(fixIssueHeadings("\t### コード例\n### 背景\n")).toBe("\t### コード例\n## 背景\n");
  });

  test("字下げした閉じフェンスでコード例を終える", () => {
    const body = "### 背景\n```md\n### 例\n  ```\n### 完了条件\n";
    expect(fixIssueHeadings(body)).toBe("## 背景\n```md\n### 例\n  ```\n## 完了条件\n");
  });

  test("CRLF の本文でもfenced codeの中の見出し例は書き換えない", () => {
    const body = "### 背景\r\n```md\r\n### 例\r\n```\r\n### 完了条件\r\n";
    expect(fixIssueHeadings(body)).toBe("## 背景\r\n```md\r\n### 例\r\n```\r\n## 完了条件\r\n");
  });

  test("箇条書きに字下げしたfenced codeの中の見出し例は書き換えない", () => {
    const body = "- 例\n    ```md\n  ### 例\n  ```\n### 完了条件\n";
    expect(fixIssueHeadings(body)).toBe("- 例\n    ```md\n  ### 例\n  ```\n## 完了条件\n");
  });

  test("深く字下げした閉じ印らしい行はコード例を終えない", () => {
    const body = "### 背景\n```md\n    ```\n### 例\n```\n### 完了条件\n";
    expect(fixIssueHeadings(body)).toBe("## 背景\n```md\n    ```\n### 例\n```\n## 完了条件\n");
  });

  test("利用者が足した見出しは段を変えない", () => {
    const base = "### 背景\n書いた\n";
    const current = "### 背景\n書いた\n\n#### 利用者が足した見出し\n追記\n";
    expect(mergeFixedHeadings(base, current)).toBe(
      "## 背景\n書いた\n\n#### 利用者が足した見出し\n追記\n",
    );
  });

  test("追記があってもfenced codeの中の見出し例は書き換えない", () => {
    const base = "### 背景\n```md\n### 例\n```\n";
    const current = "### 背景\n```md\n### 例\n```\n\n追記\n";
    expect(mergeFixedHeadings(base, current)).toBe("## 背景\n```md\n### 例\n```\n\n追記\n");
  });

  test("利用者が書き換えた見出しは段を変えない", () => {
    const base = "### 背景\n書いた\n";
    const current = "### 背景（利用者が編集）\n書いた\n";
    expect(mergeFixedHeadings(base, current)).toBe(current);
  });

  test("変更がある時だけ issue 本文を更新する", async () => {
    const calls = [];
    const api = {
      request: async (method, path, body) => {
        calls.push({ method, path, body });
        if (method === "GET") return { body: "### 背景\n書いた\n\n追記した再現手順\n" };
        return null;
      },
    };
    const core = { info: () => {} };
    const context = {
      repo: { owner: "kouiso", repo: "r2-gallery" },
      payload: { issue: { number: 11, body: "### 背景\n書いた\n" } },
    };
    await expect(run({ api, core, context })).resolves.toEqual({ changed: true });
    expect(calls).toEqual([
      { method: "GET", path: "/repos/kouiso/r2-gallery/issues/11", body: undefined },
      {
        method: "PATCH",
        path: "/repos/kouiso/r2-gallery/issues/11",
        body: { body: "## 背景\n書いた\n\n追記した再現手順\n" },
      },
    ]);
  });

  test("runFromEnv はイベントを読み、トークン付きで REST を呼ぶ", async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "issue-heading-fix-"));
    const eventPath = path.join(dir, "event.json");
    fs.writeFileSync(
      eventPath,
      JSON.stringify({ issue: { number: 11, body: "### 背景\n書いた\n" } }),
    );
    const calls = [];
    const fetchImpl = async (url, options) => {
      calls.push({ url, options });
      const body = options.method === "GET" ? { body: "### 背景\n書いた\n" } : {};
      return {
        ok: true,
        status: 200,
        json: async () => body,
      };
    };
    const result = await runFromEnv({
      env: {
        GITHUB_EVENT_PATH: eventPath,
        GITHUB_REPOSITORY: "kouiso/r2-gallery",
        GITHUB_TOKEN: "token",
      },
      fetchImpl,
      core: { info: () => {} },
    });
    expect(result).toEqual({ changed: true });
    expect(calls[0].url).toBe("https://api.github.com/repos/kouiso/r2-gallery/issues/11");
    expect(calls[0].options.headers.authorization).toBe("Bearer token");
    expect(calls[1].options.method).toBe("PATCH");
    expect(JSON.parse(calls[1].options.body)).toEqual({ body: "## 背景\n書いた\n" });
  });
});
