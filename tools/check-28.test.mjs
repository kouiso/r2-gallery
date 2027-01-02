import { spawnSync } from "node:child_process";
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, describe, expect, it } from "vitest";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const script = path.join(root, ".maestro/check-28.sh");
const dir = mkdtempSync(path.join(tmpdir(), "check-28-"));
afterAll(() => rmSync(dir, { recursive: true, force: true }));

// netlab.py の記録の形: start end server method path status sent received extra
const line = (start, name, status, extra) =>
  [start, start + 1, "src", "GET", `/${name}`, status, "0", "100", extra].join("\t");

// 再起動の時刻は 100。r6-1 は 1000、r6-2 は 2000 バイトを持ち、r6-3 は順番待ち
const check = (lines) => {
  writeFileSync(path.join(dir, "net.log"), [...lines, ""].join("\n"));
  return spawnSync(
    "bash",
    [
      "-c",
      'source "$1"; WORK="$2"; check_resumed "$(printf "w_1.mp4 1000\\nw_2.mp4 2000")" 100',
      "bash",
      script,
      dir,
    ],
    { encoding: "utf8" },
  ).status;
};

describe.skipIf(process.platform === "win32")("check-28.sh", () => {
  const queued = line(112, "r6-3.mp4", "200", "ok");

  it("accepts downloads whose first request after the reboot resumes", () => {
    expect(
      check([
        line(110, "r6-1.mp4", "206", "range=bytes=1000-"),
        line(111, "r6-2.mp4", "206", "range=bytes=2500-"),
        queued,
      ]),
    ).toBe(0);
  });

  it("rejects a restart from zero that resumes only after a second cut", () => {
    // 記録は終わった順に並ぶので、後の要求が先に書かれていても始まった順で見る
    expect(
      check([
        line(120, "r6-1.mp4", "206", "range=bytes=5000-"),
        line(121, "r6-2.mp4", "206", "range=bytes=5000-"),
        line(110, "r6-1.mp4", "200", "cut:BrokenPipeError"),
        line(111, "r6-2.mp4", "200", "cut:BrokenPipeError"),
        queued,
      ]),
    ).toBe(1);
  });
});

// 中断の時刻は 100
const ranged = (lines) => {
  // 行の全部を集めた記録（net.log.row）にも同じ物を置き、中断の前後を分けない判定なら通ってしまう形にする
  for (const name of ["net.log", "net.log.row"]) writeFileSync(path.join(dir, name), [...lines, ""].join("\n"));
  return spawnSync("bash", ["-c", 'source "$1"; WORK="$2"; ranged a.mp4 100', "bash", script, dir], { encoding: "utf8" }).status;
};

describe.skipIf(process.platform === "win32")("check-28.sh ranged", () => {
  it("accepts a first request after the interruption that resumes", () => {
    expect(ranged([line(90, "a.mp4", "200", "cut:BrokenPipeError"), line(110, "a.mp4", "206", "range=bytes=1000-")])).toBe(0);
  });

  it("rejects a restart from zero even when an earlier retry resumed", () => {
    expect(ranged([line(90, "a.mp4", "206", "range=bytes=1000-"), line(110, "a.mp4", "200", "ok")])).toBe(1);
  });
});

describe.skipIf(process.platform === "win32")("use-dist-id.sh", () => {
  it("points the checks at the distributed build's application ID and classes", () => {
    const copy = path.join(dir, "maestro");
    cpSync(path.join(root, ".maestro"), copy, { recursive: true });
    const run = spawnSync("bash", [path.join(root, ".maestro/use-dist-id.sh"), copy], { encoding: "utf8" });
    expect(run.status).toBe(0);
    const sh = readFileSync(path.join(copy, "check-27.sh"), "utf8");
    expect(sh).toContain("ID=app.r2gallery\n");
    expect(sh).toContain("ACT=$ID/app.r2gallery.r2_gallery.MainActivity");
    expect(sh).toContain('"$ID/app.r2gallery.r2_gallery.TransferService"');
    expect(readFileSync(path.join(copy, "check-27/start.yaml"), "utf8")).toContain("appId: app.r2gallery\n");
  });
});
