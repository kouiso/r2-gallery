// text-checks のテスト（#11）。判定の本体は brain #110 の写し（Python）で、ここでは
// ①写しが元のコミットから一字もずれていないこと、②写しが本体と同じ結果を返すこと（本体の examples）、
// ③呼び出し側（text-checks-caller.cjs）が規則名だけを返し、当たった文字や追加の語を出さないことを確かめる。
// 秘密の形の例は、検査ツールに本物と間違われないよう文字をつないで作る（どれも作り物）。
import { createHash } from "node:crypto";
import { mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";

const require = createRequire(import.meta.url);
const caller = require("../.github/scripts/text-checks-caller.cjs");
const config = require("../.github/text-checks.config.json");
const source = require("../.github/text-checks.source.json");

const ROOT = path.resolve(import.meta.dirname, "..");
const EXAMPLES = path.join(caller.CHECKS_DIR, "examples");
const example = (name) => readFileSync(path.join(EXAMPLES, name), "utf8");
const join = (...parts) => parts.join("");

function listFiles(dir) {
  return readdirSync(dir).flatMap((name) => {
    const full = path.join(dir, name);
    return statSync(full).isDirectory() ? listFiles(full) : [full];
  });
}

const tmpDirs = [];
afterEach(() => {
  while (tmpDirs.length) rmSync(tmpDirs.pop(), { recursive: true, force: true });
});
const makeTmpDir = () => {
  const dir = mkdtempSync(path.join(tmpdir(), "text-checks-"));
  tmpDirs.push(dir);
  return dir;
};

describe("vendored copy drift check", () => {
  it("records the source repo and pinned commit", () => {
    expect(source.status).toBe("vendored");
    expect(source.repo).toBe("kouiso/brain");
    expect(source.issue).toBe(110);
    expect(source.commit).toMatch(/^[0-9a-f]{40}$/);
  });

  for (const f of source.files) {
    it(`${f.path} matches the recorded sha256`, () => {
      const actual = createHash("sha256")
        .update(readFileSync(path.join(ROOT, f.path)))
        .digest("hex");
      expect(actual).toBe(f.sha256);
    });
  }

  it("has no unlisted files in the vendored directory", () => {
    const listed = source.files.map((f) => f.path).sort();
    const present = listFiles(caller.CHECKS_DIR)
      .map((p) => path.relative(ROOT, p))
      .filter((p) => !p.includes("__pycache__"))
      .sort();
    expect(present).toEqual(listed);
  });
});

const CORE = { configFile: null };

describe("upstream examples (no repo config)", () => {
  it("accepts issue_ok and rejects issue_ng with the upstream messages", () => {
    expect(caller.runFormatCheck(example("issue_ok.md"), "issue", CORE)).toEqual({
      ok: true,
      problems: [],
    });
    expect(caller.runFormatCheck(example("issue_ng.md"), "issue", CORE)).toEqual({
      ok: false,
      problems: [
        "「今どこまで」が未記入です",
        "「次にやること」が未記入です",
        "見出し「誰の判断待ち」がありません",
      ],
    });
  });

  it("accepts pr_ok and rejects pr_ng with the upstream messages", () => {
    expect(caller.runFormatCheck(example("pr_ok.md"), "pr", CORE)).toEqual({
      ok: true,
      problems: [],
    });
    expect(caller.runFormatCheck(example("pr_ng.md"), "pr", CORE)).toEqual({
      ok: false,
      problems: [
        "見出し「変更内容」がありません",
        "「関連Issue」に #番号 か issue の URL がありません",
      ],
    });
  });

  it("accepts public_ok (commit ids are notices only)", () => {
    const r = caller.runPublicCheck(example("public_ok.md"));
    expect(r.ok).toBe(true);
    expect(r.hits).toEqual([]);
  });

  it("turns green after the body is fixed", () => {
    const fixed = example("issue_ng.md")
      .replace("### 今どこまで\n-", "### 今どこまで\n- 作った")
      .replace("<!-- ここに書く -->", "- 呼ぶ側を作る\n\n## 誰の判断待ち\n- 副長");
    expect(caller.runFormatCheck(fixed, "issue", CORE).ok).toBe(true);
  });
});

describe("headings config for this repo", () => {
  it("accepts the org feature form headings with config, fails without", () => {
    // 組織の新規開発フォームの見出し: なぜ欲しいか → 背景、どうなったら終わりか → 完了条件
    const pbi =
      "### なぜ欲しいか（必須）\n探す手間を減らす。\n\n### どうなったら終わりか（必須）\n- 一覧に出る\n";
    expect(caller.runFormatCheck(pbi, "issue", CORE).ok).toBe(false);
    expect(caller.runFormatCheck(pbi, "issue")).toEqual({ ok: true, problems: [] });
  });

  it("accepts the org bug form headings (なぜ直したいか / 何が起きたか)", () => {
    const bug =
      "### なぜ直したいか（必須）\n落ちる。\n\n### 何が起きたか（必須）\n- 開くと落ちる\n\n### どうなったら終わりか（必須）\n- 開ける\n";
    expect(caller.runFormatCheck(bug, "issue")).toEqual({ ok: true, problems: [] });
  });

  // 組織フォームの見出し（kouiso/.github 54c0dbbd 以降）。必須欄が埋まれば緑、完了条件が空なら赤。
  const CURRENT_FORMS = {
    feature: ["なぜやるのか", "完成の定義"],
    bug: ["なぜ直したいか", "完成の定義"],
    todo: ["依頼内容", "完了の定義"],
  };
  for (const [form, [why, done]] of Object.entries(CURRENT_FORMS)) {
    it(`accepts the current org ${form} form headings (${why} / ${done})`, () => {
      const body = `### ${why}（必須）\n理由を書いた。\n\n### ${done}（必須）\n- 終わりの形を書いた\n`;
      expect(caller.runFormatCheck(body, "issue")).toEqual({ ok: true, problems: [] });
    });

    it(`rejects the current org ${form} form when ${done} is empty`, () => {
      const body = `### ${why}（必須）\n理由を書いた。\n\n### ${done}（必須）\n\n`;
      const r = caller.runFormatCheck(body, "issue");
      expect(r.ok).toBe(false);
      expect(r.problems.length).toBeGreaterThan(0);
    });
  }

  it("accepts hand-written issue headings used in this repo (再現 / 完了条件)", () => {
    // #219 の形: 再現・原因・対処・完了条件
    const issue =
      "## 再現\n- ピッカーから Google フォトを開けない\n\n## 対処\n- GET_CONTENT に戻す\n\n## 完了条件\n- [ ] 写真を追加できる\n";
    expect(caller.runFormatCheck(issue, "issue")).toEqual({ ok: true, problems: [] });
  });

  it("accepts hand-written issue headings (目的 / 受け入れ条件)", () => {
    const issue = "## 目的\n速くする。\n\n## 受け入れ条件\n- スクロールが引っかからない\n";
    expect(caller.runFormatCheck(issue, "issue")).toEqual({ ok: true, problems: [] });
  });

  it("accepts the org default PR template (関連 Issue / 概要・背景・妥協点 / やったこと)", () => {
    const pr =
      "## 関連 Issue\n\n- Closes #11\n\n## 概要・背景・妥協点\n\ntext-checks を移植した。\n\n## やったこと\n\n- workflow と写しを足した\n\n## やっていないこと\n\n- なし\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("rejects a PR without a summary section (対象 issue / 変更内容 / 検証 only)", () => {
    // #218 系の形: 概要にあたる欄が無いので 概要 不足で赤
    const pr =
      "## 対象 issue\n\nCloses #182\n\n## 変更内容\n\n- テストを足した\n\n## 検証\n\n- pnpm test\n";
    const r = caller.runFormatCheck(pr, "pr");
    expect(r.ok).toBe(false);
    expect(r.problems).toContain("見出し「概要」がありません");
  });

  it("rejects a related-issue heading with no issue number", () => {
    const pr =
      "## 関連 Issue\n\n- Closes #\n- Refs:\n\n## 概要・背景・妥協点\n\nx\n\n## やったこと\n\n- y\n";
    const r = caller.runFormatCheck(pr, "pr");
    expect(r.ok).toBe(false);
    expect(r.problems).toContain("「関連Issue」に #番号 か issue の URL がありません");
  });

  it("does not count the CodeRabbit summary as a summary section", () => {
    const pr =
      "## Summary by CodeRabbit\n\n自動生成の要約。\n\n## 変更内容\n\n- x\n\n## 関連 Issue\n\nCloses #1\n";
    const r = caller.runFormatCheck(pr, "pr");
    expect(r.ok).toBe(false);
    expect(r.problems).toContain("見出し「概要」がありません");
  });
});

describe("upstream format checker regressions", () => {
  it("does not lose required issue headings behind a leading title", () => {
    const issue =
      "# 題\n\n## 背景\n理由を書いた。\n\n## 今どこまで\n調べた。\n\n## 次にやること\n直す。\n\n## 誰の判断待ち\nなし。\n\n## 完了条件\n- 終わりの形を書いた\n";
    expect(caller.runFormatCheck(issue, "issue", CORE)).toEqual({ ok: true, problems: [] });
  });

  it("prefers an exact heading over a lookalike heading that merely contains its name", () => {
    const pr =
      "## 概要\n\n直した。\n\n## 変更内容以外のメモ\n\n## 変更内容\n\n- 写しを取り直した\n\n## 関連 Issue\n\nCloses #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not count headings inside a fenced code example", () => {
    const pr =
      "## 概要\n\n直した。\n\n```md\n## 変更内容\n- 例の中の見出し\n```\n\n## 関連 Issue\n\nCloses #247\n";
    const r = caller.runFormatCheck(pr, "pr");
    expect(r.ok).toBe(false);
    expect(r.problems).toContain("見出し「変更内容」がありません");
  });

  it("does not count headings or issue references inside HTML comments", () => {
    const pr =
      "## 概要\n\n直した。\n\n<!--\n## 変更内容\n- コメントの中の見出し\n-->\n\n## 関連 Issue\n\n<!-- Closes #247 -->\n";
    const r = caller.runFormatCheck(pr, "pr");
    expect(r.ok).toBe(false);
    expect(r.problems).toContain("見出し「変更内容」がありません");
    expect(r.problems).toContain("「関連Issue」が未記入です");
  });

  it("does not let an empty exact alias hide a filled partial summary heading", () => {
    const pr =
      "## 背景\nなし\n\n## 概要（必須）\n書いた\n\n## 変更内容\n直した\n\n## 関連 Issue\nCloses #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not treat a comment marker inside a list-indented fenced example as a real comment", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- 例\n    ```md\n    code\n\n    <!--\n    ```\n    直した\n## 関連 Issue\nCloses #247\n-->\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("ends an unclosed list-indented fence when the list ends", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- 例\n    ```md\n    閉じない例\n## 関連 Issue\nCloses #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not count an issue reference inside a tab-indented list fence", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- 例\n   \t```md\n\t## 関連 Issue\n\tRefs #247\n\t```\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("does not treat a bullet inside a previous fence as the parent of the next fence", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- 例\n    ```md\n    - inner\n    ```\n    ```md\n   ## 関連 Issue\n   Refs #247\n   ```\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("does not treat a tab-indented top-level example as a heading", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n\t```md\n\t## 関連 Issue\n\tRefs #247\n\t```\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("ends a shallow list fence at an unindented line", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- 例\n  ```md\n  inside\ncode\n  ## 関連 Issue\n  Refs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("ends the list at a thematic break before an indented code example", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- 例\n---\n    ```md\n   ## 関連 Issue\n   Refs #247\n   ```\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not mistake inline backtick code for an unclosed fence", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n```inline```\n- 例\n    ```md\n   ## 関連 Issue\n   Refs #247\n    ```\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("does not treat a bullet inside an HTML comment as a list parent", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n<!--\n- inner\n-->\n    ```md\n  <!--\n    ```\n## 関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("treats a tab-indented heading inside a list as visible", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n- 例\n\t## 関連 Issue\n\tRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not count a fence that starts on the list marker line", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n直した\n\n- ```md\n  ## 関連 Issue\n  Refs #247\n  ```\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("keeps a real reference after a list-indented fence", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n直した\n\n- item\n  ## 関連 Issue\n    ```md\n    例\n    ```\n    Refs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not count headings or references inside indented code", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n直した\n\n    - 例\n    ## 関連 Issue\n    Refs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("ends the list at an outside HTML comment before indented code", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n直した\n\n- item\n<!--\n-->\n    ## 関連 Issue\n    Refs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("keeps a lazy wrapped issue reference inside a list", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- item\n  ## 関連 Issue\n  段落の始まり\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not turn indented-code backticks into a fence after dedenting a list section", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- item\n  ## 関連 Issue\n      ```md\n      code\n    Refs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not open a fence inside a list HTML comment", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n直した\n- <!--\n  ```md\n  -->\n  ## 関連 Issue\n  Refs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not open a fence from indented code on the list marker line", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n-     ```md\n  ## 関連 Issue\n  Refs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not count an issue reference inside a list HTML comment", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n直した\n- ## 関連 Issue\n- <!--\n  Refs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("keeps an indented lazy wrapped issue reference", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n直した\n## 関連 Issue\n段落の始まり\n    Refs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("counts a list subheading body as parent section content", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n- ## API\n  変えた\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not count a reference outside the list item's related issue section", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n直した\n- ## 関連 Issue\n> Refs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("counts indented code on a list marker line as section content", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n    - ## 動作確認\n    変えた\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not make text after an inline comment into a heading", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n直した\n- <!-- note --> ## 関連 Issue\n  Refs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「関連Issue」がありません");
  });

  it("keeps an issue reference after an inline comment", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n直した\n## 関連 Issue\nRefs <!-- 確認済み -->#247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not count consecutive comments as section content", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n直した\n## 関連 Issue\n<!-- a --><!-- b -->\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("「関連Issue」が未記入です");
  });

  it("does not continue an empty blockquote into indented code", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n直した\n## 関連 Issue\n>\n    Refs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems.join("\n")).toContain("関連Issue");
  });

  it("does not nest ordered-list siblings when the marker gains a digit", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n9. ## API\n   変えた\n10. ## 関連 Issue\n    Refs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not turn text after a multiline comment close into a heading", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n## 関連 Issue\n<!-- メモ\nとじる --> ## 補足\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not treat a heading inside a multiline comment as a heading", () => {
    const pr = "## 概要\n書いた\n## 変更内容\n直した\n<!--\n## 関連 Issue\n-->\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「関連Issue」がありません");
  });

  it("does not shift lines when a comment contains a Unicode line separator", () => {
    const pr =
      "<!--\u2028 メモ -->\n## 概要\n書いた\n## 変更内容\n直した\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not treat a heading marker closed inside a multiline comment as a heading", () => {
    const pr = "## 概要\n書いた\n## 変更内容\n直した\n<!--\n## 関連 Issue --> tail\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「関連Issue」がありません");
  });

  it("does not swallow a heading that interrupts a paragraph comment", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\nfoo <!--\n## 関連 Issue --> tail\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not fill the related issue from a comment example inside details", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<details>\nfoo <!--\n## 関連 Issue\nRefs #247\n-->\n</details>\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「関連Issue」がありません");
  });

  it("does not fill the related issue from a heading inside details", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<details>\n## 関連 Issue\nRefs #247\n</details>\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「関連Issue」がありません");
  });

  it("keeps a heading after closed details visible", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<details>\n例\n</details>\n\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not hide a following heading behind a details tag in inline code", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n` <details> ` 例\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not hide a following heading behind a details tag in an HTML comment", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<!-- <details> -->\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("counts text before details on the same line as visible content", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n## 関連 Issue\nRefs #247 <details>\n例\n</details>\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not fill a required section with a nested empty checkbox", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n- [ ] TODO\n    - [ ]\n## 関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("「変更内容」が未記入です");
  });

  it("does not hide a following heading behind a fake nested details tag in inline code", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\nfoo <details>\n` <details> `\n</details>\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("counts an indented N/A output example as visible content", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n    N/A  N/A\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("preserves line numbers for a multiline details tag", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<details\nopen>\n例\n</details>\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not let a summary backtick in an HTML block swallow the details close", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<details>\n<summary>`例</summary>\n</details>\n後続 `code`\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not treat details in an angle link destination as a fold", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n[x](<details>)\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not treat details in an HTML attribute as a fold", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<div data-x=\"<details>\">\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("lets a top-level heading end a list HTML block", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n- item\n  <div>\n  x\n## 関連 Issue\n` <details> `\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not swallow a following heading behind unclosed tag-like text", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\ncat <input\n## 関連 Issue\nRefs #247\n<!-- > -->\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("keeps an issue reference boundary across a br tag", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n## 関連 Issue\nRefs #247<br>対応済み\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("counts an HTML anchor href as an issue reference", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n## 関連 Issue\n<a href=\"https://github.com/kouiso/r2-gallery/issues/247\">link</a>\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not fill the related issue from an HTML anchor inside details", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<details>\n## 関連 Issue\n<a href=\"https://github.com/kouiso/r2-gallery/issues/247\">link</a>\n</details>\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「関連Issue」がありません");
  });

  it("hides an inner example behind details attributes containing angle brackets", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<details data-x=\"</>\">\n## 関連 Issue\nRefs #247\n</details>\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「関連Issue」がありません");
  });

  it("counts checkbox-shaped indented code as visible content", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n    [x]\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not let a pre backtick inside details swallow the details close", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n<details>\n\n<pre>\n`log\n</pre>\n</details>\n後 `code`\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not treat a Unicode line separator after a heading marker as whitespace", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n直した\n##\u2028関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「関連Issue」がありません");
  });

  it("keeps repeated empty markers separated by Unicode whitespace empty", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\nなし\u2028未記入\n## 関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("「変更内容」が未記入です");
  });

  it("keeps an empty marker after a multiline comment close empty", () => {
    const pr =
      "## 概要\n書いた\n## 変更内容\n<!--\n## fake --> なし\n## 関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("「変更内容」が未記入です");
  });

  it("preserves a valid heading when a comment follows the heading marker space", () => {
    const pr = "## 概要\n書いた\n## 変更内容\n直した\n## <!-- メモ --> 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not create a heading by removing a comment after a heading marker", () => {
    const pr = "##<!-- メモ --> 概要\n書いた\n## 変更内容\n直した\n## 関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("見出し「概要」がありません");
  });

  it("does not nest a following heading in the same ordered item when the marker gains a digit", () => {
    for (const [marker, pad] of [
      ["9.", "   "],
      ["10.", "    "],
    ]) {
      const pr = `## 概要\n書いた\n${marker} ## 変更内容\n${pad}## 関連 Issue\n${pad}Refs #247\n`;
      const result = caller.runFormatCheck(pr, "pr");
      expect(result.ok).toBe(false);
      expect(result.problems).toContain("「変更内容」が未記入です");
    }
  });

  it("does not nest a following heading in an ordered item with wide padding", () => {
    const pr = "## 概要\n書いた\n10.    ## 変更内容\n       ## 関連 Issue\n       Refs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("「変更内容」が未記入です");
  });

  it("does not keep a hidden comment visible after an escaped backtick", () => {
    const pr = "## 概要\n\\` escaped\n## 変更内容\n<!-- `例` -->\n## 関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("「変更内容」が未記入です");
  });

  it("does not let an unclosed backtick cross a heading", () => {
    const pr = "## 概要\n` code\n## 変更内容\n<!-- `例` -->\n## 関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("「変更内容」が未記入です");
  });

  it("counts an indented HTML comment example as visible content", () => {
    const pr =
      "## 概要\n書いた\n\n## 変更内容\n- [ ]\n  ### 例\n      <!-- 例 -->\n## 関連 Issue\nRefs #247\n";
    expect(caller.runFormatCheck(pr, "pr")).toEqual({ ok: true, problems: [] });
  });

  it("does not fill a required section with only a nested subheading", () => {
    const pr = "## 概要\n書いた\n\n## 変更内容\n- \n    - ## API\n## 関連 Issue\nRefs #247\n";
    const result = caller.runFormatCheck(pr, "pr");
    expect(result.ok).toBe(false);
    expect(result.problems).toContain("「変更内容」が未記入です");
  });

  it("detects an email address followed immediately by dashes", () => {
    const r = caller.runPublicCheck("連絡先は user@example.com----");
    expect(r.ok).toBe(false);
    expect(r.hits).toContainEqual({ rule: "メールアドレス", line: 1, count: 1 });
  });
});

describe("skip rules", () => {
  const skip = (target) => caller.shouldSkipFormat(target, config);

  it("skips only the listed bots (dependabot, renovate, github-actions)", () => {
    expect(skip({ kind: "issue", author: "github-actions[bot]" })).toBe(true);
    expect(skip({ kind: "pull_request", author: "dependabot[bot]" })).toBe(true);
    expect(skip({ kind: "pull_request", author: "renovate[bot]" })).toBe(true);
  });

  it("checks PRs by the Devin bots (#11 owner decision 2026-12-01)", () => {
    expect(skip({ kind: "pull_request", author: "devin-ai-integration[bot]" })).toBe(false);
    expect(skip({ kind: "pull_request", author: "kouiso-devin-automation[bot]" })).toBe(false);
    expect(caller.isBotActor("devin-ai-integration[bot]", config)).toBe(false);
    expect(config.skipActors).toEqual(["github-actions[bot]", "dependabot[bot]", "renovate[bot]"]);
  });

  it("does not treat a deleted user (null author) as a bot", () => {
    expect(caller.isBotActor(null, config)).toBe(false);
    expect(skip({ kind: "issue", author: null })).toBe(false);
  });

  it("skips draft PRs but not ready PRs", () => {
    expect(skip({ kind: "pull_request", author: "someone", draft: true })).toBe(true);
    expect(skip({ kind: "pull_request", author: "someone", draft: false })).toBe(false);
  });

  it("skips issues with an alert label but not with an ordinary label", () => {
    expect(skip({ kind: "issue", author: "someone", labels: ["ci-failure"] })).toBe(true);
    expect(skip({ kind: "issue", author: "someone", labels: ["bug"] })).toBe(false);
  });

  it("skips [SBI] titles only (SBI form body is empty by org rule)", () => {
    expect(skip({ kind: "issue", author: "someone", title: "[SBI] ロゴの案を決める" })).toBe(true);
    expect(skip({ kind: "issue", author: "someone", title: "[PBI][bug] 落ちる" })).toBe(false);
  });

  it("does not skip the devin label (human PBIs carry it too)", () => {
    expect(skip({ kind: "issue", author: "someone", labels: ["devin"] })).toBe(false);
  });
});

describe("marker comment upsert", () => {
  const marker = `${config.marker}:format`;
  const botComment = (body, id = 1) => ({ id, body, user: { login: caller.BOT_LOGIN } });
  const stranger = (body, id = 2) => ({ id, body, user: { login: "someone" } });
  const makeClient = () => {
    const calls = [];
    return {
      calls,
      rest: {
        issues: {
          updateComment: async (a) => calls.push(["update", a]),
          createComment: async (a) => calls.push(["create", a]),
        },
      },
    };
  };
  const run = (existing, text, ok) => {
    const github = makeClient();
    return caller
      .upsertComment({ github, owner: "o", repo: "r", number: 5, existing, marker, text, ok })
      .then((result) => ({ result, calls: github.calls }));
  };

  it("creates a comment when none exists and the check failed", async () => {
    const { result, calls } = await run([], `${marker}\nNG`, false);
    expect(result).toBe("created");
    expect(calls).toEqual([
      ["create", { owner: "o", repo: "r", issue_number: 5, body: `${marker}\nNG` }],
    ]);
  });

  it("creates nothing when none exists and the check passed", async () => {
    expect(await run([], `${marker}\nOK`, true)).toEqual({ result: "none", calls: [] });
  });

  it("updates the bot comment when the text changed", async () => {
    const { result, calls } = await run([botComment(`${marker}\nNG`, 7)], `${marker}\nOK`, true);
    expect(result).toBe("updated");
    expect(calls).toEqual([
      ["update", { owner: "o", repo: "r", comment_id: 7, body: `${marker}\nOK` }],
    ]);
  });

  it("does not update when the text is identical", async () => {
    expect(await run([botComment(`${marker}\nNG`)], `${marker}\nNG`, false)).toEqual({
      result: "none",
      calls: [],
    });
  });

  it("rewrites an old failure comment as skipped when the target becomes out of scope", async () => {
    const text = caller.skippedFormatText(config);
    const { result, calls } = await run([botComment(`${marker}\nNG`, 9)], text, true);
    expect(result).toBe("updated");
    expect(calls[0][1].body).toBe(text);
    expect(text.startsWith(`${marker}\n`)).toBe(true);
  });

  it("ignores a third-party comment that copies the marker", async () => {
    const { result, calls } = await run([stranger(`${marker}\nfake`)], `${marker}\nNG`, false);
    expect(result).toBe("created");
    expect(calls.map((c) => c[0])).toEqual(["create"]);
  });

  it("does not match a marker that only shares a prefix", () => {
    expect(caller.findMarkerComment([botComment(`${marker}-other\nx`)], marker)).toBeUndefined();
  });
});

describe("error paths and grouping", () => {
  it("groups several lines of one rule into one row with the summed count", () => {
    const g = caller.groupHits([
      { rule: "A", line: 1, count: 1 },
      { rule: "A", line: 3, count: 2 },
      { rule: "B", line: 2, count: 1 },
    ]);
    expect(g).toEqual([
      { rule: "A", count: 3, lines: [1, 3] },
      { rule: "B", count: 1, lines: [2] },
    ]);
  });

  it("throws when the format checker stops with an unexpected exit code (broken config)", () => {
    const dir = makeTmpDir();
    const bad = path.join(dir, "bad.json");
    writeFileSync(bad, "{ not json");
    expect(() => caller.runFormatCheck("本文", "pr", { configFile: bad })).toThrow(/終了コード/);
  });

  it("treats a null issue body like an empty body", () => {
    expect(caller.runPublicCheck(null).ok).toBe(true);
    expect(caller.runFormatCheck(null, "issue", CORE).ok).toBe(false);
  });
});

const FAKE = {
  "秘密の値(よくある鍵の形)": join("これを使う: ", "gh", "p_", "EXAMPLEONLY0000"),
  "DBの名前・接続先": join("接続先は ", "postgres", "://example/test"),
  メールアドレス: join("連絡先は someone", "@", "example.com"),
  金額: join("見積もりは 120,000", "円"),
};

describe("public text check", () => {
  for (const [rule, text] of Object.entries(FAKE)) {
    it(`flags a fabricated example by rule name: ${rule}`, () => {
      const r = caller.runPublicCheck(`ふつうの1行目\n${text}`);
      expect(r.ok).toBe(false);
      // 本体の規則は増えることがあるので、期待の規則が当たることだけ見る
      expect(r.hits.some((h) => h.rule === rule && h.line === 2 && h.count === 1)).toBe(true);
    });
  }

  it("reports only rule names and line numbers, never the matched text", () => {
    const text = FAKE.メールアドレス;
    const report = caller.formatReport("public", caller.runPublicCheck(text), config);
    expect(report.startsWith(`${config.marker}:public\n`)).toBe(true);
    expect(report).toMatch(/- メールアドレス: 1件、1行目/);
    expect(report.includes("example.com")).toBe(false);
  });

  it("treats an empty body as OK (upstream exit code 2)", () => {
    expect(caller.runPublicCheck("").ok).toBe(true);
    expect(caller.runPublicCheck("  \n").ok).toBe(true);
  });

  it("does not create an extra file when the secret is unset, and judges by the builtin rules", () => {
    const dir = makeTmpDir();
    expect(caller.writeExtraFile(undefined, dir)).toBe(null);
    expect(caller.writeExtraFile("  \n", dir)).toBe(null);
    expect(caller.runPublicCheck("サンプル商事さんの件", { extraFile: null }).ok).toBe(true);
  });

  it("flags an extra forbidden word by number only, never printing the word", () => {
    const dir = makeTmpDir();
    const file = caller.writeExtraFile("サンプル商事", dir);
    expect(statSync(file).mode & 0o777).toBe(0o600);
    const r = caller.runPublicCheck("サンプル商事さんの件", { extraFile: file });
    expect(r.hits).toEqual([{ rule: "追加の禁止語 1 番目", line: 1, count: 1 }]);
    const report = caller.formatReport("public", r, config, "public-body");
    expect(report.startsWith(`${config.marker}:public-body\n`)).toBe(true);
    expect(report.includes("サンプル商事")).toBe(false);
  });
});

describe("format report", () => {
  it("starts with the marker and lists the upstream problem messages", () => {
    const r = caller.runFormatCheck(example("pr_ng.md"), "pr");
    const report = caller.formatReport("format", r, config);
    expect(report.split("\n")[0]).toBe(`${config.marker}:format`);
    expect(report).toMatch(/- 見出し「変更内容」がありません/);
    expect(caller.formatReport("format", { ok: true, problems: [] }, config)).toBe(
      `${config.marker}:format\n書き方チェック: OK`,
    );
  });
});

describe("edited issues are checked only when a format marker comment exists (#11 decision 11)", () => {
  const run = (o) => caller.shouldRunFormat(o);

  it("skips an edited issue that was never flagged", () => {
    expect(run({ kind: "issue", action: "edited", hasFormatMarker: false })).toBe(false);
  });

  it("checks an edited issue once the marker comment exists", () => {
    expect(run({ kind: "issue", action: "edited", hasFormatMarker: true })).toBe(true);
  });

  it("checks every issue in full when it is opened or reopened", () => {
    expect(run({ kind: "issue", action: "opened", hasFormatMarker: false })).toBe(true);
    expect(run({ kind: "issue", action: "reopened", hasFormatMarker: false })).toBe(true);
  });

  it("keeps checking edited PRs (the org template applies to them)", () => {
    expect(run({ kind: "pull_request", action: "edited", hasFormatMarker: false })).toBe(true);
  });
});

describe("comments and reviews are checked too (#11 decision 12)", () => {
  const user = { login: "someone" };

  it("maps each event to its own marker key and body", () => {
    const issue = caller.describeEvent("issues", {
      action: "opened",
      issue: { number: 5, body: "b", user, title: "t", labels: [{ name: "bug" }] },
    });
    expect(issue).toMatchObject({
      kind: "issue",
      number: 5,
      key: "public-body",
      checksFormat: true,
      labels: ["bug"],
    });
    const pr = caller.describeEvent("pull_request_target", {
      action: "edited",
      pull_request: { number: 6, body: "b", user, draft: true },
    });
    expect(pr).toMatchObject({
      kind: "pull_request",
      number: 6,
      key: "public-body",
      checksFormat: true,
      draft: true,
    });
    const comment = caller.describeEvent("issue_comment", {
      action: "created",
      issue: { number: 7 },
      comment: { id: 101, body: "c", user },
    });
    expect(comment).toMatchObject({
      kind: "comment",
      number: 7,
      body: "c",
      key: "public-comment-101",
      checksFormat: false,
    });
    const review = caller.describeEvent("pull_request_review", {
      action: "submitted",
      pull_request: { number: 8 },
      review: { id: 202, body: "r", user },
    });
    expect(review).toMatchObject({
      kind: "review",
      number: 8,
      key: "public-review-202",
      checksFormat: false,
    });
    const reviewComment = caller.describeEvent("pull_request_review_comment", {
      action: "created",
      pull_request: { number: 8 },
      comment: { id: 303, body: "rc", user },
    });
    expect(reviewComment).toMatchObject({
      kind: "review_comment",
      key: "public-review-comment-303",
      checksFormat: false,
    });
  });

  it("gives different markers to different comments so a clean one never overwrites a hit", () => {
    const a = caller.describeEvent("issue_comment", {
      issue: { number: 1 },
      comment: { id: 1, body: "x", user },
    });
    const b = caller.describeEvent("issue_comment", {
      issue: { number: 1 },
      comment: { id: 2, body: "y", user },
    });
    expect(a.key).not.toBe(b.key);
  });

  it("accepts a review with a null body", () => {
    const t = caller.describeEvent("pull_request_review", {
      pull_request: { number: 8 },
      review: { id: 1, body: null, user },
    });
    expect(caller.runPublicCheck(t.body).ok).toBe(true);
  });

  it("throws for an unsupported event instead of silently passing", () => {
    expect(() => caller.describeEvent("push", {})).toThrow();
  });

  it("ignores comments written by this workflow so notices never loop", () => {
    const own = caller.describeEvent("issue_comment", {
      issue: { number: 1 },
      comment: { id: 1, body: "x", user: { login: "github-actions[bot]" } },
    });
    expect(caller.isOwnComment(own)).toBe(true);
    const marked = caller.describeEvent("issue_comment", {
      issue: { number: 1 },
      comment: { id: 2, body: `${config.marker}:format\nOK`, user },
    });
    // 目印は第三者も書けるので、本文が目印で始まっても検査を飛ばさない
    expect(caller.isOwnComment(marked)).toBe(false);
    const third = caller.describeEvent("issue_comment", {
      issue: { number: 1 },
      comment: { id: 3, body: "ok", user },
    });
    expect(caller.isOwnComment(third)).toBe(false);
    const body = caller.describeEvent("issues", {
      issue: { number: 1, body: "x", user: { login: "github-actions[bot]" } },
    });
    expect(caller.isOwnComment(body)).toBe(false);
  });
});

describe("owner rules from QN_PUBLIC_TEXT_RULES and words from QN_FORBIDDEN_WORDS (#11 decision 15)", () => {
  const rulesJson = JSON.stringify([
    { id: "customer", pattern: "サンプル商事", flags: "i" },
    { id: "weak", pattern: "weakpoint-[0-9]+" },
  ]);

  it("is 'none' and falls back to builtin rules when the secret is unset", () => {
    expect(caller.loadOwnerRules(undefined)).toEqual({ status: "none", rules: [] });
    expect(caller.loadOwnerRules("  \n")).toEqual({ status: "none", rules: [] });
    expect(
      caller.runPublicCheck("サンプル商事の件", { ownerRules: caller.loadOwnerRules("") }).ok,
    ).toBe(true);
  });

  it("flags an owner rule by id and line only, never the matched text or the pattern", () => {
    const owner = caller.loadOwnerRules(rulesJson);
    expect(owner.status).toBe("ok");
    const r = caller.runPublicCheck("1行目\nサンプル商事さんと weakpoint-42 と weakpoint-7", {
      ownerRules: owner,
    });
    expect(r.ok).toBe(false);
    expect(r.hits).toEqual([
      { rule: "持ち主の規則 customer", line: 2, count: 1 },
      { rule: "持ち主の規則 weak", line: 2, count: 2 },
    ]);
    const report = caller.formatReport("public", r, config, "public-comment-1");
    for (const leaked of ["サンプル商事", "weakpoint", "42"])
      expect(report.includes(leaked)).toBe(false);
  });

  it("honors the case flag and does not match when nothing hits", () => {
    const owner = caller.loadOwnerRules(rulesJson);
    expect(caller.runPublicCheck("さんぷる商事", { ownerRules: owner }).ok).toBe(true);
    expect(caller.runPublicCheck("Weakpoint-1", { ownerRules: owner }).ok).toBe(true);
  });

  it.each([
    ["broken JSON", "{not json"],
    ["not an array", '{"id":"a","pattern":"b"}'],
    ["rule without id", '[{"pattern":"x"}]'],
    ["rule without pattern", '[{"id":"a"}]'],
    ["invalid regex", '[{"id":"a","pattern":"("}]'],
    ["invalid flags", '[{"id":"a","pattern":"x","flags":"zz"}]'],
  ])("fails the check (red) when the rules are unreadable: %s", (_name, raw) => {
    const owner = caller.loadOwnerRules(raw);
    expect(owner.status).toBe("unreadable");
    const r = caller.runPublicCheck("ふつうの文", { ownerRules: owner });
    expect(r.ok).toBe(false);
    const report = caller.formatReport("public", r, config, "public-body");
    expect(report).toContain("- 持ち主の規則を読めません");
    expect(report).not.toMatch(/行目/);
  });

  it("also fails an empty body when the rules are unreadable", () => {
    expect(caller.runPublicCheck("", { ownerRules: caller.loadOwnerRules("{") }).ok).toBe(false);
    expect(caller.runPublicCheck("", { ownerRules: caller.loadOwnerRules(rulesJson) }).ok).toBe(
      true,
    );
  });

  it("does not hang or report empty matches for a rule that can match nothing", () => {
    const owner = caller.loadOwnerRules('[{"id":"empty","pattern":"x*"}]');
    expect(caller.runPublicCheck("abc", { ownerRules: owner }).ok).toBe(true);
  });

  it("reads QN_FORBIDDEN_WORDS split by newline or comma", () => {
    const dir = makeTmpDir();
    const file = caller.writeExtraFile("サンプル商事, 別の語\n\n", dir);
    expect(readFileSync(file, "utf8")).toBe("サンプル商事\n別の語\n");
    const r = caller.runPublicCheck("別の語です", { extraFile: file });
    expect(r.hits).toEqual([{ rule: "追加の禁止語 2 番目", line: 1, count: 1 }]);
    expect(caller.writeExtraFile(" , ,\n", dir)).toBe(null);
  });

  it("stops with an error instead of silently dropping a word that starts with #, at any position", () => {
    const dir = makeTmpDir();
    expect(() => caller.writeExtraFile("#秘密チャンネル", dir)).toThrow(/1 番目/);
    expect(() => caller.writeExtraFile("a\n#秘密チャンネル", dir)).toThrow(/2 番目/);
    expect(() => caller.writeExtraFile("サンプル商事,#秘密チャンネル", dir)).toThrow(/2 番目/);
    expect(() => caller.writeExtraFile("a\n # b", dir)).toThrow(/2 番目/);
  });

  it("does not put the word into the error message", () => {
    const dir = makeTmpDir();
    let message = null;
    try {
      caller.writeExtraFile("a,#秘密チャンネル", dir);
    } catch (e) {
      message = String(e.message);
    }
    expect(message).not.toBe(null);
    expect(message.includes("秘密チャンネル")).toBe(false);
  });

  it("keeps a # in the middle of a word (only a leading # is rejected)", () => {
    const dir = makeTmpDir();
    const file = caller.writeExtraFile("a#b", dir);
    expect(readFileSync(file, "utf8")).toBe("a#b\n");
  });
});

describe("email allow list", () => {
  it("does not flag noreply addresses but still flags a real address", () => {
    expect(caller.runPublicCheck("12345+user@users.noreply.github.com").ok).toBe(true);
    expect(caller.runPublicCheck("user@noreply.github.com").ok).toBe(true);
    expect(caller.runPublicCheck("user@noreply.github.com.evil.jp").ok).toBe(false);
    expect(caller.runPublicCheck("someone@company.co.jp").ok).toBe(false);
  });

  it("keeps line numbers when an allowed address is removed", () => {
    const r = caller.runPublicCheck("a@noreply.github.com\nx@company.co.jp");
    expect(r.hits.map((h) => h.line)).toEqual([2]);
  });
});

describe("noreply exception is limited to the email rule", () => {
  it("keeps extra forbidden words that look like a noreply local part", () => {
    const dir = mkdtempSync(path.join(tmpdir(), "tc-"));
    const file = caller.writeExtraFile("Acme", dir);
    const r = caller.runPublicCheck("Acme@noreply.github.com\nok", { extraFile: file });
    expect(r.ok).toBe(false);
    expect(r.hits.map((h) => h.rule)).toEqual(["追加の禁止語 1 番目"]);
  });

  it("keeps token-shaped text inside a noreply-looking address", () => {
    const r = caller.runPublicCheck("ghp_abcdefghijkl@noreply.github.com");
    expect(r.ok).toBe(false);
  });

  it("still runs owner rules when the body is only a noreply address", () => {
    const owner = caller.loadOwnerRules('[{"id":"c","pattern":"Acme","flags":"i"}]');
    expect(caller.runPublicCheck("Acme@noreply.github.com", { ownerRules: owner }).ok).toBe(false);
  });
});

describe("workflow wiring", () => {
  const workflow = readFileSync(path.join(ROOT, ".github/workflows/text-checks.yml"), "utf8");

  it("triggers on comments and reviews as well as issue and PR bodies", () => {
    for (const trigger of [
      "issues:",
      "pull_request_target:",
      "issue_comment:",
      "pull_request_review:",
      "pull_request_review_comment:",
    ])
      expect(workflow).toContain(`  ${trigger}`);
  });

  it("reads both secrets and no longer uses the old PUBLIC_TEXT_EXTRA", () => {
    expect(workflow).toContain("secrets.QN_PUBLIC_TEXT_RULES");
    expect(workflow).toContain("secrets.QN_FORBIDDEN_WORDS");
    expect(workflow).not.toContain("secrets.PUBLIC_TEXT_EXTRA");
  });

  it("keeps the PR code out of the runner and separates concurrency per checked object", () => {
    expect(workflow).toContain("ref: ${{ github.event.repository.default_branch }}");
    // 呼び出し側が既定ブランチに無い間（マージ前）は赤にせず飛ばす
    expect(workflow).toContain("if: steps.caller.outputs.present == 'true'");
    expect(workflow).toMatch(/group: text-checks-.*github\.event\.comment\.id/);
  });
});
