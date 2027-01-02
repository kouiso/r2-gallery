import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, describe, expect, it } from "vitest";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const script = path.join(root, ".maestro/check-27.sh");
const dir = mkdtempSync(path.join(tmpdir(), "check-27-"));
afterAll(() => rmSync(dir, { recursive: true, force: true }));

// netlab.py の記録の形: start end server method path status sent received extra
const line = (server, route, status, extra) =>
  ["1.0", "2.0", server, "GET", route, status, "0", "100", extra].join("\t");

describe.skipIf(process.platform === "win32")("check-27.sh", () => {
  it("counts only transfers that ran to the end", () => {
    const route = "/m/a/seed-clip.mp4";
    const kept = [
      line("api", route, "200", "ok"),
      line("api", route, "206", "range=bytes=10-"),
    ];
    const log = path.join(dir, "net.log");
    writeFileSync(
      log,
      [
        line("api", route, "200", "cut:BrokenPipeError"),
        line("api", route, "206", "range=bytes=10- cut:ConnectionResetError"),
        line("api", route, "404", "ok"),
        line("src", route, "200", "ok"),
        ...kept,
        "",
      ].join("\n"),
    );
    const out = execFileSync("bash", [
      "-c",
      'source "$1"; completed "$2" api "^/m/a/seed-clip[.]mp4$"',
      "bash",
      script,
      log,
    ]).toString();
    expect(out.trimEnd().split("\n")).toEqual(kept);
  });

  it("pins third-party actions of the workflow to a commit", () => {
    const workflow = readFileSync(path.join(root, ".github/workflows/check-27.yml"), "utf8");
    const uses = [...workflow.matchAll(/uses:\s*(\S+)/g)].map((m) => m[1]);
    const thirdParty = uses.filter((u) => !u.startsWith("actions/"));
    // 検収の job が2つ（#27 と #28）で、それぞれ3つ
    expect(thirdParty).toHaveLength(6);
    for (const u of thirdParty) expect(u).toMatch(/@[0-9a-f]{40}$/);
  });
});
