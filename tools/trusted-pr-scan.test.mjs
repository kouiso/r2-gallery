// trusted-pr-scan の単体試験。GitHub へは書かず、REST と Actions logger の写しで確かめる。
import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import {
  openForkPullRequestNumbers,
  pullRequestsForWorkflowRun,
  scanPullRequest,
} from "../.github/scripts/trusted-pr-scan.mjs";

function pullRequest(number, { fork = true, sha = "abc", draft = false } = {}) {
  return {
    number,
    body: "本文",
    draft,
    head: { ref: "feature/album", sha, repo: { fork } },
    user: { login: "outside-user", type: "User" },
  };
}

function githubHarness(pr) {
  const comments = [];
  const writes = [];
  return {
    writes,
    github: {
      rest: {
        pulls: {
          get: async ({ pull_number }) => ({ data: { ...pr, number: pull_number } }),
          list: async () => ({ data: [pr] }),
          listReviews: async () => ({ data: [] }),
          listReviewComments: async () => ({ data: [] }),
        },
        issues: {
          listComments: async () => ({ data: comments }),
          createComment: async (args) => {
            writes.push(["create", args]);
            return { data: {} };
          },
          updateComment: async (args) => {
            writes.push(["update", args]);
            return { data: {} };
          },
        },
      },
      paginate: async (fn) => (await fn()).data,
    },
  };
}

describe("pull request discovery", () => {
  it("uses pull request numbers attached to the workflow run", async () => {
    const github = {};
    await expect(
      pullRequestsForWorkflowRun({
        github,
        owner: "o",
        repo: "r",
        workflowRun: { pull_requests: [{ number: 7 }, { number: 7 }, { number: 8 }] },
      }),
    ).resolves.toEqual([7, 8]);
  });

  it("falls back to matching open pull requests by head sha", async () => {
    const pr = pullRequest(9, { sha: "headsha" });
    const h = githubHarness(pr);
    await expect(
      pullRequestsForWorkflowRun({
        github: h.github,
        owner: "o",
        repo: "r",
        workflowRun: { pull_requests: [], head_sha: "headsha" },
      }),
    ).resolves.toEqual([9]);
  });

  it("lists only fork or unknown-repository pull requests for the scheduled fallback", async () => {
    const fork = pullRequest(9, { fork: true });
    const same = pullRequest(10, { fork: false });
    const deletedFork = pullRequest(11, { fork: true });
    deletedFork.head.repo = null;
    const h = githubHarness(fork);
    h.github.rest.pulls.list = async () => ({ data: [fork, same, deletedFork] });
    await expect(
      openForkPullRequestNumbers({ github: h.github, owner: "o", repo: "r" }),
    ).resolves.toEqual([9, 11]);
  });
});

describe("scanPullRequest", () => {
  it("writes public and format results for a fork pull request and delegates housekeeping", async () => {
    const pr = pullRequest(9, { fork: true });
    const h = githubHarness(pr);
    const housekeepingCalls = [];
    const result = await scanPullRequest({
      github: h.github,
      owner: "o",
      repo: "r",
      number: 9,
      env: { RUNNER_TEMP: "/tmp" },
      runHousekeepingImpl: async (options) => {
        housekeepingCalls.push(options);
        return { skipped: false };
      },
    });
    expect(result.skipped).toBe(false);
    expect(h.writes.length).toBeGreaterThan(0);
    expect(housekeepingCalls).toHaveLength(1);
    expect(housekeepingCalls[0].allowForkWrite).toBe(true);
    expect(housekeepingCalls[0].event.action).toBe("synchronize");
  });

  it("scans fork PR comments and reviews with owner rules without leaking the matched word", async () => {
    const pr = pullRequest(9, { fork: true });
    const h = githubHarness(pr);
    h.github.rest.issues.listComments = async () => ({
      data: [{ id: 55, body: "SECRET_CUSTOMER", user: { login: "outside-user" } }],
    });
    h.github.rest.pulls.listReviews = async () => ({
      data: [{ id: 56, body: "SECRET_CUSTOMER", user: { login: "outside-user" } }],
    });
    const result = await scanPullRequest({
      github: h.github,
      owner: "o",
      repo: "r",
      number: 9,
      env: {
        RUNNER_TEMP: "/tmp",
        QN_PUBLIC_TEXT_RULES: JSON.stringify([{ id: "customer", pattern: "SECRET_CUSTOMER" }]),
      },
      runHousekeepingImpl: async () => ({ skipped: false }),
    });
    expect(result.failures.join("\n")).toContain("comment 55");
    expect(result.failures.join("\n")).toContain("review 56");
    const bodies = h.writes.map(([, args]) => args.body).join("\n");
    expect(bodies).toContain("public-comment-55");
    expect(bodies).toContain("public-review-56");
    expect(bodies).not.toContain("SECRET_CUSTOMER");
  });

  it("does not duplicate work for a same-repository pull request", async () => {
    const pr = pullRequest(9, { fork: false });
    const h = githubHarness(pr);
    const result = await scanPullRequest({
      github: h.github,
      owner: "o",
      repo: "r",
      number: 9,
      env: { RUNNER_TEMP: "/tmp" },
      runHousekeepingImpl: async () => ({ skipped: false }),
    });
    expect(result.skipped).toBe("not-fork");
    expect(h.writes).toEqual([]);
  });

  it("treats a missing head repository as untrusted instead of skipping the scan", async () => {
    const pr = pullRequest(9, { fork: true });
    pr.head.repo = null;
    const h = githubHarness(pr);
    const result = await scanPullRequest({
      github: h.github,
      owner: "o",
      repo: "r",
      number: 9,
      env: { RUNNER_TEMP: "/tmp" },
      runHousekeepingImpl: async () => ({ skipped: false }),
    });
    expect(result.skipped).toBe(false);
    expect(h.writes.length).toBeGreaterThan(0);
  });
});

describe("trusted workflow wiring", () => {
  const workflow = readFileSync(
    path.join(import.meta.dirname, "../.github/workflows/trusted-fork-pr-scan.yml"),
    "utf8",
  );

  it("runs in the default-branch trust context without pull_request_target", () => {
    expect(workflow).toContain("workflow_run:");
    expect(workflow).toContain("schedule:");
    expect(workflow).not.toContain("pull_request_target:");
  });

  it("checks out only default-branch scripts and never the pull request head", () => {
    expect(workflow).toContain("ref: ${{ github.event.repository.default_branch }}");
    expect(workflow).toContain("persist-credentials: false");
    expect(workflow).not.toContain("pull_request.head");
    expect(workflow).not.toContain("workflow_run.head_sha }}");
  });

  it("passes the token and owner rules only to the trusted scan step", () => {
    expect(workflow).toContain("GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}");
    expect(workflow).toContain("QN_PUBLIC_TEXT_RULES: ${{ secrets.QN_PUBLIC_TEXT_RULES }}");
    expect(workflow).toContain("QN_FORBIDDEN_WORDS: ${{ secrets.QN_FORBIDDEN_WORDS }}");
  });

  it("loads the scanner from the checked-out workspace instead of the action install directory", () => {
    expect(workflow).toContain("pathToFileURL");
    expect(workflow).toContain("GITHUB_WORKSPACE");
    expect(workflow).not.toContain("import('./.github/scripts/trusted-pr-scan.mjs')");
  });
});
