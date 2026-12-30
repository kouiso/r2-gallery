// 手元の Worker（miniflare）へ合成の写真を足す。件数が多い時の起動・復帰を測るため。
// 使い方: node seed.mjs <WORKER> <TOKEN> <画像ファイル> <件数>
import { readFile } from 'node:fs/promises';

const [worker, token, file, countArg] = process.argv.slice(2);
// 本物の接続先へは書かない
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(worker ?? '')) throw new Error('手元の Worker 以外には置けません');
const count = Number(countArg);
const body = await readFile(file);
let next = 1;

async function put() {
  while (next <= count) {
    const key = `seed-${String(next++).padStart(4, '0')}.jpg`;
    const res = await fetch(`${worker}/v1/a/objects?key=${key}`, {
      method: 'PUT',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'image/jpeg' },
      body,
    });
    if (!res.ok) throw new Error(`${key}: ${res.status}`);
  }
}

await Promise.all(Array.from({ length: 8 }, put));
console.log(`seeded ${count}`);
