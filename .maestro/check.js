// 画面に出たことだけで済ませず、手元の Worker の中身でも確かめる。
// WORKER と TOKEN は maestro test -e で渡す（CI の手元 Worker の確認用の値で、本番ではない）
var headers = { headers: { Authorization: 'Bearer ' + TOKEN } };

function keysIn(path, field) {
  var res = http.get(WORKER + path, headers);
  if (res.status !== 200) throw new Error(path + ' -> ' + res.status);
  return json(res.body)[field].map(function (it) { return it.key; });
}

var root = keysIn('/v1/a/folders?prefix=', 'items');
var trash = keysIn('/v1/a/trash', 'items');
var ok;
if (CHECK === 'snapshot') {
  // 上げる前の Worker のキー一覧を控える。'uploaded' が差分で判定するための基準
  output.before = JSON.stringify(root);
  ok = true;
} else if (CHECK === 'uploaded') {
  // 確認シートに出た名前から計算した保存先のキーで判定する。増えた .jpg の有無だけでは、
  // 選んだ物と別の物が上がっても通ってしまう。同名がある時の連番は name-pattern.js が計算済み
  if (!EXPECTED) throw new Error('uploaded には EXPECTED が要る');
  var before = JSON.parse(BEFORE);
  ok = before.indexOf(EXPECTED) < 0 && root.indexOf(EXPECTED) >= 0;
  console.log('expected=' + EXPECTED);
} else if (CHECK === 'trashed') {
  ok = root.indexOf('seed-photo.jpg') < 0 &&
    trash.indexOf('seed-photo.jpg') >= 0;
} else if (CHECK === 'restored') {
  ok = root.indexOf('seed-photo.jpg') >= 0 && trash.length === 0;
} else if (CHECK === 'heic') {
  var res = http.get(WORKER + '/v1/a/folders?prefix=', headers);
  if (res.status !== 200) throw new Error('/v1/a/folders -> ' + res.status);
  var items = json(res.body).items;
  var heic = items.find(function (it) { return it.key === 'seed-photo.heic'; });
  ok = !!heic && heic.thumbStored === true;
} else {
  throw new Error('unknown CHECK: ' + CHECK);
}
console.log('check ' + CHECK + ': ' + ok + ' root=' + JSON.stringify(root) + ' trash=' + JSON.stringify(trash));
output.check = ok;
