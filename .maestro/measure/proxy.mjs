// 端末と手元の Worker の間に置き、通信の遅れ・圏外を作って要求を記録する。
// 使い方: node proxy.mjs <待受ポート> <Worker のポート> <遅れ ms> <作業ディレクトリ>
// <作業ディレクトリ>/offline がある間は接続を切る。記録は proxy.tsv（要求を受けた時刻・メソッド・パス・
// 状態・通し番号。署名とトークンが載るので問い合わせ部分は残さない）。受けた時に pending を書き、
// 本文を端末へ渡し切ってから状態を書く（途中で切れた物は aborted）。同じ番号は後の行が勝つので、
// 返り切っていない要求は pending のまま数えられる
import { appendFileSync, existsSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { join } from 'node:path';
import { pipeline } from 'node:stream';

const [listen, upstream, delay, work] = process.argv.slice(2);
const log = (at, method, path, status, id) =>
  appendFileSync(join(work, 'proxy.tsv'), `${at}\t${method}\t${path}\t${status}\t${id}\n`);
let received = 0;

createServer((req, res) => {
  const at = Date.now();
  const path = req.url.split('?')[0];
  const id = ++received;
  if (existsSync(join(work, 'offline'))) {
    log(at, req.method, path, 'offline', id);
    req.socket.destroy();
    return;
  }
  log(at, req.method, path, 'pending', id);
  setTimeout(() => {
    const up = request(
      { host: '127.0.0.1', port: Number(upstream), method: req.method, path: req.url, headers: req.headers },
      (answer) => {
        res.writeHead(answer.statusCode, answer.headers);
        pipeline(answer, res, (err) => log(at, req.method, path, err ? 'aborted' : answer.statusCode, id));
      },
    );
    up.on('error', () => {
      // 応答が始まった後の切れ方は上の pipeline が書く
      if (!res.headersSent) log(at, req.method, path, 'error', id);
      res.destroy();
    });
    req.pipe(up);
  }, Number(delay));
}).listen(Number(listen), '127.0.0.1', () => console.log('proxy listening'));
