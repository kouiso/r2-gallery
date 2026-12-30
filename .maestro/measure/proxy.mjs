// 端末と手元の Worker の間に置き、通信の遅れ・圏外を作って要求を記録する。
// 使い方: node proxy.mjs <待受ポート> <Worker のポート> <遅れ ms> <作業ディレクトリ>
// <作業ディレクトリ>/offline がある間は接続を切る。記録は proxy.tsv（要求を受けた時刻・メソッド・パス・状態。
// 署名とトークンが載るので問い合わせ部分は残さない）。状態は本文を端末へ渡し切ってから書く。
// 途中で切れた物は aborted
import { appendFileSync, existsSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { join } from 'node:path';
import { pipeline } from 'node:stream';

const [listen, upstream, delay, work] = process.argv.slice(2);
const log = (at, method, path, status) =>
  appendFileSync(join(work, 'proxy.tsv'), `${at}\t${method}\t${path}\t${status}\n`);

createServer((req, res) => {
  const at = Date.now();
  const path = req.url.split('?')[0];
  if (existsSync(join(work, 'offline'))) {
    log(at, req.method, path, 'offline');
    req.socket.destroy();
    return;
  }
  setTimeout(() => {
    const up = request(
      { host: '127.0.0.1', port: Number(upstream), method: req.method, path: req.url, headers: req.headers },
      (answer) => {
        res.writeHead(answer.statusCode, answer.headers);
        pipeline(answer, res, (err) => log(at, req.method, path, err ? 'aborted' : answer.statusCode));
      },
    );
    up.on('error', () => {
      // 応答が始まった後の切れ方は上の pipeline が書く
      if (!res.headersSent) log(at, req.method, path, 'error');
      res.destroy();
    });
    req.pipe(up);
  }, Number(delay));
}).listen(Number(listen), '127.0.0.1', () => console.log('proxy listening'));
