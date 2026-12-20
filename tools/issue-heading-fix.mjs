// issue フォームで作ると見出しが1段深くなるため、作成直後にだけ ###→##・####→### へ戻す（#11）。
// fenced code の中や利用者が後から足した行は例文なので、開いた時の本文と行が対応する物だけを直す。
import fs from "node:fs";
import { pathToFileURL } from "node:url";

function parseFenceLine(line) {
  // CRLF でも文末の \r を残すと閉じ印の判定を外すため、論理行だけで見る。
  // 利用者の編集を消さないために、余計な空白の揃え直しはしない。
  const logical = line.endsWith("\r") ? line.slice(0, -1) : line;
  const match = logical.match(/^([ ]*)(`{3,}|~{3,})(.*)$/);
  if (!match) return null;
  return { indent: match[1].length, marker: match[2], rest: match[3] };
}

function fixHeadingLine(line) {
  return line.replace(
    /^([ ]{0,3})(#{3,4})([ \t]+)/,
    (_match, indent, hashes, space) => `${indent}${hashes.slice(1)}${space}`,
  );
}

function fixIssueHeadingLines(lines, editable) {
  let fence = null;
  return lines
    .map((line, index) => {
      const fenceLine = parseFenceLine(line);
      if (fence) {
        // 開きより深く字下げした閉じ印らしい行はネストした例なので、同じ深さに近い物だけで閉じる。
        const closesFence =
          fenceLine &&
          Math.abs(fenceLine.indent - fence.indent) <= 3 &&
          fenceLine.marker[0] === fence.marker &&
          fenceLine.marker.length >= fence.length &&
          !fenceLine.rest.trim();
        if (closesFence) {
          fence = null;
        }
        return line;
      }
      if (fenceLine) {
        // CommonMark どおり、バッククォートの開きでは info string に ` を含めない。
        if (fenceLine.marker[0] !== "`" || !fenceLine.rest.includes("`")) {
          fence = {
            indent: fenceLine.indent,
            marker: fenceLine.marker[0],
            length: fenceLine.marker.length,
          };
        }
        return line;
      }
      return editable[index] ? fixHeadingLine(line) : line;
    })
    .join("\n");
}

export function fixIssueHeadings(body) {
  if (!body) return body || "";
  const lines = body.split("\n");
  return fixIssueHeadingLines(
    lines,
    lines.map(() => true),
  );
}

// opened の payload より後に本文が編集されていても、利用者の追記を消さない。
// 開いた時から残っている行だけを機械で直し、利用者が足した行や書き換えた行はそのまま残す。
export function mergeFixedHeadings(baseBody, currentBody) {
  const base = baseBody || "";
  const current = currentBody || "";
  if (base === current) return fixIssueHeadings(current);
  const baseLines = base.split("\n");
  const currentLines = current.split("\n");
  if (baseLines.length * currentLines.length > 250000) return current;
  const widths = currentLines.length + 1;
  const dp = Array.from({ length: baseLines.length + 1 }, () => new Uint32Array(widths));
  for (let i = baseLines.length - 1; i >= 0; i -= 1) {
    for (let j = currentLines.length - 1; j >= 0; j -= 1) {
      dp[i][j] =
        baseLines[i] === currentLines[j]
          ? dp[i + 1][j + 1] + 1
          : Math.max(dp[i + 1][j], dp[i][j + 1]);
    }
  }
  const out = [];
  const editable = [];
  let i = 0;
  let j = 0;
  while (i < baseLines.length && j < currentLines.length) {
    if (baseLines[i] === currentLines[j]) {
      out.push(currentLines[j]);
      editable.push(true);
      i += 1;
      j += 1;
    } else if (dp[i][j + 1] >= dp[i + 1][j]) {
      out.push(currentLines[j]);
      editable.push(false);
      j += 1;
    } else {
      i += 1;
    }
  }
  for (; j < currentLines.length; j += 1) {
    out.push(currentLines[j]);
    editable.push(false);
  }
  return fixIssueHeadingLines(out, editable);
}

export async function run({ api, core, context }) {
  const issue = context.payload.issue;
  if (!issue) {
    core.info("issues イベントではないので終わります");
    return { changed: false };
  }
  // opened の payload の後に本文が編集されることがある。利用者の追記を消さないよう現在値を読む。
  const current = await api.request(
    "GET",
    `/repos/${context.repo.owner}/${context.repo.repo}/issues/${issue.number}`,
  );
  const before = current.body || "";
  const after = mergeFixedHeadings(issue.body || "", before);
  if (after === before) {
    core.info("見出しの段は変わっていません");
    return { changed: false };
  }
  await api.request(
    "PATCH",
    `/repos/${context.repo.owner}/${context.repo.repo}/issues/${issue.number}`,
    { body: after },
  );
  core.info(`issue #${issue.number} の見出しを1段戻しました`);
  return { changed: true };
}

export async function runFromEnv({ env = process.env, fetchImpl = fetch, core = console } = {}) {
  const event = JSON.parse(fs.readFileSync(env.GITHUB_EVENT_PATH, "utf8"));
  const [owner, repo] = env.GITHUB_REPOSITORY.split("/");
  const apiUrl = env.GITHUB_API_URL || "https://api.github.com";
  const api = {
    async request(method, path, body) {
      const response = await fetchImpl(`${apiUrl}${path}`, {
        method,
        headers: {
          accept: "application/vnd.github+json",
          authorization: `Bearer ${env.GITHUB_TOKEN}`,
          "content-type": "application/json",
          "user-agent": "r2-gallery-issue-heading-fix",
          "x-github-api-version": "2022-11-28",
        },
        body: body === undefined ? undefined : JSON.stringify(body),
      });
      if (!response.ok) throw new Error(`GitHub API ${method} ${path} failed: ${response.status}`);
      if (response.status === 204) return null;
      return response.json();
    },
  };
  return run({ api, core, context: { repo: { owner, repo }, payload: event } });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  runFromEnv().catch((error) => {
    console.error(error instanceof Error ? error.message : error);
    process.exitCode = 1;
  });
}
