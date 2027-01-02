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

// エミュレータの代わりに sleep を立て、行の中で本当に止める。端末・Worker・回線の部品だけを差し替える
const retry = (row) => {
  const work = mkdtempSync(path.join(dir, "retry-"));
  const body = `
    source "$1"
    WORK="$2"; EMULATOR_EXIT="$2/emulator.exit"; EMULATOR_OPTIONS=; ANDROID_AVD_HOME="$2"; STOP_GRACE=2; ROWS=row
    launch_emulator() { sh -c 'echo $$ > "$0"; exec sleep 60' "$WORK/pid"; }
    emu_pid() { cat "$WORK/pid"; }
    device_alive() { [ ! -e "$WORK/adb-lost" ] && kill -0 "$(emu_pid)" 2>/dev/null; }
    adb() { case "$*" in *boot_completed*) echo 1 ;; esac; }
    sleep() { command sleep 0.2; }
    screen() { :; }
    make_media28() { :; }
    reset_worker() { echo reset >> "$WORK/resets"; }
    main28() { MAIN_APK=x; run_row row; ! grep -q FAIL "$WORK/results.tsv"; }
    stop_emulator() { kill -9 "$(emu_pid)"; return 1; }
    row() { echo run >> "$WORK/runs"; ${row}; }
    boot_emulator
    st=0; run28 app.apk "$WORK" || st=$?
    kill -9 "$(emu_pid)" 2>/dev/null || true
    exit "$st"`;
  const { status } = spawnSync("bash", ["-c", body, "bash", script, work], { encoding: "utf8" });
  const read = (name) => readFileSync(path.join(work, name), "utf8");
  return { status, runs: read("runs").trim().split("\n").length, results: read("results.tsv") };
};

describe.skipIf(process.platform === "win32")("check-28.sh when a row fails", () => {
  it("reruns the row on a new emulator when the emulator process died", () => {
    const { status, runs, results } = retry('[ "$(wc -l < "$WORK/runs")" -gt 1 ] || stop_emulator');
    expect(status).toBe(0);
    expect(runs).toBe(2);
    expect(results).toContain("row\tPASS\n");
    expect(results).toContain("終了の番号 137\n");
    expect(results).toContain("やり直し\t1 回\n");
  });

  it("does not rerun a failure of the app", () => {
    const { status, runs, results } = retry('fail "アプリの失敗"');
    expect(status).toBe(1);
    expect(runs).toBe(1);
    expect(results).toBe("row\tFAIL\nやり直し\t0 回\n");
  });

  it("does not rerun when only adb lost the device", () => {
    const { status, runs } = retry(': > "$WORK/adb-lost"; return 1');
    expect(status).toBe(1);
    expect(runs).toBe(1);
  });

  it("stays red after the emulator died on both reruns", () => {
    const { status, runs, results } = retry("stop_emulator");
    expect(status).toBe(1);
    expect(runs).toBe(3);
    expect(results).toContain("やり直し\t2 回\n");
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
