// #24 の測る道具の判定。無効な回や読めなかった画像が、合格や中央値に混ざらない事を確かめる
import { execFileSync, spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer, get } from 'node:http';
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

  it('Dart の main から絵が載るまでの時間も出す', () => {
    const tsv = path.join(work, 'after.tsv');
    writeFileSync(
      tsv,
      'after\tcold\t1\tCOLD\t900\t1200\t1500\tmain@800 grid.painted@1500\t-\tok\n',
    );
    const out = execFileSync('python3', ['-I', path.join(root, '.maestro/measure/summary.py'), tsv], {
      encoding: 'utf8',
    });
    expect(out).toContain('cold\tmain->grid.painted\tafter\t1\t700\t700\t700\t0\n');
  });

  it('同じ回どうしの差の中央値と、今の版が早かった回数を出す', () => {
    const tsv = path.join(work, 'rows.tsv');
    const line = (version, run, grid, note = 'ok') =>
      [version, 'cold', run, 'COLD', '-', '-', grid, '-', '-', note].join('\t');
    writeFileSync(
      tsv,
      [
        line('before', 1, 1000),
        line('after', 1, 900),
        line('after', 2, 1300),
        line('before', 2, 1100),
        line('before', 3, 1000),
        line('after', 3, 700),
        // 片方が無効な回は組にしない
        line('before', 4, 1000),
        line('after', 4, 100, 'no-content'),
        '',
      ].join('\n'),
    );
    const out = execFileSync('python3', ['-I', path.join(root, '.maestro/measure/summary.py'), '--pairs', tsv], {
      encoding: 'utf8',
    });
    expect(out.trim().split('\n')).toEqual([
      'scene\tmetric\tpairs\tmedian_after_minus_before_ms\tafter_faster',
      'cold\tgrid.painted\t3\t-100\t2',
    ]);
  });

  it('別の測定のファイルの行は、回の番号が同じでも組にしない', () => {
    const files = [
      ['first.tsv', 1000, 900],
      ['second.tsv', 2000, 1500],
    ].map(([name, before, after]) => {
      const file = path.join(work, name);
      const line = (version, grid) => [version, 'cold', 1, 'COLD', '-', '-', grid, '-', '-', 'ok'].join('\t');
      writeFileSync(file, `${line('before', before)}\n${line('after', after)}\n`);
      return file;
    });
    const out = execFileSync(
      'python3',
      ['-I', path.join(root, '.maestro/measure/summary.py'), '--pairs', ...files],
      { encoding: 'utf8' },
    );
    expect(out.trim().split('\n').slice(1)).toEqual(['cold\tgrid.painted\t2\t-300\t2']);
  });

  it('1 回も測れなかった場面も、0 件として残す', () => {
    const tsv = path.join(work, 'after.tsv');
    writeFileSync(tsv, `${row('cold', 1, '-', 'no-content')}\n`);
    const out = execFileSync('python3', ['-I', path.join(root, '.maestro/measure/summary.py'), tsv], {
      encoding: 'utf8',
    });
    expect(out.trim().split('\n').slice(1)).toEqual(['cold\tTotalTime\tafter\t0\t-\t-\t-\t1']);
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

// 関数の終了コードを OK / NG にする。引数は bash の位置引数で渡す（中身を命令として読ませない）
const verdict = (name, ...args) =>
  execFileSync(
    'bash',
    ['-c', `. "$1"; shift; if ${name} "$@"; then echo OK; else echo NG; fi`, 'bash', device, ...args],
    { encoding: 'utf8', env: { ...process.env, WORK: work } },
  ).trim();

describe('device.sh の合否', () => {
  it('画面が読めていない時は、位置が同じと言わない', () => {
    expect(verdict('same_names', 'seed-0001.jpg', 'seed-0001.jpg')).toBe('OK');
    expect(verdict('same_names', '', '')).toBe('NG');
    expect(verdict('same_names', 'seed-0001.jpg', 'seed-0002.jpg')).toBe('NG');
  });

  it('認証の画面が出ていて一覧が無い時だけ、隠せたと言う', () => {
    const prompt = 'Authentication required | Verify identity | ロック解除';
    expect(verdict('auth_hides_list', prompt)).toBe('OK');
    expect(verdict('auth_hides_list', '')).toBe('NG');
    expect(verdict('auth_hides_list', 'Back | Home')).toBe('NG');
    expect(verdict('auth_hides_list', `${prompt} | seed-0001.jpg`)).toBe('NG');
  });

  const reached = 'libs=1 folders=1 media=0 denied=0 offline=0 backfill=0 failed=0 apifail=0';

  it('回線が戻った後は、取り直しが通って失敗の帯が消えた時だけ合格にする', () => {
    expect(verdict('recovered', reached, 'seed-0001.jpg', '書けるA')).toBe('OK');
    // 控えの一覧が出ているだけで、要求が 1 つも出ていない
    const cachedOnly = reached.replace('libs=1 folders=1', 'libs=0 folders=0');
    expect(verdict('recovered', cachedOnly, 'seed-0001.jpg', '書けるA')).toBe('NG');
    expect(verdict('recovered', reached.replace('apifail=0', 'apifail=1'), 'seed-0001.jpg', '書けるA')).toBe('NG');
    expect(verdict('recovered', reached, '', '書けるA')).toBe('NG');
    expect(verdict('recovered', reached, 'seed-0001.jpg', 'The connection errored: x | 再試行')).toBe('NG');
    expect(verdict('recovered', reached, 'seed-0001.jpg', '通信できませんでした | 再試行')).toBe('NG');
  });

  it('中継の記録から、失敗した一覧の要求を数える', () => {
    expect(shell([[1, 'GET', '/v1/libraries', 503], [2, 'GET', '/v1/a/folders', 'offline']], 'requests')).toContain(
      'apifail=2',
    );
  });
});

describe('proxy.mjs', () => {
  const listen = (server) =>
    new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve(server.address().port)));

  // 本文を途中で止める上流と、その前に立てた中継。名前に done が入る物だけは最後まで返す
  const withProxy = async (run) => {
    const held = [];
    const upstream = createServer((req, res) => {
      res.writeHead(200, { 'Content-Length': '4' });
      if (req.url.includes('done')) return res.end('abcd');
      res.write('ab');
      held.push(res);
    });
    const up = await listen(upstream);
    const spare = createServer();
    const port = await listen(spare);
    await new Promise((resolve) => spare.close(resolve));
    const proxy = spawn(process.execPath, [
      path.join(root, '.maestro/measure/proxy.mjs'),
      String(port),
      String(up),
      '0',
      work,
    ]);
    const open = (name) =>
      new Promise((resolve) => {
        const req = get(`http://127.0.0.1:${port}/t/a/${name}`, (res) => {
          res.once('data', () => resolve({ req, res }));
        });
      });
    try {
      await new Promise((resolve) => proxy.stdout.once('data', resolve));
      await run({ held, open });
    } finally {
      proxy.kill();
      upstream.closeAllConnections();
      upstream.close();
    }
  };
  const logged = () => {
    const tsv = path.join(work, 'proxy.tsv');
    return existsSync(tsv) ? readFileSync(tsv, 'utf8') : '';
  };
  // 中継が書いた記録をそのまま数える
  const judgeLog = () =>
    execFileSync(
      'bash',
      ['-c', '. "$1"; SINCE=0; if loaded_ok "$(requests)"; then echo OK; else echo NG; fi', 'bash', device],
      { encoding: 'utf8', env: { ...process.env, WORK: work } },
    ).trim();

  it('本文を渡し切る前は成功と数えず、途中で切れた物は aborted にする', async () => {
    await withProxy(async ({ held, open }) => {
      const first = await open('x.jpg');
      expect(logged()).not.toMatch(/\t200\t/);
      const ended = new Promise((resolve) => first.res.on('end', resolve));
      held[0].end('cd');
      await ended;
      await expect.poll(logged).toMatch(/\t\/t\/a\/x\.jpg\t200\b/);

      const second = await open('y.jpg');
      second.req.destroy();
      await expect.poll(logged).toMatch(/\t\/t\/a\/y\.jpg\taborted\b/);
    });
  });

  it('読み込めた物があっても、返り切らない要求が残っていれば合格にしない', async () => {
    await withProxy(async ({ held, open }) => {
      const done = await open('done.jpg');
      done.res.resume();
      await expect.poll(logged).toMatch(/\t\/t\/a\/done\.jpg\t200\b/);
      expect(judgeLog()).toBe('OK');

      const waiting = await open('waiting.jpg');
      expect(judgeLog()).toBe('NG');

      const ended = new Promise((resolve) => waiting.res.on('end', resolve));
      held[0].end('cd');
      await ended;
      await expect.poll(judgeLog).toBe('OK');
    });
  });
});

describe('measure-24.yml', () => {
  it('使う action をコミットの SHA で固定している', () => {
    const yml = readFileSync(path.join(root, '.github/workflows/measure-24.yml'), 'utf8');
    const used = [...yml.matchAll(/uses:\s*(\S+)/g)].map((m) => m[1]);
    expect(used.length).toBeGreaterThan(0);
    expect(used.filter((u) => !/@[0-9a-f]{40}$/.test(u))).toEqual([]);
  });
});
