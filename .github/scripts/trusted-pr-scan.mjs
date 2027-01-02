// fork PR を既定ブランチの権限で検査する側（#11）。PR 側のコードは取り出さず、
// 公開されている本文と metadata だけを API から読む。owner rules と禁止語は
// この trusted 側でだけ使い、当たった文字そのものは通知にもログにも出さない。
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const checks = require("./text-checks-caller.cjs");
const config = require("../text-checks.config.json");

function uniqueNumbers(numbers) {
  return [...new Set(numbers.filter((n) => Number.isInteger(n) && n > 0))];
}

// fork を消した PR では head.repo が null になる。同じ repository と断定できない限り信頼側へ回さない。
export function isUntrustedPullRequestHead(pr) {
  return pr.head?.repo?.fork !== false;
}

export async function pullRequestsForWorkflowRun({ github, owner, repo, workflowRun }) {
  const direct = uniqueNumbers((workflowRun.pull_requests || []).map((pr) => pr.number));
  if (direct.length > 0) return direct;
  if (!workflowRun.head_sha) return [];
  const openPulls = await github.paginate(github.rest.pulls.list, {
    owner,
    repo,
    state: "open",
    per_page: 100,
  });
  return uniqueNumbers(
    openPulls.filter((pr) => pr.head?.sha === workflowRun.head_sha).map((pr) => pr.number),
  );
}

export async function openForkPullRequestNumbers({ github, owner, repo }) {
  const openPulls = await github.paginate(github.rest.pulls.list, {
    owner,
    repo,
    state: "open",
    per_page: 100,
  });
  return uniqueNumbers(openPulls.filter(isUntrustedPullRequestHead).map((pr) => pr.number));
}

export async function scanPullRequest({
  github,
  owner,
  repo,
  number,
  env = process.env,
  runHousekeepingImpl,
  checksImpl = checks,
}) {
  const { data: pr } = await github.rest.pulls.get({ owner, repo, pull_number: number });
  if (!isUntrustedPullRequestHead(pr)) return { skipped: "not-fork", failures: [] };

  const extraFile = checksImpl.writeExtraFile(env.QN_FORBIDDEN_WORDS, env.RUNNER_TEMP);
  const ownerRules = checksImpl.loadOwnerRules(env.QN_PUBLIC_TEXT_RULES);
  const existing = await github.paginate(github.rest.issues.listComments, {
    owner,
    repo,
    issue_number: number,
    per_page: 100,
  });
  const upsert = (key, text, ok) =>
    checksImpl.upsertComment({
      github,
      owner,
      repo,
      number,
      existing,
      marker: `${config.marker}:${key}`,
      text,
      ok,
    });

  const failures = [];
  const scanPublicBody = async (key, body, label) => {
    const result = checksImpl.runPublicCheck(body, { extraFile, ownerRules });
    await upsert(key, checksImpl.formatReport("public", result, config, key), result.ok);
    if (!result.ok) {
      failures.push(
        `${label}: ${checksImpl
          .groupHits(result.hits)
          .map((g) => g.rule)
          .join(", ")}`,
      );
    }
  };

  await scanPublicBody("public-body", pr.body, "公開内容チェック(本文)");

  // fork では元のイベントの秘密情報と書き込み権限が無い。trusted 側では毎回
  // 現在残っているコメントとレビューを API から読み、本文と同じ規則で検査する。
  // 通知コメント自体は BOT_LOGIN の物だけ外し、利用者が目印を写した物は検査する。
  const commentTargets = existing
    .filter((comment) => comment.user?.login !== checksImpl.BOT_LOGIN)
    .map((comment) => ({
      key: `public-comment-${comment.id}`,
      body: comment.body,
      label: `公開内容チェック(comment ${comment.id})`,
    }));
  const reviewTargets = github.rest.pulls.listReviews
    ? (
        await github.paginate(github.rest.pulls.listReviews, {
          owner,
          repo,
          pull_number: number,
          per_page: 100,
        })
      ).map((review) => ({
        key: `public-review-${review.id}`,
        body: review.body,
        label: `公開内容チェック(review ${review.id})`,
      }))
    : [];
  const reviewCommentTargets = github.rest.pulls.listReviewComments
    ? (
        await github.paginate(github.rest.pulls.listReviewComments, {
          owner,
          repo,
          pull_number: number,
          per_page: 100,
        })
      ).map((comment) => ({
        key: `public-review-comment-${comment.id}`,
        body: comment.body,
        label: `公開内容チェック(review comment ${comment.id})`,
      }))
    : [];
  for (const target of [...commentTargets, ...reviewTargets, ...reviewCommentTargets]) {
    await scanPublicBody(target.key, target.body, target.label);
  }

  const target = {
    kind: "pull_request",
    author: pr.user?.login ?? null,
    draft: Boolean(pr.draft),
    labels: [],
    title: pr.title || "",
  };
  if (!checksImpl.shouldSkipFormat(target, config)) {
    const fmt = checksImpl.runFormatCheck(pr.body, "pr");
    await upsert("format", checksImpl.formatReport("format", fmt, config), fmt.ok);
    if (!fmt.ok) failures.push(`書き方チェック: ${fmt.problems.length}件不足`);
  } else {
    await upsert("format", checksImpl.skippedFormatText(config), true);
  }

  if (!runHousekeepingImpl) {
    const housekeeping = await import("../../tools/pr-housekeeping.mjs");
    runHousekeepingImpl = housekeeping.run;
  }
  const fullName = `${owner}/${repo}`;
  await runHousekeepingImpl({
    event: {
      action: "synchronize",
      repository: { full_name: fullName },
      pull_request: pr,
    },
    env: { ...env, GITHUB_REPOSITORY: fullName },
    allowForkWrite: true,
  });

  return { skipped: false, failures };
}

export async function runTrustedScan({ github, core, context, env = process.env }) {
  const { owner, repo } = context.repo;
  const workflowRun = context.payload.workflow_run;
  const numbers = workflowRun
    ? await pullRequestsForWorkflowRun({ github, owner, repo, workflowRun })
    : await openForkPullRequestNumbers({ github, owner, repo });
  if (numbers.length === 0) {
    core.info("No matching open fork pull request.");
    return { numbers, failures: [] };
  }
  const failures = [];
  for (const number of numbers) {
    const result = await scanPullRequest({ github, owner, repo, number, env });
    failures.push(...result.failures.map((failure) => `#${number} ${failure}`));
  }
  if (failures.length > 0) core.setFailed(failures.join(" / "));
  else core.info(`Trusted fork PR scan passed: ${numbers.map((n) => `#${n}`).join(", ")}`);
  return { numbers, failures };
}
