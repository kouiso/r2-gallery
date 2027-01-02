// 確認シートから写した名前を、Maestro の text セレクタ用の正規表現へ直す。
// 固定の名前パターンを当てはめると、仲介が返す正当な名（opaque.v1.jpg など）で待ちが止まるため。
function escapeRe(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

var match = NAME.match(/^(.*)(\.jpg)$/i);
if (!match) throw new Error("選んだ JPEG 名を確認シートから読めませんでした: " + NAME);

// 保存先に同名がある時は TransferQueue が "name (2).jpg" のように連番へ進める。
// 既存キーから今回のキーを計算し、前の実行で残った同名のタイルを待ちの成功と取り違えないようにする。
var before = [];
try {
  before = JSON.parse(BEFORE || "[]");
} catch (e) {
  throw new Error("上げる前のキー一覧を読めませんでした: " + e);
}
var expected = NAME;
if (before.indexOf(expected) >= 0) {
  var n = 2;
  while (before.indexOf(match[1] + " (" + n + ")" + match[2]) >= 0) n++;
  expected = match[1] + " (" + n + ")" + match[2];
}

// 画面の意味付けでは子のラベルが空白区切りで後ろへ付くことがあるので末尾は残りを許す。
output.pickedNamePattern = escapeRe(expected) + "(\\s.*)?";
// 一覧のタイルを開いた時のビューア上端の表示。一覧の項目だと確かめるのに使う
output.uploadedViewerPattern = ".*件目 · " + escapeRe(expected);
output.pickedName = NAME;
output.expectedUploadedName = expected;
console.log("picked=" + NAME + " expected=" + expected + " pattern=" + output.pickedNamePattern);
