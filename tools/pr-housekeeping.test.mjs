// pr-housekeeping.mjs の単体試験（#11）。GitHub へは書かず、REST 呼び出しの写しで確かめる。
import { describe, expect, it } from "vitest";
import { ensureLabels, isExcludedBot, labelsFor, LABELS, run } from "./pr-housekeeping.mjs";

function errorWithStatus(status, message = `status ${status}`) {
  const error = new Error(message);
  error.status = status;
  return error;
}

describe("labelsFor", () => {
  it("maps branch prefixes to labels", () => {
    expect(labelsFor("feature/album", [])).toEqual(["feature"]);
    expect(labelsFor("fix/upload", [])).toEqual(["bugfix"]);
    expect(labelsFor("hotfix/crash", [])).toEqual(["hotfix"]);
    expect(labelsFor("refactor/tools", [])).toEqual(["chore"]);
    expect(labelsFor("docs/readme", [])).toEqual(["documentation"]);
    expect(labelsFor("release/1.2", [])).toEqual(["release"]);
    expect(labelsFor("ci/cache", [])).toEqual(["ci"]);
  });

  it("maps file locations without dropping the branch label", () => {
    expect(
      labelsFor("feature/album", [
        { filename: "flutter/lib/main.dart" },
        { filename: "worker/src/index.ts" },
        { filename: ".github/workflows/ci.yml" },
        { filename: "doc/use.md" },
        { filename: "package.json" },
      ]),
    ).toEqual(["feature", "documentation", "app", "worker", "ci", "dependencies"]);
  });

  it("does not mark a pubspec.lock-only flutter change as app", () => {
    expect(labelsFor("chore/deps", [{ filename: "flutter/pubspec.lock" }])).toEqual([
      "chore",
      "dependencies",
    ]);
  });
});

describe("ensureLabels", () => {
  it("creates only missing labels", async () => {
    const calls = [];
    const created = await ensureLabels("kouiso/r2-gallery", ["feature", "bugfix"], {
      ghPagedImpl: async () => [{ name: "feature" }],
      ghImpl: async (method, path, body) => {
        calls.push([method, path, body]);
        return {};
      },
    });
    expect(created).toEqual(["bugfix"]);
    expect(calls).toEqual([
      [
        "POST",
        "/repos/kouiso/r2-gallery/labels",
        { name: "bugfix", color: "d73a4a", description: "不具合の直し" },
      ],
    ]);
  });

  it("continues when another workflow created the label first", async () => {
    let getLabel = 0;
    const created = await ensureLabels("kouiso/r2-gallery", ["feature"], {
      ghPagedImpl: async () => [],
      ghImpl: async (method, path) => {
        if (method === "POST") throw errorWithStatus(422);
        if (method === "GET" && path.endsWith("/labels/feature")) getLabel += 1;
        return {};
      },
    });
    expect(created).toEqual([]);
    expect(getLabel).toBe(1);
  });

  it("does not hide permission failures behind the race handling", async () => {
    await expect(
      ensureLabels("kouiso/r2-gallery", ["feature"], {
        ghPagedImpl: async () => [],
        ghImpl: async () => {
          throw errorWithStatus(403);
        },
      }),
    ).rejects.toMatchObject({ status: 403 });
  });
});

describe("run", () => {
  function harness({
    user = { login: "kouiso", type: "User" },
    issue = {},
    failAssign = false,
  } = {}) {
    const posts = [];
    const warnings = [];
    return {
      posts,
      warnings,
      options: {
        env: { GITHUB_REPOSITORY: "kouiso/r2-gallery" },
        event: {
          pull_request: {
            number: 9,
            head: { ref: "feature/album" },
            user,
          },
        },
        ghPagedImpl: async (path) => {
          if (path.includes("/labels")) return Object.keys(LABELS).map((name) => ({ name }));
          return [{ filename: "worker/src/index.ts" }];
        },
        ghImpl: async (method, path, body) => {
          if (method === "GET" && path.endsWith("/issues/9")) {
            return { labels: [], assignees: [], ...issue };
          }
          if (method === "POST") {
            posts.push([path, body]);
            if (path.endsWith("/assignees") && failAssign)
              throw errorWithStatus(422, "cannot assign");
          }
          return {};
        },
        warn: (message) => warnings.push(message),
      },
    };
  }

  it("assigns the author and adds only missing labels", async () => {
    const h = harness();
    const result = await run(h.options);
    expect(result.labels).toEqual(["feature", "worker"]);
    expect(result.addedLabels).toEqual(["feature", "worker"]);
    expect(h.posts).toEqual([
      ["/repos/kouiso/r2-gallery/issues/9/labels", { labels: ["feature", "worker"] }],
      ["/repos/kouiso/r2-gallery/issues/9/assignees", { assignees: ["kouiso"] }],
    ]);
    expect(result.assigned).toBe(true);
  });

  it("does not remove existing labels", async () => {
    const h = harness({ issue: { labels: [{ name: "feature" }, { name: "keep" }] } });
    const result = await run(h.options);
    expect(result.addedLabels).toEqual(["worker"]);
    expect(h.posts[0]).toEqual([
      "/repos/kouiso/r2-gallery/issues/9/labels",
      { labels: ["worker"] },
    ]);
  });

  it("labels bot pull requests without assigning the bot", async () => {
    const h = harness({ user: { login: "devin-ai-integration[bot]", type: "Bot" } });
    const result = await run(h.options);
    expect(result.assigned).toBe(false);
    expect(h.posts.map(([path]) => path)).toEqual(["/repos/kouiso/r2-gallery/issues/9/labels"]);
  });

  it("continues labels when assignment fails", async () => {
    const h = harness({ failAssign: true });
    const result = await run(h.options);
    expect(result.assignFailed).toBe(true);
    expect(result.addedLabels).toEqual(["feature", "worker"]);
    expect(h.warnings).toEqual(["assigning kouiso failed: cannot assign"]);
  });

  it("skips automation bots before reading files", async () => {
    expect(isExcludedBot("dependabot[bot]")).toBe(true);
    const h = harness({ user: { login: "dependabot[bot]", type: "Bot" } });
    const result = await run(h.options);
    expect(result.skipped).toBe("excluded-bot");
    expect(h.posts).toEqual([]);
  });
});
