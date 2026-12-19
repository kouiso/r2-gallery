// issue・PR の本文とコメント・レビューのチェックの呼び出し側（#11）。#11 の詳細設計（決めた事の11・12・15）に合わせる。
// github-script が require するので CommonJS で書く。兄弟リポの同名ファイルと中身をそろえる。
// 判定は brain #110 の本体の写し（.github/scripts/text-checks/ の Python）に任せ、
// ここでは「対象外の判定」「本体の CLI を --json で呼ぶ」「知らせる文を作る」だけをする。
// 当たった文字そのものや追加の禁止語は、知らせる文にもログにも出さない（本体も規則名だけを返す）。
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

const CHECKS_DIR = path.join(__dirname, "text-checks");
// 組織の既定フォーム・PRテンプレートと、このリポで使われている見出しを、本体の見出しの別名として渡す設定（brain #135・#139）。
const BOT_LOGIN = "github-actions[bot]";
const HEADINGS_CONFIG = path.join(__dirname, "..", "text-checks.headings.json");

// 書き方チェックを飛ばす作成者は設定の名簿だけ。[bot] で終わる全部を外すと、この repo の PR の作者
// devin-ai-integration[bot] が検査されなくなるので、サフィックスでは判定しない（#11 の詳細設計 S2）。
function isBotActor(login, config) {
  if (!login) return false;
  return (config.skipActors || []).includes(login);
}

// edited の時は、書き方チェックの目印コメントが既にある issue だけを検査する（#11 決めた事の11）。
// 開いた時に赤にならなかった既存の issue に、追記しただけで赤のコメントが付くのを防ぐ。
// PR は組織テンプレートの形なので、edited でも全部を検査する。
function shouldRunFormat({ kind, action, hasFormatMarker }) {
  if (kind === "issue" && action === "edited") return hasFormatMarker;
  return true;
}

// 目印の鍵は、コメントの id が違えば別の知らせにするために検査した物ごとに分ける（#11 決めた事の12）。
function describeEvent(eventName, p) {
  const base = { action: p.action, labels: [], draft: false, title: "" };
  switch (eventName) {
    case "issues":
      return {
        ...base,
        kind: "issue",
        number: p.issue.number,
        body: p.issue.body,
        author: p.issue.user?.login ?? null,
        key: "public-body",
        checksFormat: true,
        labels: (p.issue.labels || []).map((l) => l.name),
        title: p.issue.title || "",
      };
    case "pull_request":
    case "pull_request_target":
      return {
        ...base,
        kind: "pull_request",
        number: p.pull_request.number,
        body: p.pull_request.body,
        author: p.pull_request.user?.login ?? null,
        key: "public-body",
        checksFormat: true,
        draft: Boolean(p.pull_request.draft),
      };
    case "issue_comment":
      return {
        ...base,
        kind: "comment",
        number: p.issue.number,
        body: p.comment.body,
        author: p.comment.user?.login ?? null,
        key: `public-comment-${p.comment.id}`,
        checksFormat: false,
      };
    case "pull_request_review":
      return {
        ...base,
        kind: "review",
        number: p.pull_request.number,
        body: p.review.body,
        author: p.review.user?.login ?? null,
        key: `public-review-${p.review.id}`,
        checksFormat: false,
      };
    case "pull_request_review_comment":
      return {
        ...base,
        kind: "review_comment",
        number: p.pull_request.number,
        body: p.comment.body,
        author: p.comment.user?.login ?? null,
        key: `public-review-comment-${p.comment.id}`,
        checksFormat: false,
      };
    default:
      throw new Error(`未対応のイベントです: ${eventName}`);
  }
}

// fork の PR 系イベントでは token が読み取り専用で secret も届かない。
// 失敗する書き込みを試す前に分け、owner rules を使う trusted scan 側へ回す。
function isForkPullRequestEvent(eventName, p) {
  return (
    [
      "pull_request",
      "pull_request_target",
      "pull_request_review",
      "pull_request_review_comment",
    ].includes(eventName) && Boolean(p.pull_request?.head?.repo?.fork)
  );
}

// 移行期の workflow から、既定ブランチの古い caller が pull_request を知っているか
// 判定できるようにする目印。古い caller には存在しない。
const supportsPullRequestTrigger = true;

// 自分（Actions）が書いたコメントを検査すると、通知が通知を呼んで回り続ける。
// 目印は第三者も本文に書けるので、本文では判定しない。判定を本文に任せると、目印を写すだけで公開内容チェックを逃れられる。
function isOwnComment(target) {
  if (!["comment", "review", "review_comment"].includes(target.kind)) return false;
  return target.author === BOT_LOGIN;
}

// 組み込みのメール規則は noreply も止めるが、#11 の決めた事6は「noreply でないメール」だけを止める。
// 行番号を変えないよう、除く時は同じ長さの空白に置き換える。
const ALLOWED_EMAIL_PATTERN =
  /[A-Za-z0-9._%+-]+@(?:users\.)?noreply\.github\.com(?![A-Za-z0-9-]|\.[A-Za-z0-9])/gi;
function stripAllowedEmails(text) {
  return (text || "").replace(ALLOWED_EMAIL_PATTERN, (m) => " ".repeat(m.length));
}

// 持ち主の規則（顧客名・DB の名前・弱点の語）は repo の secret QN_PUBLIC_TEXT_RULES に JSON で置く。
// 形: [{"id":"customer","pattern":"...","flags":"i"}]。無ければ "none"（組み込みの規則だけで判定する）。
// 読めない時は "unreadable" にして検査を赤にする。理由はログに出さない（規則の中身が漏れないように）。
function loadOwnerRules(raw) {
  if (!raw?.trim()) return { status: "none", rules: [] };
  try {
    const parsed = JSON.parse(raw);
    if (!Array.isArray(parsed)) return { status: "unreadable", rules: [] };
    const rules = parsed.map((r) => {
      if (typeof r?.id !== "string" || !r.id || typeof r.pattern !== "string")
        throw new Error("shape");
      const flags = [...new Set(`${typeof r.flags === "string" ? r.flags : ""}g`)].join("");
      return { id: r.id, regex: new RegExp(r.pattern, flags) };
    });
    return { status: "ok", rules };
  } catch {
    return { status: "unreadable", rules: [] };
  }
}

// 当たった文字は返さない。公開リポのログと通知に、規則が守ろうとした語そのものが載るため。
function runOwnerRules(text, owner) {
  if (owner.status === "unreadable")
    return [{ rule: "持ち主の規則を読めません", line: null, count: 1 }];
  const hits = [];
  (text || "").split(/\r?\n/).forEach((line, i) => {
    for (const { id, regex } of owner.rules) {
      regex.lastIndex = 0;
      const count = [...line.matchAll(regex)].filter((m) => m[0] !== "").length;
      if (count) hits.push({ rule: `持ち主の規則 ${id}`, line: i + 1, count });
    }
  });
  return hits;
}

function shouldSkipFormat({ kind, author, labels = [], draft = false, title = "" }, config) {
  if (isBotActor(author, config)) return true;
  if (kind === "pull_request" && draft) return true;
  if (kind === "issue") {
    if (labels.some((l) => (config.skipIssueLabels || []).includes(l))) return true;
    // 組織の SBI フォームは本文を空にする決まりなので、[SBI] 付きの件名は書き方チェックを飛ばす。
    if ((config.skipIssueTitlePrefixes || []).some((p) => title.startsWith(p))) return true;
  }
  return false;
}

// 追加の禁止語（secret QN_FORBIDDEN_WORDS。leak-check と同じく改行かカンマ区切りで、注釈の書き方は無い）は
// リポにもログにも置かないので、中身だけを runner の一時ファイルに書いて本体へはパスで渡す。未設定なら null。
function writeExtraFile(raw, dir) {
  if (!raw?.trim()) return null;
  const words = raw
    .split(/[\n,]/)
    .map((w) => w.trim())
    .filter(Boolean);
  // 写し元の load_extra は「#」で始まる行を注釈として捨てるため、語の頭の「#」は禁止語が黙って効かなくなる。
  // leak-check は「#」の語も禁止語にするので、同じ secret の解釈を分けないよう、行頭を含め止める。
  // 秘密の中身を出さないよう、語そのものは message に入れず番号だけ示す。
  const hashIndex = words.findIndex((w) => w.startsWith("#"));
  if (hashIndex >= 0) {
    throw new Error(
      `QN_FORBIDDEN_WORDS の ${hashIndex + 1} 番目の語が「#」で始まっています。注釈の書き方は無いので、語の頭の「#」を外してください`,
    );
  }
  if (words.length === 0) return null;
  const file = path.join(dir, `public-text-extra-${process.pid}.txt`);
  fs.writeFileSync(file, `${words.join("\n")}\n`, { mode: 0o600 });
  return file;
}

function runCli(script, args, text, extraFile) {
  const env = { ...process.env };
  delete env.PUBLIC_TEXT_EXTRA_FILE;
  delete env.TEXT_CHECKS_CONFIG;
  if (extraFile) env.PUBLIC_TEXT_EXTRA_FILE = extraFile;
  return spawnSync("python3", [path.join(CHECKS_DIR, script), ...args, "--json"], {
    input: text,
    encoding: "utf8",
    env,
  });
}

// メール規則の名前（本体 public_text_check.py の RULES）。noreply の除外はこの規則の判定にだけ使う。
const EMAIL_RULE = "メールアドレス";

// 公開内容チェック。本文が空（終了コード 2）は書いてはいけないものが無いので OK とする。
// ownerRules は loadOwnerRules の結果。省くと組み込みの規則と追加の禁止語だけで判定する。
// noreply を除いた本文はメール規則だけに使う。ほかの規則・追加の禁止語は元の本文のまま判定し、
// noreply に似た語（Acme@noreply.github.com の Acme など）に隠れた禁止語や鍵の形を見落とさない。
function runPublicCheck(
  text,
  { extraFile = null, ownerRules = { status: "none", rules: [] } } = {},
) {
  const r = runCli("public_text_check.py", [], text, extraFile);
  if (r.status !== 0 && r.status !== 1 && r.status !== 2)
    throw new Error(`public_text_check.py が終了コード ${r.status} で止まりました`);
  const base = r.status === 2 ? { hits: [], notices: [] } : JSON.parse(r.stdout);
  let emailHits = [];
  if (r.status !== 2) {
    // 追加の禁止語は元の本文の判定で済んでいるので、2回目には渡さない。
    const e = runCli("public_text_check.py", [], stripAllowedEmails(text), null);
    if (e.status !== 0 && e.status !== 1 && e.status !== 2)
      throw new Error(`public_text_check.py が終了コード ${e.status} で止まりました`);
    if (e.status !== 2) emailHits = JSON.parse(e.stdout).hits.filter((h) => h.rule === EMAIL_RULE);
  }
  // 本文が空でも、持ち主の規則が読めない時は赤にする（黙って素通りさせない）。
  // 空かどうかは元の本文で決める。
  const ownerHits =
    r.status === 2 && ownerRules.status !== "unreadable" ? [] : runOwnerRules(text, ownerRules);
  const hits = [...base.hits.filter((h) => h.rule !== EMAIL_RULE), ...emailHits, ...ownerHits];
  return { ok: hits.length === 0, hits, notices: base.notices };
}

// 書き方チェック。kind は issue か pr。既定ではこのリポの見出しの設定を渡す。configFile: null で本体の既定だけで判定する。
function runFormatCheck(text, kind, { configFile = HEADINGS_CONFIG } = {}) {
  const args = ["--kind", kind, ...(configFile ? ["--config", configFile] : [])];
  const r = runCli("format_check.py", args, text || "", null);
  if (r.status !== 0 && r.status !== 1)
    throw new Error(`format_check.py が終了コード ${r.status} で止まりました`);
  const data = JSON.parse(r.stdout);
  return { ok: data.ok, problems: data.problems };
}

// 公開リポでは第三者が同じ目印のコメントを書けるので、目印を探す時は投稿者も見る。
// 他人のコメントを更新しようとすると権限エラーで job が落ち、正規の通知も後続の検査も止まる。

function findMarkerComment(comments, marker) {
  return comments.find(
    (c) => c.user?.login === BOT_LOGIN && (c.body || "").startsWith(`${marker}\n`),
  );
}

// 同じ目印のコメントがあれば内容が違う時だけ更新し、無ければ「要確認」の時だけ新規に作る。
// 何もしなかった時は "none" を返す。
async function upsertComment({ github, owner, repo, number, existing, marker, text, ok }) {
  const found = findMarkerComment(existing, marker);
  if (found) {
    if (found.body === text) return "none";
    await github.rest.issues.updateComment({ owner, repo, comment_id: found.id, body: text });
    return "updated";
  }
  if (ok) return "none";
  await github.rest.issues.createComment({ owner, repo, issue_number: number, body: text });
  return "created";
}

// 対象外に切り替わった後も、対象だった頃の指摘コメントが残り続けると誤解を招くので、この文で書き換える。
function skippedFormatText(config) {
  return `${config.marker}:format\n書き方チェック: 対象外（ボット・下書き・対象外ラベル・対象外の件名のため検査していません）`;
}

// 同じ規則が何行にも当たったら1行にまとめ、通知を短く保つ。
function groupHits(hits) {
  const byRule = new Map();
  for (const h of hits) {
    const g = byRule.get(h.rule) || { rule: h.rule, count: 0, lines: [] };
    g.count += h.count;
    if (h.line !== null) g.lines.push(h.line);
    byRule.set(h.rule, g);
  }
  return [...byRule.values()];
}

function formatReport(kind, result, config, key = kind) {
  const marker = `${config.marker}:${key}`;
  if (kind === "public") {
    if (result.ok) return `${marker}\n公開内容チェック: OK（当たった規則はありません）`;
    const rows = groupHits(result.hits).map((g) =>
      g.lines.length ? `- ${g.rule}: ${g.count}件、${g.lines.join("・")}行目` : `- ${g.rule}`,
    );
    return [
      marker,
      "公開内容チェック: 要確認",
      "公開リポに書いてはいけない形の文字が見つかりました。当たった文字はここには書きません。本文を直してください。",
      ...rows,
    ].join("\n");
  }
  if (result.ok) return `${marker}\n書き方チェック: OK`;
  return [
    marker,
    "書き方チェック: 足りない項目があります",
    ...result.problems.map((p) => `- ${p}`),
  ].join("\n");
}

module.exports = {
  shouldRunFormat,
  describeEvent,
  isOwnComment,
  stripAllowedEmails,
  loadOwnerRules,
  runOwnerRules,
  CHECKS_DIR,
  HEADINGS_CONFIG,
  isBotActor,
  shouldSkipFormat,
  writeExtraFile,
  runPublicCheck,
  runFormatCheck,
  groupHits,
  formatReport,
  BOT_LOGIN,
  findMarkerComment,
  upsertComment,
  skippedFormatText,
  isForkPullRequestEvent,
  supportsPullRequestTrigger,
};
