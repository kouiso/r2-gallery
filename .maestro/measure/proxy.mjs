// 端末と手元の Worker の間に置き、通信の遅れ・圏外を作って要求を記録する。
// 使い方: node proxy.mjs <待受ポート> <Worker のポート> <遅れ ms> <作業ディレクトリ>
// <作業ディレクトリ>/offline がある間は接続を切る。記録は proxy.tsv（時刻・メソッド・パス・状態。
// 署名とトークンが載るので問い合わせ部分は残さない）
import { appendFileSync, existsSync } from 'node:fs';
import { createServer, request } from 'node:http';
import { join } from 'node:path';

const [listen, upstream, delay, work] = process.argv.slice(2);
const log = (method, path, status) =>
  appendFileSync(join(work, 'proxy.tsv'), `${Date.now()}\t${method}\t${path}\t${status}\n`);

createServer((req, res) => {
  const path = req.url.split('?')[0];
  if (existsSync(join(work, 'offline'))) {
    log(req.method, path, 'offline');
    req.socket.destroy();
    return;
  }
  setTimeout(() => {
    const up = request(
      { host: '127.0.0.1', port: Number(upstream), method: req.method, path: req.url, headers: req.headers },
      (answer) => {
        log(req.method, path, answer.statusCode);
        res.writeHead(answer.statusCode, answer.headers);
        answer.pipe(res);
      },
    );
    up.on('error', () => {
      log(req.method, path, 'error');
      res.destroy();
    });
    req.pipe(up);
  }, Number(delay));
}).listen(Number(listen), '127.0.0.1');
