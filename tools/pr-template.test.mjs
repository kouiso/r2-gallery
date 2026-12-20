// PR テンプレートの見出しが、書き方チェックと利用者の決まりの両方に合うことを確かめる（#11）。
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const template = readFileSync(
  new URL("../.github/pull_request_template.md", import.meta.url),
  "utf8",
);

describe("pull request template", () => {
  it("keeps the required headings in order", () => {
    const headings = [...template.matchAll(/^## (.+)$/gm)].map((match) => match[1]);
    expect(headings).toEqual([
      "概要",
      "変更内容",
      "関連Issue",
      "スクリーンショット",
      "チェックリスト",
    ]);
  });

  it("keeps the local fast check in the checklist", () => {
    expect(template).toContain("node .github/ci/run.mjs fast");
    expect(template).toContain("公開できない情報");
  });
});
