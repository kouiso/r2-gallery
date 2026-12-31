// 手元の Worker（miniflare）へ合成の写真と動画を足す。件数が多い時の起動・復帰を測るため。
// サムネも一緒に置く。置かないと、先に動かした版だけがサムネの補完（原本の取得と送り返し）を
// 引き受けて、前後の比較にならない。
// 使い方: node seed.mjs <WORKER> <TOKEN> <写真> <動画> <サムネ> <件数>
import { readFile } from 'node:fs/promises';

const [worker, token, photoFile, videoFile, thumbFile, countArg] = process.argv.slice(2);
// 本物の接続先へは書かない
if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(worker ?? '')) throw new Error('手元の Worker 以外には置けません');
const count = Number(countArg);
const [photo, video, thumb] = await Promise.all([photoFile, videoFile, thumbFile].map((f) => readFile(f)));
// 約 33 件に 1 件を動画にする
const items = Array.from({ length: count }, (_, i) => {
  const no = String(i + 1).padStart(4, '0');
  return (i + 1) % 33 === 0
    ? { key: `seed-${no}.mp4`, type: 'video/mp4', body: video }
    : { key: `seed-${no}.jpg`, type: 'image/jpeg', body: photo };
});

async function put(path, type, body) {
  const res = await fetch(`${worker}/v1/a/${path}`, {
    method: 'PUT',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': type },
    body,
  });
  if (!res.ok) throw new Error(`${path}: ${res.status}`);
}

let next = 0;
async function drain() {
  while (next < items.length) {
    const item = items[next++];
    await put(`objects?key=${item.key}`, item.type, item.body);
    await put(`thumb?key=${item.key}`, 'image/jpeg', thumb);
  }
}

await Promise.all(Array.from({ length: 8 }, drain));
// prepare.sh が置いた 3 件にもサムネを付ける
for (const key of ['seed-photo.jpg', 'seed-clip.mp4', 'seed-photo.heic']) {
  await put(`thumb?key=${key}`, 'image/jpeg', thumb);
}
console.log(`seeded ${count} (video ${items.filter((i) => i.type === 'video/mp4').length})`);
