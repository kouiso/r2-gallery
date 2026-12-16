// PR の担当者とラベルを付ける（#11）。既存ラベルは外さず、Bot の担当者付け失敗で後続を止めない。
import { pathToFileURL } from "node:url";
import { gh, ghPaged, readEvent } from "./gh-api.mjs";

export const LABELS = Object.freeze({
  feature: { color: "1d76db", description: "新しい機能" },
  bugfix: { color: "d73a4a", description: "不具合の直し" },
  hotfix: { color: "b60205", description: "急ぎの直し" },
  chore: { color: "cfd3d7", description: "整理と保守" },
  documentation: { color: "0075ca", description: "文書" },
  release: { color: "5319e7", description: "配布" },
  app: { color: "0e8a16", description: "Flutter のアプリ" },
  worker: { color: "fbca04", description: "Worker" },
  ci: { color: "bfdadc", description: "CI と自動化" },
  dependencies: { color: "0366d6", description: "依存の更新" },
});

const LABEL_ORDER = Object.keys(LABELS);
const BRANCH_LABELS = [
  { prefixes: ["feature/", "feat/"], label: "feature" },
  { prefixes: ["bugfix/", "fix/"], label: "bugfix" },
  { prefixes: ["hotfix/"], label: "hotfix" },
  { prefixes: ["chore/", "refactor/"], label: "chore" },
  { prefixes: ["docs/"], label: "documentation" },
  { prefixes: ["release/"], label: "release" },
  { prefixes: ["ci/"], label: "ci" },
];
const DEPENDENCY_FILES = new Set([
  "package.json",
  "pnpm-lock.yaml",
  "flutter/pubspec.yaml",
  "flutter/pubspec.lock",
]);

function fileName(file) {
  return typeof file === "string" ? file : file?.filename || "";
}

export function labelsFor(branch, files) {
  const found = new Set();
  for (const rule of BRANCH_LABELS) {
    if (rule.prefixes.some((prefix) => branch.startsWith(prefix))) {
      found.add(rule.label);
      break;
    }
  }
  for (const file of files || []) {
    const name = fileName(file);
    if (!name) continue;
    if (name.startsWith("flutter/") && name !== "flutter/pubspec.lock") found.add("app");
    if (name.startsWith("worker/")) found.add("worker");
    if (name.startsWith(".github/")) found.add("ci");
    if (name.startsWith("doc/") || name.endsWith(".md")) found.add("documentation");
    if (DEPENDENCY_FILES.has(name)) found.add("dependencies");
  }
  return LABEL_ORDER.filter((label) => found.has(label));
}

export async function ensureLabels(
  repo,
  names,
  { ghImpl = gh, ghPagedImpl = ghPaged, env = process.env } = {},
) {
  const wanted = [...new Set(names)].filter((name) => LABELS[name]);
  const existing = await ghPagedImpl(`/repos/${repo}/labels?per_page=100`, { env });
  const existingNames = new Set(existing.map((label) => label.name));
  const created = [];
  for (const name of wanted) {
    if (existingNames.has(name)) continue;
    try {
      await ghImpl(
        "POST",
        `/repos/${repo}/labels`,
        { name, color: LABELS[name].color, description: LABELS[name].description },
        { env },
      );
      created.push(name);
    } catch (error) {
      // 同じ時刻に別 PR の workflow が先に作ることがある。422 の時だけ存在を読み直し、
      // 権限不足や入力違いまで成功扱いにしない。
      if (error.status !== 422) throw error;
      await ghImpl("GET", `/repos/${repo}/labels/${encodeURIComponent(name)}`, undefined, { env });
    }
  }
  return created;
}

export function isExcludedBot(login) {
  return ["dependabot[bot]", "renovate[bot]", "github-actions[bot]"].includes(
    (login || "").toLowerCase(),
  );
}

function isBotUser(user) {
  const login = user?.login || "";
  return user?.type === "Bot" || login.endsWith("[bot]");
}

function labelName(label) {
  return typeof label === "string" ? label : label?.name || "";
}

export async function run({
  event = readEvent(),
  env = process.env,
  ghImpl = gh,
  ghPagedImpl = ghPaged,
  warn = console.warn,
} = {}) {
  const pullRequest = event.pull_request;
  if (!pullRequest) return { skipped: "not-pull-request", labelsCreated: [], labels: [] };
  const repo = env.GITHUB_REPOSITORY || event.repository?.full_name;
  if (!repo) throw new Error("GITHUB_REPOSITORY is required");
  // fork の pull_request は token が読み取り専用なので、ラベル・担当者 API へ進むと必ず失敗する。
  if (pullRequest.head?.repo?.fork)
    return { skipped: "fork-pull-request", labelsCreated: [], labels: [] };

  const labelsCreated = await ensureLabels(repo, Object.keys(LABELS), { ghImpl, ghPagedImpl, env });
  const author = pullRequest.user?.login || "";
  if (isExcludedBot(author)) {
    return { skipped: "excluded-bot", labelsCreated, labels: [], author };
  }

  const files = await ghPagedImpl(`/repos/${repo}/pulls/${pullRequest.number}/files?per_page=100`, {
    env,
  });
  const labels = labelsFor(pullRequest.head?.ref || "", files);
  const issue = await ghImpl("GET", `/repos/${repo}/issues/${pullRequest.number}`, undefined, {
    env,
  });
  let timeline = null;
  let timelineFailed = false;
  if (event.action === "synchronize") {
    try {
      timeline = await ghPagedImpl(
        `/repos/${repo}/issues/${pullRequest.number}/timeline?per_page=100`,
        { env },
      );
    } catch (error) {
      // 履歴を読めないまま付け直すと、人が外したラベルや担当を自動化が元へ戻すことがある。
      warn(`timeline check failed: ${error.message}`);
      timelineFailed = true;
    }
  }
  let latestReopened = -1;
  let latestAssigned = -1;
  let latestUnassigned = -1;
  const latestLabeled = new Map();
  const latestUnlabeled = new Map();
  for (const [index, timelineEvent] of (timeline || []).entries()) {
    if (timelineEvent.event === "reopened") latestReopened = index;
    if (timelineEvent.assignee?.login === author) {
      if (timelineEvent.event === "assigned") latestAssigned = index;
      if (timelineEvent.event === "unassigned") latestUnassigned = index;
    }
    const label = timelineEvent.label?.name;
    if (label) {
      if (timelineEvent.event === "labeled") latestLabeled.set(label, index);
      if (timelineEvent.event === "unlabeled") latestUnlabeled.set(label, index);
    }
  }

  const currentLabels = new Set((issue.labels || []).map(labelName));
  // synchronize は競合解消後の初回だけでなく通常の push でも来る。再オープン後に人が外したラベルは自動化で戻さない。
  const labelsToAdd = timelineFailed
    ? []
    : labels.filter((label) => {
        if (currentLabels.has(label)) return false;
        const unlabeled = latestUnlabeled.get(label) ?? -1;
        const labeled = latestLabeled.get(label) ?? -1;
        return !(unlabeled > labeled && unlabeled > latestReopened);
      });
  if (labelsToAdd.length > 0) {
    await ghImpl(
      "POST",
      `/repos/${repo}/issues/${pullRequest.number}/labels`,
      { labels: labelsToAdd },
      { env },
    );
  }

  let assigned = false;
  let assignFailed = timelineFailed;
  let assignmentSkipped = timelineFailed ? "timeline-unavailable" : null;
  const alreadyAssigned = (issue.assignees || []).some((user) => user.login === author);
  if (
    author &&
    !isBotUser(pullRequest.user) &&
    !alreadyAssigned &&
    event.action === "synchronize" &&
    !timelineFailed
  ) {
    // 再オープン前の付け外しは再オープンで仕切り直すが、再オープン後に人が外した担当は自動化で戻さない。
    if (latestUnassigned > latestAssigned && latestUnassigned > latestReopened)
      assignmentSkipped = "manually-unassigned";
  }
  if (author && !isBotUser(pullRequest.user) && !alreadyAssigned && !assignmentSkipped) {
    try {
      await ghImpl(
        "POST",
        `/repos/${repo}/issues/${pullRequest.number}/assignees`,
        { assignees: [author] },
        { env },
      );
      assigned = true;
    } catch (error) {
      // 担当者の付与だけでラベル付け全体を止めない。失敗の事実は workflow のログへ残す。
      warn(`assigning ${author} failed: ${error.message}`);
      assignFailed = true;
    }
  }
  return {
    skipped: false,
    labelsCreated,
    labels,
    addedLabels: labelsToAdd,
    author,
    assigned,
    assignFailed,
    assignmentSkipped,
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  run().catch((error) => {
    console.error(error instanceof Error ? error.message : error);
    process.exitCode = 1;
  });
}
