#!/usr/bin/env bash
# #27（Wi‑Fi 接続時のみ・省データ）の検収を Android エミュレータで流す。
# 接続先は CI の中の手元の Worker だけ。素材は全部ここで作る合成データ。
# 使い方: check-27.sh <配布と同じ形の APK> <省データの判定を外した調査用 APK> <作業ディレクトリ>
#   先に prepare.sh で手元の Worker を立てる。ROWS で行を絞れる。
#   row_saver_label は LABEL_APK（裏の条件を外した調査用 APK）、row_fgs_timeout は API 35 以上の端末が要る。
# #28 の検収はこの中の部品（expect・keys・fresh など）を source して使う。
set -euo pipefail

ID=com.r2gallery.app
ACT=$ID/com.r2gallery.app.MainActivity
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
FLOWS=$HERE/check-27
API=http://127.0.0.1:8787
AUTH='Authorization: Bearer live-token'
MB=1000000

say() { echo "[$(date -u +%T)] $*" | tee -a "$WORK/evidence.log"; }
fail() { say "NG: $*"; return 1; }

# ---------- 端末が落ちた時に固まらない ----------
# エミュレータが落ちると maestro と logcat は端末を待ち続けて戻らないので、端末を使う命令は全部時間を切る
ADB_LIMIT=${ADB_LIMIT:-180}       # 秒。一番長いのは 120 MB の push
FLOW_LIMIT=${FLOW_LIMIT:-420}
SCREEN_LIMIT=${SCREEN_LIMIT:-90}
GONE_LIMIT=${GONE_LIMIT:-120}     # この秒数続けて端末が見えなければ待つのをやめる。再起動の間より長くする
adb() { command timeout -k 10 "$ADB_LIMIT" adb "$@"; }
device_alive() { [ "$(command timeout -k 5 30 adb get-state 2>/dev/null)" = device ]; }
on_device() { # 秒 maestro の引数... 落ちた端末には起こさない
  local limit=$1; shift
  device_alive || return 1
  command timeout -k 10 "$limit" maestro "$@"
}
GONE_SINCE=
gone() {
  if device_alive; then GONE_SINCE=; return 1; fi
  GONE_SINCE=${GONE_SINCE:-$SECONDS}
  [ $((SECONDS - GONE_SINCE)) -ge "$GONE_LIMIT" ] || return 1
  say "端末が ${GONE_LIMIT} 秒見えないので、待つのをやめる"
}

wait_until() { # 秒 命令...
  local end=$((SECONDS + $1)); shift
  until "$@"; do
    [ "$SECONDS" -lt "$end" ] || return 1
    if gone; then return 1; fi
    sleep 1
  done
}
ge() { [ "$("$1" "${@:3}")" -ge "$2" ]; } # 関数の値が下限以上か

# ---------- 端末の回線 ----------
net_default() {
  adb shell dumpsys connectivity | tr -d '\r' | awk '
    /^ *Active default network:/ { id = $NF }
    id != "" && index($0, "NetworkAgentInfo{network{" id "}") {
      if (match($0, /Transports: [A-Z_|&]+/)) { print substr($0, RSTART + 12, RLENGTH - 12); exit }
    }'
}
reach() { adb shell 'printf "GET /health HTTP/1.0\r\nHost: x\r\n\r\n" | toybox nc -w 5 10.0.2.2 8790' 2>/dev/null | grep -q '"ok"'; }
on_net() { [ "$(net_default)" = "$1" ] && reach; }
net_dump() {
  adb shell dumpsys connectivity | grep -E 'Active default network|NetworkAgentInfo\{' | cut -c1-400 | head -8 || true
  adb shell ip route get 10.0.2.2 || true
}
radio_dump() {
  adb shell dumpsys telephony.registry | grep -E 'mServiceState=|mDataConnectionState=' | cut -c1-200 | head -4 || true
}
mobile() {
  adb shell svc data enable; adb shell svc wifi disable
  if ! wait_until 45 on_net CELLULAR; then
    # エミュレータの電波の模擬が立ち上がらない回がある。確かめる対象ではなく端末の準備なので、1回だけ電波を入れ直す
    radio_dump
    say "モバイル回線が立たないので、電波の模擬を入れ直す"
    adb emu gsm voice home >/dev/null || true
    adb emu gsm data home >/dev/null || true
    adb shell cmd connectivity airplane-mode enable; sleep 5; adb shell cmd connectivity airplane-mode disable
    adb shell svc data enable; adb shell svc wifi disable
    wait_until 90 on_net CELLULAR || { radio_dump; net_dump; fail "モバイル回線にならない: $(net_default)"; return 1; }
  fi
  MOBILE_IF=$(adb shell ip route get 10.0.2.2 | tr -d '\r' | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -1)
  say "回線: CELLULAR（$MOBILE_IF）"
}
wifi() {
  adb shell svc wifi enable
  if ! wait_until 45 on_net WIFI; then
    # 起動直後のエミュレータは、Wi‑Fi が繋がっていても 10.0.2.2 に届かない回がある。端末の準備なので1回だけ入れ直す
    net_dump
    say "Wi‑Fi から手元に届かないので、入れ直す"
    adb shell svc wifi disable; sleep 5; adb shell svc wifi enable
    wait_until 90 on_net WIFI || { net_dump; fail "Wi‑Fi にならない: $(net_default)"; return 1; }
  fi
  say "回線: WIFI"
}
saver() { adb shell cmd netpolicy set restrict-background "$1"; say "省データ: $1"; }
# モバイル回線の口の送信バイト。端末の回線を実際に通った量
tx_mobile() { adb shell cat /proc/net/dev | tr -d '\r' | sed 's/:/ /' | awk -v i="$MOBILE_IF" '$1 == i { print $10 }'; }
counter() { awk -v k="$1" '$1 == k { print $2 }' "$WORK/counters" 2>/dev/null | grep . || echo 0; }
rate() { echo "$2" > "$WORK/rate.$1"; }
notes() { adb shell dumpsys notification --noredact | tr -d '\r' | grep -E 'android\.(title|text)=' | sed 's/^ *//' | head -6 | tr '\n' ' '; }

# ---------- 画面 ----------
# ステータスバーの通知の読み上げ（題に「Wi‑Fi接続待ち」が出る）は、アプリの画面の文言に数えない
# 画面が読めなかった時は失敗にする。読めないのを「文言が無い」と数えないため
screen() {
  local raw
  raw=$(on_device "$SCREEN_LIMIT" hierarchy 2>/dev/null) && [[ $raw == *'{'* ]] || return 1
  python3 "$HERE/hierarchy-text.py" <<<"$raw" | grep -vE 'com\.android\.systemui|notification: '
}
expect() { # 文言 [秒]
  local end=$((SECONDS + ${2:-120})) out
  while :; do
    out=$(screen || true)
    if grep -qF -- "$1" <<<"$out"; then say "画面: $(grep -F -- "$1" <<<"$out" | head -1 | cut -c1-200)"; return 0; fi
    [ "$SECONDS" -lt "$end" ] || { say "NG: 画面に「$1」が出ない"; printf '%s\n' "$out"; return 1; }
    if gone; then return 1; fi
    sleep 2
  done
}
absent() { # 文言 [秒]
  local end=$((SECONDS + ${2:-60})) out
  while :; do
    if out=$(screen) && ! grep -qF -- "$1" <<<"$out"; then say "画面に「$1」は無い"; return 0; fi
    [ "$SECONDS" -lt "$end" ] || { say "NG: 画面に「$1」が残る"; printf '%s\n' "$out"; return 1; }
    if gone; then return 1; fi
    sleep 2
  done
}
node() { on_device "$SCREEN_LIMIT" hierarchy 2>/dev/null | python3 "$FLOWS/ui.py" "$@"; } # 正規表現 [何番目] -> x y checked
tap() { # 正規表現 [何番目]
  local end=$((SECONDS + 60)) p
  until p=$(node "$@"); do [ "$SECONDS" -lt "$end" ] || { fail "押す所が無い: $1"; screen; return 1; }; sleep 1; done
  read -r x y _ <<<"$p"
  adb shell input tap "$x" "$y"
}
flow() { local name=$1; shift; on_device "$FLOW_LIMIT" test "$@" "$FLOWS/$name.yaml" >"$WORK/flow.log" 2>&1 || { cat "$WORK/flow.log"; fail "flow $name"; }; }
launch() { adb shell am start -W -n "$ACT" >/dev/null; }
home() { adb shell input keyevent KEYCODE_HOME; say "ホームへ"; }
open_app() { launch; flow start; }

# 混んだランナーではランチャーが固まり（ANR）、その案内が前に出たままアプリの画面を隠すので、出さない・出ていれば閉じる
dismiss_anr() {
  local p x y
  adb shell settings put global hide_error_dialogs 1
  p=$(node 'android:id/aerr_wait') || return 0
  read -r x y _ <<<"$p"
  adb shell input tap "$x" "$y"
  say "システムの ANR の案内を閉じた"
}

# ---------- 手元の Worker ----------
keys() { curl -sf --noproxy '*' -H "$AUTH" "$API/v1/a/folders?prefix=${1:-}" | jq -r '.items[].key'; }
# 同名の時の「name (2).ext」も数えて、二重に上がっていないかを見る
copies() { # 名前 [prefix]
  local stem=${1%.*} ext=${1##*.}
  keys "${2:-}" | grep -cE "^${2:-}${stem}( \([0-9]+\))?\.${ext}\$" || true
}
has_key() { [ "$(copies "$@")" -ge 1 ]; }
same_bytes() { # 名前 元のファイル [prefix]
  local key="${3:-}$1" url want got
  url=$(curl -sf --noproxy '*' -H "$AUTH" "$API/v1/a/folders?prefix=${3:-}" | jq -r --arg k "$key" '.items[] | select(.key == $k) | .url')
  want=$(sha256sum "$2" | cut -d' ' -f1)
  got=$(curl -sf --noproxy '*' "$url" | sha256sum | cut -d' ' -f1)
  [ "$want" = "$got" ] || { fail "$key の中身が元と違う"; return 1; }
  say "$key は元と同じ中身（sha256 ${got:0:16}…、$(stat -c %s "$2") bytes）"
}
arrived() { # 名前 元のファイル [prefix] [秒]
  wait_until "${4:-600}" has_key "$1" "${3:-}" || { fail "$1 が届かない"; return 1; }
  same_bytes "$1" "$2" "${3:-}"
  [ "$(copies "$1" "${3:-}")" = 1 ] || { fail "$1 が二重: $(keys "${3:-}" | tr '\n' ' ')"; return 1; }
  say "$1 は ${3:-root} に1つ"
}
# 端末の選択画面（写真ピッカー）は元の名前を返さないので、端末から選んで上げた物は大きさと中身で照合する。
# 素材の大きさは行ごとに全部違う
uploaded() { # $WORK/media の名前 -> 同じ大きさの物の件数
  curl -sf --noproxy '*' -H "$AUTH" "$API/v1/a/folders?prefix=" |
    jq --argjson s "$(stat -c %s "$WORK/media/$1")" '[.items[] | select(.size == $s)] | length'
}
has_upload() { [ "$(uploaded "$1")" -ge 1 ]; }
arrived_upload() { # 名前 [秒]
  local size item key url want got
  wait_until "${2:-600}" has_upload "$1" || { fail "$1 が届かない: $(keys | tr '\n' ' ')"; return 1; }
  size=$(stat -c %s "$WORK/media/$1")
  item=$(curl -sf --noproxy '*' -H "$AUTH" "$API/v1/a/folders?prefix=" | jq -c --argjson s "$size" '[.items[] | select(.size == $s)][0]')
  key=$(jq -r .key <<<"$item"); url=$(jq -r .url <<<"$item")
  want=$(sha256sum "$WORK/media/$1" | cut -d' ' -f1)
  got=$(curl -sf --noproxy '*' "$url" | sha256sum | cut -d' ' -f1)
  [ "$want" = "$got" ] || { fail "$1（$key）の中身が元と違う"; return 1; }
  [ "$(uploaded "$1")" = 1 ] || { fail "$1 が二重"; return 1; }
  say "$1 は $key に1つ、元と同じ中身（sha256 ${got:0:16}…、$size bytes）"
}
not_uploaded() { [ "$(uploaded "$1")" = 0 ] || { fail "待ちのはずが届いた: $1"; return 1; }; }
# 待ちの間、本文が流れず、モバイル回線の送信も増えない事を一定の時間見る
quiet() { # 秒 [見る累計]
  local which=${2:-up} a b t0 t1
  a=$(counter "$which"); t0=$(tx_mobile); sleep "$1"; b=$(counter "$which"); t1=$(tx_mobile)
  say "${1}秒の間: 中継の ${which} +$((b - a)) bytes、モバイル回線の送信 +$((t1 - t0)) bytes"
  [ $((b - a)) -lt 200000 ] || { fail "待ちの間に本文が流れた"; return 1; }
  [ $((t1 - t0)) -lt $((2 * MB)) ] || { fail "待ちの間にモバイル回線の送信が増えた"; return 1; }
}

# 中継の記録から、最後まで流れた取得だけを取り出す。途中で切れた物も状態は 200・206 のまま残る（末尾の欄が cut:）
completed() { # 記録のファイル api|src 経路の正規表現
  awk -F'\t' -v s="$2" -v p="$3" '$3 == s && $4 == "GET" && $5 ~ p && ($6 == 200 || $6 == 206) && $9 !~ /cut:/' "$1"
}
has_completed() { [ -n "$(completed "$@")" ]; }

# ---------- 行の前提と操作 ----------
fresh() {
  rate up 0; rate down 0; rate src 0
  adb shell cmd netpolicy set restrict-background false
  adb shell am force-stop "$ID"
  adb shell pm clear "$ID" >/dev/null
  # 通知の許可の画面が転送の途中で前に出ないように、先に許す
  adb shell pm grant "$ID" android.permission.POST_NOTIFICATIONS
  adb shell 'rm -f /sdcard/Download/*.mp4'
  adb shell content call --method scan_volume --uri content://media --arg external_primary >/dev/null
  wifi
  dismiss_anr
  adb logcat -c
  open_app
}
set_switch() { # ラベル on|off
  local want=false p='' i
  [ "$2" = on ] && want=true
  tap '設定(\s.*)?'
  for i in 1 2 3 4 5 6; do
    p=$(node "$1(\\s.*)?") && break
    adb shell input swipe 540 1500 540 900 300
  done
  read -r x y checked <<<"$p"
  [ "$checked" = "$want" ] || adb shell input tap "$x" "$y"
  wait_until 30 switch_is "$1" "$want" || { fail "$1 が $2 にならない"; return 1; }
  say "設定「$1」= $2"
}
switch_is() { local p; p=$(node "$1(\\s.*)?") || return 1; [ "${p##* }" = "$2" ]; }
UP='アップロード：Wi‑Fi接続時のみ'
DL='ダウンロード：Wi‑Fi接続時のみ'
upload() { # 名前（$WORK/media の中）
  adb shell 'rm -f /sdcard/Download/*.mp4'
  adb push "$WORK/media/$1" "/sdcard/Download/$1" >/dev/null
  adb shell content call --method scan_volume --uri content://media --arg external_primary >/dev/null
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file:///sdcard/Download/$1" >/dev/null
  flow pick -e NAME="$1"
  say "アップロードに積んだ: $1（$(stat -c %s "$WORK/media/$1") bytes）"
}
keyboard_shown() { adb shell dumpsys input_method | grep -q 'mInputShown=true'; }
keyboard_gone() { ! keyboard_shown; }
hide_keyboard() {
  sleep 2 # 閉じた直後に欄へ焦点が戻って出てくるので、出切るのを待つ
  if keyboard_shown; then adb shell input keyevent KEYCODE_BACK; wait_until 15 keyboard_gone || fail "キーボードが閉じない"; fi
}
import_page() { # ページ 件数
  local i
  flow open-page -e PAGE="http://10.0.2.2:8899/$1" -e COUNT="$2"
  for ((i = 0; i < $2; i++)); do
    tap "$2件のメディアを検出(\\s.*)?"
    tap '保存' "$i"
    absent '検出されたメディア' 30
  done
  tap 'ブラウザを閉じる'
  hide_keyboard
  say "取り込みに積んだ: $1（$2件）"
}
# 帯の読み上げは「0, アップロード中 1件…」のように進み具合が先に付く
open_sheet() { tap '[\s\S]*(アップロード中 [0-9]+件|転送に失敗したものがあります)[\s\S]*'; expect '転送の状況' 30; }

# ---------- 行 ----------

# 表の行1・2（待つ、自動で再開）。取り込みの物（ブラウザ由来のアップロード）も同じ回で見る
row_1_2() {
  local size t0
  fresh; set_switch "$UP" on; mobile
  t0=$(tx_mobile)
  rate up 1500000
  upload r1.mp4
  import_page v1.html 1
  expect 'Wi‑Fi接続待ち' 180
  say "通知: $(notes)"
  wait_until 180 grep -qE "src[[:space:]]GET[[:space:]]/v1\.mp4[[:space:]]200.*[[:space:]]ok$" "$WORK/net.log" || fail "取り込みの取得がモバイル回線で終わらない"
  quiet 30
  not_uploaded r1.mp4
  [ "$(copies v1.mp4 downloads/)" = 0 ] || { fail "待ちのはずが届いた"; return 1; }
  size=$(stat -c %s "$WORK/media/r1.mp4")
  say "待ちの間のモバイル回線の送信 $(($(tx_mobile) - t0)) bytes（積んだ動画は $size bytes）"
  [ $(($(tx_mobile) - t0)) -lt $((size / 10)) ] || { fail "モバイル回線の送信が多い"; return 1; }
  say "PASS 行1"
  wifi
  arrived_upload r1.mp4
  arrived v1.mp4 "$WORK/pages/v1.mp4" downloads/
  absent 'Wi‑Fi接続待ち'
  say "PASS 行2"
}

# 表の行3（送信中の切り替え。待ちに戻り、続きから、1つだけ）
row_3() {
  local t0 t1 part1
  fresh; set_switch "$UP" on
  rate up 1000000
  upload r3.mp4
  wait_until 300 grep -qE "PUT[[:space:]]/v1/a/objects/multipart/part\?part=2[[:space:]]200" "$WORK/net.log" || fail "パート2まで進まない"
  say "切り替えの前: 中継の up $(counter up) bytes"
  mobile
  t0=$(tx_mobile)
  expect 'Wi‑Fi接続待ち' 90
  quiet 30
  say "通知: $(notes)"
  not_uploaded r3.mp4
  t1=$(tx_mobile)
  say "切り替えてから待ちの確認までのモバイル回線の送信 $((t1 - t0)) bytes"
  wifi
  arrived_upload r3.mp4
  part1=$(grep -cE "multipart/part\?part=1[[:space:]]200[[:space:]].*[[:space:]]ok$" "$WORK/net.log.row" || true)
  say "パート1の送り直し: 成功した送信は ${part1} 回"
  [ "$part1" = 1 ] || { fail "最初から送り直している"; return 1; }
  say "PASS 行3"
}

# 完了条件4（状態が分かり、一時停止・再開・取り消し・やり直しが効く）
row_state() {
  fresh; set_switch "$UP" on; mobile
  upload s1.mp4
  expect 'Wi‑Fi接続待ち' 180
  open_sheet
  tap '一時停止'
  expect '一時停止中' 30
  tap '再開'
  expect 'Wi‑Fi接続待ち' 30
  tap '取り消す'
  expect '転送はありません' 30
  adb shell input keyevent KEYCODE_BACK
  # 取り込み元に無いファイル。取得が失敗し、置き直してから「やり直す」
  rm -f "$WORK/pages/e1.mp4"
  import_page e1.html 1
  expect '失敗' 180
  open_sheet
  expect '失敗: ' 30
  cp "$WORK/media/e1.mp4" "$WORK/pages/e1.mp4"
  tap 'やり直す'
  expect 'Wi‑Fi接続待ち' 120
  adb shell input keyevent KEYCODE_BACK
  wifi
  arrived e1.mp4 "$WORK/pages/e1.mp4" downloads/
  [ "$(uploaded s1.mp4)" = 0 ] || { fail "取り消した物が上がった"; return 1; }
  say "取り消した s1.mp4 は Wi‑Fi に繋いでも上がらない"
  say "PASS 状態と操作"
}

# 表の行4（ダウンロード限定。取得が待ち、限定を外すとモバイル回線で始まる）
row_4() {
  fresh; set_switch "$DL" on; mobile
  import_page v4.html 1
  expect 'Wi‑Fi接続待ち' 120
  quiet 30 src
  [ "$(copies v4.mp4 downloads/)" = 0 ] || { fail "待ちのはずが届いた"; return 1; }
  set_switch "$DL" off
  arrived v4.mp4 "$WORK/pages/v4.mp4" downloads/
  [ "$(net_default)" = CELLULAR ] || { fail "モバイル回線のままではない"; return 1; }
  say "PASS 行4"
}

expect_offline() { # 件数
  local i out
  tap '設定(\s.*)?'
  for i in 1 2 3 4 5 6; do
    out=$(screen) && grep -qF 'このアプリ内のみ' <<<"$out" && break
    adb shell input swipe 540 1500 540 900 300
  done
  expect "$1件 · " 60
}

# 完了条件3のオフライン保存（R2→端末）
row_offline() {
  fresh; set_switch "$DL" on; mobile
  flow offline
  expect 'Wi‑Fi接続待ち' 120
  wifi
  absent 'Wi‑Fi接続待ち' 120
  wait_until 60 has_completed "$WORK/net.log.row" api '^/m/a/seed-clip[.]mp4$' || { fail "オフライン保存の取得が最後まで流れていない"; return 1; }
  # 待ちの表示は失敗した時も消えるので、保存できた件数を設定の画面で見る
  expect_offline 1
  say "PASS オフライン保存"
}

# 取得の途中の切り替え（直のファイルと HLS）。待ちに戻り、続きから取る
row_dlswitch() {
  local segs
  fresh; set_switch "$DL" on
  rate src 1000000
  import_page d1.html 1
  wait_until 300 ge counter $(($(counter src) + 30 * MB)) src || fail "取得が進まない"
  mobile
  expect 'Wi‑Fi接続待ち' 90
  quiet 30 src
  wifi
  arrived d1.mp4 "$WORK/pages/d1.mp4" downloads/
  # 表紙の取得も 206 になるので、途中の位置からの要求で見分ける
  completed "$WORK/net.log.row" src '^/d1[.]mp4$' | grep -E 'range=bytes=[1-9][0-9]*-' | head -3 | tee -a "$WORK/evidence.log" | grep -q . || { fail "Range で続きから取っていない"; return 1; }

  : > "$WORK/net.log"
  import_page h.html 1
  wait_until 300 grep -qE "GET[[:space:]]/h/h5\.ts[[:space:]]200" "$WORK/net.log" || fail "HLS が進まない"
  mobile
  expect 'Wi‑Fi接続待ち' 90
  quiet 30 src
  wifi
  cat "$WORK"/pages/h/h{0..19}.ts > "$WORK/media/h.ts"
  arrived h.ts "$WORK/media/h.ts" downloads/
  segs=$(grep -E "src[[:space:]]GET[[:space:]]/h/h[1-9][0-9]*\.ts[[:space:]]200.*[[:space:]]ok$" "$WORK/net.log" | awk -F'\t' '{print $5}' | sort | uniq -d | wc -l)
  # 先頭の区間は表紙作りでも取るので数えない
  say "HLS: 全部取れた区間（先頭を除く）の取り直しは ${segs} 件"
  [ "$segs" -le 1 ] || { fail "区間を最初から取り直している"; return 1; }
  say "PASS 取得中の切り替え"
}

in_recents() { adb shell dumpsys activity recents | grep -E 'Recent #[0-9]' | grep -q "$ID"; }

wait_point() { # 正規表現
  local end=$((SECONDS + 60)) p
  until p=$(node "$1"); do [ "$SECONDS" -lt "$end" ] || return 1; sleep 1; done
  echo "$p"
}

# 最近のアプリから消す。ランチャーの一覧は CI の端末で開かない・払えない事があるので、
# 払った時にランチャーが呼ぶのと同じ removeTask を am stack remove で呼ぶ
activities() { adb shell dumpsys activity activities | grep -cE "Hist +#[0-9]+: ActivityRecord\{.* $ID/" || true; }
remove_from_recents() {
  local task
  task=$(adb shell dumpsys activity recents | tr -d '\r' | sed -n "s/.*Recent #[0-9]*: Task{[^ ]* #\([0-9]*\) .*$ID\/.*/\1/p" | head -1)
  [ -n "$task" ] || { fail "タスク一覧にアプリが無い"; return 1; }
  say "消す前の画面（Activity）$(activities) 件"
  adb shell am stack remove "$task"
  sleep 3
  if in_recents; then adb shell dumpsys activity recents | grep -E 'Recent #[0-9]'; fail "タスク一覧に残っている"; return 1; fi
  say "タスク $task を消した。画面（Activity）$(activities) 件"
}

# 表の行5（待ちのままタスク一覧から消す→Wi‑Fi で裏のまま完了）
row_5() {
  fresh; set_switch "$UP" on; mobile
  upload r5.mp4
  expect 'Wi‑Fi接続待ち' 180
  home
  in_recents || { fail "タスク一覧の読み方が合わない"; return 1; }
  remove_from_recents
  say "タスク一覧から消した。サービス: $(adb shell dumpsys activity services "$ID" | grep -c 'ServiceRecord.*TransferService') 件"
  adb shell input keyevent KEYCODE_HOME
  not_uploaded r5.mp4
  wifi
  arrived_upload r5.mp4 300
  say "画面を開かないうちに完了した"
  open_app
  absent 'Wi‑Fi接続待ち'
  absent 'アップロード中'
  [ "$(uploaded r5.mp4)" = 1 ] || { fail "開き直した後に二重"; return 1; }
  say "PASS 行5"
}

waiting_four() { # 端末のファイル1件と取り込み3件を待たせる
  fresh; set_switch "$UP" on; mobile
  upload "$1.mp4"
  import_page "$1.html" 3
  expect 'Wi‑Fi接続待ち' 180
  # 取り込みの取得は待たないので、終わるのを待ってから落とす
  wait_until 180 ge src_done 3 "$1" || fail "取得が終わらない"
  expect 'アップロード中 4件' 30
}
src_done() { grep -cE "src[[:space:]]GET[[:space:]]/$1-[123]\.mp4[[:space:]]200.*[[:space:]]ok$" "$WORK/net.log" || true; }
four_arrive() {
  local i
  arrived_upload "$1.mp4"
  for i in 1 2 3; do arrived "$1-$i.mp4" "$WORK/pages/$1-$i.mp4" downloads/; done
}

# 表の行6（待ちのまま再起動）。結果は #28 にも写す
row_6() {
  waiting_four r6
  adb reboot
  say "再起動"
  timeout 60 adb wait-for-any-disconnect || true
  adb wait-for-device
  wait_until 300 booted || fail "起動しない"
  adb shell input keyevent 82
  not_uploaded r6.mp4
  wait_until 90 on_net CELLULAR || mobile
  adb logcat -c
  open_app
  expect 'Wi‑Fi接続待ち' 120
  expect 'アップロード中 4件' 30
  quiet 20
  tap '設定(\s.*)?'
  switch_is "$UP" true || { adb shell input swipe 540 1500 540 900 300; switch_is "$UP" true; } || { fail "再起動で設定が消えた"; return 1; }
  say "再起動の後も設定と4件の待ちが残る"
  wifi
  four_arrive r6
  say "PASS 行6"
}
booted() { [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && adb shell pm path "$ID" >/dev/null 2>&1; }

# 待ちのままプロセスを落とす（強制停止）→次の起動で戻る
row_kill() {
  waiting_four r9
  adb shell am force-stop "$ID"
  say "強制停止"
  open_app
  expect 'Wi‑Fi接続待ち' 120
  expect 'アップロード中 4件' 30
  wifi
  four_arrive r9
  say "PASS 強制停止からの復元"
}

# 表の行7（限定 OFF はモバイル回線ですぐ始まる）。通信量の数え方が効いている事の対照でもある
row_7() {
  local t0 size
  fresh; mobile
  t0=$(tx_mobile)
  upload r7.mp4
  arrived_upload r7.mp4
  size=$(stat -c %s "$WORK/media/r7.mp4")
  say "モバイル回線の送信 $(($(tx_mobile) - t0)) bytes（動画は $size bytes）"
  [ $(($(tx_mobile) - t0)) -ge "$size" ] || { fail "モバイル回線の送信量が数えられていない"; return 1; }
  say "PASS 行7"
}

netstate() {
  local uid
  uid=$(adb shell pm list packages -U "$ID" | tr -d '\r' | sed -n "s/^package:$ID uid:\([0-9]*\)\$/\1/p")
  say "netpolicy uid=$uid: $(adb shell dumpsys netpolicy | tr -d '\r' | grep -E "UID=$uid( |\$)" | sed 's/^ *//' | tr '\n' ' ')"
}
services() { adb shell dumpsys activity services "$ID" | grep -c 'ServiceRecord.*TransferService' || true; }
adb_uid() { [ "$(adb shell id -u 2>/dev/null | tr -d '\r')" = "$1" ]; }
# サービスは外へ公開していないので、root の adb で外から止める（時間切れや起動の拒否で無くなった状態を作る）
stop_service() {
  adb root >/dev/null
  wait_until 60 adb_uid 0 || { fail "adb が root にならない"; return 1; }
  # am stop-service は止めても 0 でない値を返す
  adb shell am stop-service -n "$ID/com.r2gallery.app.TransferService" || true
  say "サービスを止めた。残り $(services) 件"
}
unroot() { adb unroot >/dev/null 2>&1 || true; wait_until 60 adb_uid 2000 || true; }

# 省データ・モバイル回線で大きい送信を前面で始めて、ホームへ回すところまで
saver_home() { # 名前
  fresh; mobile; saver true
  rate up 700000
  upload "$1"
  wait_until 180 ge counter $(($(counter up) + 10 * MB)) up || fail "前面で進まない"
  say "前面では省データでも進む"
  home
  sleep 5
}
flowed() { # 秒。その間に中継が受けた本文
  local a b
  a=$(counter up); sleep "$1"; b=$(counter up)
  echo $((b - a))
}

# 表の行8・9（省データ・モバイル回線・裏）。サービスを張っている間は OS が通すので、待たせない
row_8() {
  local n
  saver_home r8.mp4
  n=$(flowed 30)
  say "サービスを張ったまま裏の30秒: 中継の up +$n bytes。サービス $(services) 件。通知: $(notes)"
  netstate
  [ "$n" -ge $((10 * MB)) ] || { fail "サービスを張っているのに裏で止まる"; return 1; }
  arrived_upload r8.mp4
  say "画面を開かないうちに完了した"
  say "PASS 行8・9（サービスあり）"
}

# 省データでサービスが無い時は、今まで通り待たせ、前面に戻ると続きから
row_saver_wait() {
  local n
  saver_home r10.mp4
  stop_service
  sleep 15 # 止める前に送り出した分が流れ切るのを待つ
  n=$(flowed 45)
  say "サービスを止めた後の裏の45秒: 中継の up +$n bytes"
  netstate
  unroot
  not_uploaded r10.mp4
  [ "$n" -lt 200000 ] || { fail "サービスが無いのに裏で流れる"; return 1; }
  launch
  say "前面に戻した"
  arrived_upload r10.mp4
  say "PASS 省データの待ちと再開"
}

# 対照。省データの判定を外した調査用 APK でもサービスが無ければ流れない事を見る。
# 流れるなら、この端末は省データを再現できていないので、上の2行は証拠にならない
row_saver_os() {
  local with without
  adb install -r "$PROBE_APK" >/dev/null
  saver_home r11.mp4
  with=$(flowed 30)
  stop_service
  sleep 15
  without=$(flowed 45)
  netstate
  unroot
  say "調査用 APK: サービスあり30秒 +$with bytes、サービスなし45秒 +$without bytes"
  adb install -r "$MAIN_APK" >/dev/null
  [ "$with" -ge $((10 * MB)) ] && [ "$without" -lt 200000 ] || { fail "OS の省データの効き方が想定と違う"; return 1; }
  say "PASS 省データの対照"
}

# 「省データ設定のため待機中」を端末の画面で読む。配る版は裏にいる時しか待たず、裏は画面を描かないので、
# 裏の条件を外した調査用 APK を前面に置いて読む
row_saver_label() {
  adb install -r "${LABEL_APK:?}" >/dev/null
  fresh; mobile; saver true
  rate up 700000
  upload r12.mp4
  wait_until 180 ge counter $(($(counter up) + 10 * MB)) up || fail "サービスを張っても進まない"
  open_sheet
  stop_service
  unroot
  expect '省データ設定のため待機中' 60
  adb install -r "$MAIN_APK" >/dev/null
  say "PASS 省データの待ちの文言（調査用 APK）"
}

services_gone() { [ "$(services)" = 0 ]; }
# Android 15 からの dataSync の時間切れ（onTimeout）。本来は裏で 6 時間なので、端末の設定で 60 秒に縮める
row_fgs_timeout() {
  local sdk n
  sdk=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
  [ "$sdk" -ge 35 ] || { fail "時間切れは API 35 以上でしか起きない: $sdk"; return 1; }
  fresh
  adb shell device_config put activity_manager data_sync_fgs_timeout_duration 60000
  rate up 500000
  import_page d1.html 1
  wait_until 300 ge counter $(($(counter up) + 5 * MB)) up || fail "送信が始まらない"
  home
  [ "$(services)" -ge 1 ] || { fail "ホームへ出た直後にサービスが無い"; return 1; }
  wait_until 180 services_gone || fail "時間切れでサービスが止まらない"
  say "時間切れの後のサービス $(services) 件。通知: $(notes)"
  # 止めそこねた時の強制終了は数秒遅れて来る
  sleep 20
  adb logcat -d | grep -iE 'TransferService.*(time|timeout)|(time limit|timed out).*com\.r2gallery' | head -5 | cut -c1-250 | tee -a "$WORK/evidence.log" || true
  if adb logcat -d | grep -E "did not stop within its timeout|FATAL EXCEPTION|Process $ID .*has died"; then fail "時間切れでアプリが落ちた"; return 1; fi
  [ -n "$(adb shell pidof "$ID" | tr -d '\r')" ] || { fail "時間切れの後にプロセスが無い"; return 1; }
  n=$(flowed 20)
  say "サービスが無い裏の20秒: 中継の up +$n bytes（記録だけ）"
  launch
  say "前面に戻した"
  arrived d1.mp4 "$WORK/pages/d1.mp4" downloads/
  adb shell device_config delete activity_manager data_sync_fgs_timeout_duration
  say "PASS dataSync の時間切れ"
}

run_row() {
  local name=$1 st
  say "=== $name"
  : > "$WORK/net.log"
  : > "$WORK/net.log.row"
  # 行の中で net.log を空にする事があるので、行の全部の記録は別に集める
  tail -n 0 -F "$WORK/net.log" >> "$WORK/net.log.row" 2>/dev/null &
  local tailer=$!
  set +e
  (set -euo pipefail; "$name")
  st=$?
  set -e
  local anr
  if device_alive; then
    anr=$(adb logcat -d | grep -c "ANR in $ID" || true)
    [ "$anr" = 0 ] || say "アプリの ANR が $anr 件（$name）"
  fi
  if [ "$st" -eq 0 ]; then
    printf '%s\tPASS\n' "$name" >> "$WORK/results.tsv"
  else
    printf '%s\tFAIL\n' "$name" >> "$WORK/results.tsv"
    say "FAIL $name"
    tail -30 "$WORK/net.log"
    # 端末が落ちていれば、端末から取る記録は無い
    if device_alive; then
      screen || true
      adb logcat -d -s flutter:V AndroidRuntime:E | tail -60 || true
      adb shell svc wifi enable || true
      adb install -r "$MAIN_APK" >/dev/null || true
    else
      say "端末が落ちているので、画面とアプリのログは取らない"
    fi
  fi
  kill "$tailer" 2>/dev/null || true
  { echo "=== $name"; cat "$WORK/net.log.row"; } >> "$WORK/net-all.log"
}

make_media() {
  local m=$WORK/media p=$WORK/pages i n pad=0
  mkdir -p "$m" "$p/h"
  enc() { # 秒 出力
    ffmpeg -loglevel error -y -f lavfi -i testsrc=size=1280x720:rate=30 -t "$1" -c:v libx264 -preset ultrafast \
      -b:v 8M -minrate 8M -maxrate 8M -bufsize 8M -x264-params nal-hrd=cbr -pix_fmt yuv420p -movflags +faststart "$2"
  }
  enc 120 "$m/big.mp4"
  enc 30 "$m/mid.mp4"
  # 中身と大きさが全部違うように、末尾に行ごとの長さの詰め物を足す
  mark() { { cat "$m/$1.mp4"; printf '%*s%s' $((++pad * 16)) '' "$2"; } > "$3"; }
  for n in r1 r3 r8 r10 r11 r12; do mark big $n "$m/$n.mp4"; done
  for n in r5 r6 r7 r9 s1 e1; do mark mid $n "$m/$n.mp4"; done
  page() { local out=$1; shift; { echo '<!doctype html><meta charset="utf-8">'; for v in "$@"; do echo "<video src=\"$v\" controls preload=\"none\" width=\"320\"></video>"; done; } > "$p/$out.html"; }
  for n in v1 v4; do mark mid $n "$p/$n.mp4"; page $n $n.mp4; done
  mark big d1 "$p/d1.mp4"; page d1 d1.mp4
  page e1 e1.mp4
  for n in r6 r9; do
    for i in 1 2 3; do mark mid "$n-$i" "$p/$n-$i.mp4"; done
    page $n $n-1.mp4 $n-2.mp4 $n-3.mp4
  done
  ffmpeg -loglevel error -y -f lavfi -i testsrc=size=1280x720:rate=30 -t 120 -c:v libx264 -preset ultrafast \
    -b:v 4M -minrate 4M -maxrate 4M -bufsize 4M -x264-params nal-hrd=cbr -pix_fmt yuv420p \
    -g 180 -keyint_min 180 -sc_threshold 0 -f hls -hls_time 6 -hls_playlist_type vod \
    -hls_segment_filename "$p/h/h%d.ts" "$p/h/h.m3u8"
  page h h/h.m3u8
  [ -f "$p/h/h19.ts" ] && [ ! -f "$p/h/h20.ts" ] || { echo "HLS の区間が 20 でない" >&2; return 1; }
}

main() {
  MAIN_APK=$1
  PROBE_APK=$2
  WORK=$3
  MOBILE_IF=
  mkdir -p "$WORK"
  : > "$WORK/results.tsv"
  make_media
  python3 "$FLOWS/netlab.py" "$WORK" >"$WORK/netlab.log" 2>&1 &
  # EXIT の時には main の local は消えているので、大域に置く
  LAB=$!
  trap 'kill "$LAB" 2>/dev/null || true' EXIT
  wait_until 30 curl -sf --noproxy '*' -o /dev/null http://127.0.0.1:8790/health || { cat "$WORK/netlab.log"; exit 1; }

  adb wait-for-device
  say "API level $(adb shell getprop ro.build.version.sdk | tr -d '\r')、$(adb shell getprop ro.product.model | tr -d '\r')"
  say "APK sha256 $(sha256sum "$MAIN_APK" | cut -d' ' -f1)（配る形）"
  say "APK sha256 $(sha256sum "$PROBE_APK" | cut -d' ' -f1)（調査用）"
  adb install -r "$MAIN_APK" >/dev/null
  # 回線の切り替えと 10.0.2.2 への到達が両方の回線で成り立たないなら、行を流しても意味が無い
  wifi
  mobile
  wifi

  local r
  for r in ${ROWS:-row_1_2 row_3 row_state row_4 row_offline row_dlswitch row_5 row_6 row_kill row_7 row_8 row_saver_wait row_saver_os}; do
    if device_alive; then
      run_row "$r"
    else
      say "エミュレータが落ちているので $r は流せない"
      printf '%s\tFAIL(エミュレータ停止)\n' "$r" >> "$WORK/results.tsv"
    fi
  done
  echo "----- 結果"
  cat "$WORK/results.tsv"
  ! grep -q FAIL "$WORK/results.tsv"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
