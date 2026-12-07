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
  // 実行前の一覧との差分で判定する。seed-photo.jpg のような元からあるキーでは通らない。
  // 上げた側のキーは URI が返す名で決まる（実名の maestro-upload.jpg か、写真ピッカー系なら
  // 番号・image:ID・media に MIME 拡張子を足した名）ので、名では絞らず「新しい .jpg が増えた」
  // までを見る。選んだ1件そのものの同一性は見ていない（Files 経由で何か1つ上がったことの確認）
  var before = JSON.parse(BEFORE);
  var added = root.filter(function (k) { return before.indexOf(k) < 0; });
  ok = added.some(function (k) { return k.slice(-4) === '.jpg'; });
  console.log('added=' + JSON.stringify(added));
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
