// #24 の測る道具の判定。無効な回や読めなかった画像が、合格や中央値に混ざらない事を確かめる
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const device = path.join(root, '.maestro/measure/device.sh');

let work;
beforeEach(() => {
  work = mkdtempSync(path.join(tmpdir(), 'measure-24-'));
});
afterEach(() => {
  rmSync(work, { recursive: true, force: true });
});

const row = (scene, run, totalTime, note) =>
  ['after', scene, run, 'HOT', totalTime, '-', '-', '-', '-', note].join('\t');

describe('summary.py', () => {
  it('無効な回を中央値と最大から外し、外した件数を出す', () => {
    const tsv = path.join(work, 'after.tsv');
    writeFileSync(
      tsv,
      [
        row('resume-idle', 1, 250, 'ok'),
        row('resume-idle', 2, 2500, 'process-replaced'),
        row('killed', 1, 300, 'not-killed'),
        row('killed', 2, 1500, 'ok'),
        row('cold', 1, 9000, 'no-content'),
        '',
      ].join('\n'),
    );
    const out = execFileSync('python3', ['-I', path.join(root, '.maestro/measure/summary.py'), tsv], {
      encoding: 'utf8',
    });
    const lines = out.trim().split('\n');
    expect(lines[0]).toBe('scene\tmetric\tversion\tn\tmedian_ms\tmax_ms\tall_ms\texcluded');
    expect(lines.slice(1)).toEqual([
      'cold\tTotalTime\tafter\t0\t-\t-\t-\t1',
      'killed\tTotalTime\tafter\t1\t1500\t1500\t1500\t1',
      'resume-idle\tTotalTime\tafter\t1\t250\t250\t250\t1',
    ]);
  });
});

// proxy.tsv の行を置いて device.sh の関数を呼ぶ
const shell = (lines, script) => {
  writeFileSync(path.join(work, 'proxy.tsv'), lines.map((l) => `${l.join('\t')}\n`).join(''));
  return execFileSync('bash', ['-c', `set -euo pipefail; . "$1"; SINCE=0; ${script}`, 'bash', device], {
    encoding: 'utf8',
    env: { ...process.env, WORK: work },
  }).trim();
};

describe('device.sh の要求の数え方', () => {
  const broken = [
    [1, 'GET', '/t/a/seed-0001.jpg', 503],
    [2, 'GET', '/m/a/seed-0001.jpg', 404],
    [3, 'GET', '/m/a/seed-0002.jpg', 'error'],
  ];
  const loaded = [
    [1, 'GET', '/t/a/seed-0001.jpg', 200],
    [2, 'GET', '/m/a/seed-clip.mp4', 206],
  ];
  const judge = 'if loaded_ok "$(requests)"; then echo OK; else echo NG; fi';

  it('401・403 以外の失敗も数える', () => {
    expect(shell(broken, 'requests')).toContain('media=3 denied=0 offline=0 backfill=0 failed=3');
  });

  it('画像が読めていなければ合格にしない', () => {
    expect(shell(broken, judge)).toBe('NG');
    expect(shell([...loaded, ...broken], judge)).toBe('NG');
    expect(shell([], judge)).toBe('NG');
  });

  it('全部読めた時だけ合格にする', () => {
    expect(shell(loaded, judge)).toBe('OK');
  });
});
