#!/usr/bin/env bash
# #28（終了・回線断・再起動に耐える取り込み）の検収を Android エミュレータで流す。
# 回線の口・画面の読み方・手元の Worker の確かめは check-27.sh の部品をそのまま使う。
# 接続先は CI の中の手元の Worker だけ。素材は全部ここで作る合成データ。
# 使い方: check-28.sh <配布と同じ形の APK> <作業ディレクトリ>
#   先に prepare.sh で手元の Worker を立てる。ROWS で行を絞れる。
set -euo pipefail
# shellcheck source=check-27.sh
source "$(dirname "${BASH_SOURCE[0]}")/check-27.sh"

# ---------- 部品 ----------
app_pid() { adb shell pidof "$ID" 2>/dev/null | tr -d '\r' || true; }
wake() { adb shell input keyevent KEYCODE_WAKEUP; adb shell input keyevent 82; }
status_line() { say "サービス: $(services) 件、プロセス: $(app_pid | grep -q . && echo 有り || echo 無し)、通知: $(notes)"; }

# 画面の録画は証跡の足しで、撮れなくても行の合否は変えない
rec_start() {
  adb shell screenrecord --bit-rate 2000000 --size 540x1200 --time-limit 180 "/sdcard/rec.mp4" >/dev/null 2>&1 &
  REC=$!
  sleep 1
}
rec_stop() { # 名前
  adb shell 'p=$(pidof screenrecord); [ -z "$p" ] || kill -INT $p' >/dev/null 2>&1 || true
  wait "$REC" 2>/dev/null || true
  mkdir -p "$WORK/video"
  adb pull /sdcard/rec.mp4 "$WORK/video/$1.mp4" >/dev/null 2>&1 || say "録画は取れなかった: $1"
  adb shell rm -f /sdcard/rec.mp4 >/dev/null 2>&1 || true
}

swipe_away() {
  home
  in_recents || { fail "タスク一覧の読み方が合わない"; return 1; }
  remove_from_recents
  adb shell input keyevent KEYCODE_HOME
}

# 混んだランナーではエミュレータごと落ちることがある。maestro は端末が無いと戻らないので時間で切る
screen() { timeout 60 maestro hierarchy 2>/dev/null | python3 "$HERE/hierarchy-text.py" | grep -vE 'com\.android\.systemui|notification: '; }
node() { timeout 60 maestro hierarchy 2>/dev/null | python3 "$FLOWS/ui.py" "$@"; }
flow() {
  local name=$1; shift
  timeout 300 maestro test "$@" "$FLOWS/$name.yaml" >"$WORK/flow.log" 2>&1 || { cat "$WORK/flow.log"; fail "flow $name"; }
}
# adb も端末が落ちると「waiting for device」で戻らないことがある
ADB_BIN=$(command -v adb)
adb() { timeout 600 "$ADB_BIN" "$@"; }
alive() { timeout 30 "$ADB_BIN" shell true >/dev/null 2>&1; }

# 操作の前に終わっていたら、その行は何も確かめていない
still_running() { # 名前
  [ "$(copies "$1" downloads/)" = 0 ] || { fail "操作の前に送り終えていた: $1"; return 1; }
}
still_fetching() { # 名前
  still_running "$1"
  if grep -qE "src[[:space:]]GET[[:space:]]/$1[[:space:]]200[[:space:]].*[[:space:]]ok$" "$WORK/net.log"; then fail "操作の前に取り終えていた: $1"; return 1; fi
}

start28() {
  adb shell cmd connectivity airplane-mode disable >/dev/null
  wake
  fresh
}

# 取り込みを積み、取得が 30 MB まで進んだ所で返る
fetching() { # ページ名 [毎秒のバイト数]
  local base
  rate src "${2:-600000}"
  base=$(counter src)
  import_page "$1.html" 1
  wait_until 300 ge counter $((base + 30 * MB)) src || { fail "取得が進まない"; return 1; }
}

# 取得は絞らず、R2 への送信がパート2まで進んだ所で返る
uploading() { # ページ名
  rate up 1000000
  import_page "$1.html" 1
  wait_until 400 grep -qE "PUT[[:space:]]/v1/a/objects/multipart/part\?part=2[[:space:]]200" "$WORK/net.log" || { fail "送信がパート2まで進まない"; return 1; }
}

done_one() { # 名前 [元のファイル]
  arrived "$1" "${2:-$WORK/pages/$1}" downloads/ 900
}

# 開き直した画面に、待ちや失敗が残らず、履歴に完了が載り、後から二重に上がらない
reopened_done() { # 名前
  wake
  open_app
  absent '失敗' 30
  absent 'アップロード中' 60
  tap '取り込み(\s.*)?'
  tap 'ダウンロード履歴'
  expect "$1" 30
  tap '閉じる'
  sleep 20
  [ "$(copies "$1" downloads/)" = 1 ] || { fail "開き直した後に二重: $(keys downloads/ | tr '\n' ' ')"; return 1; }
  say "開き直した後: 転送の表示なし、履歴に $1、R2 に1つ"
}

ranged() { # ファイル名: 途中の位置から取り直した要求がある
  grep -E "src[[:space:]]GET[[:space:]]/$1[[:space:]]206.*range=bytes=[1-9][0-9]*-" "$WORK/net.log.row" | head -3 | tee -a "$WORK/evidence.log" | grep -q .
}
part1_once() {
  local n
  n=$(grep -cE "multipart/part\?part=1[[:space:]]200[[:space:]].*[[:space:]]ok$" "$WORK/net.log.row" || true)
  say "パート1の成功した送信は ${n} 回"
  [ "$n" = 1 ] || { fail "最初から送り直している"; return 1; }
}

# ---------- 行 ----------
r1_screen_off() {
  start28; fetching a1
  still_fetching a1.mp4
  rec_start r1
  home
  adb shell input keyevent KEYCODE_SLEEP
  say "画面を消した: $(adb shell dumpsys power | grep -m1 'mWakefulness=' | tr -d '\r ')"
  status_line
  done_one a1.mp4
  rec_stop r1
  say "画面を消したまま完了（継続）"
  reopened_done a1.mp4
  say "PASS 行1 ホームと画面消灯"
}

r2_swipe_fetch() {
  start28; fetching a2
  still_fetching a2.mp4
  rec_start r2
  swipe_away
  status_line
  done_one a2.mp4
  say "画面を開かないうちに完了（継続）"
  reopened_done a2.mp4
  rec_stop r2
  say "PASS 行2 取得中にタスク一覧から消す"
}

r3_swipe_upload() {
  start28; uploading a3
  still_running a3.mp4
  rec_start r3
  swipe_away
  status_line
  done_one a3.mp4
  part1_once
  say "画面を開かないうちに完了（継続）"
  reopened_done a3.mp4
  rec_stop r3
  say "PASS 行3 送信中にタスク一覧から消す"
}

r4_airplane() {
  local a b
  start28; fetching a4
  still_fetching a4.mp4
  rec_start r4
  adb shell cmd connectivity airplane-mode enable
  say "機内モード ON"
  sleep 60
  a=$(counter src); sleep 10; b=$(counter src)
  [ $((b - a)) -lt 200000 ] || { fail "機内モードでも取得が流れる"; return 1; }
  expect 'オフライン' 60
  open_sheet
  expect '待機中（オフライン）' 30
  absent '失敗' 10
  status_line
  adb shell input keyevent KEYCODE_BACK
  adb shell cmd connectivity airplane-mode disable
  say "機内モード OFF"
  wait_until 120 on_net WIFI || { net_dump; fail "Wi‑Fi に戻らない"; return 1; }
  done_one a4.mp4
  ranged a4.mp4 || { fail "Range で続きから取っていない"; return 1; }
  rec_stop r4
  say "PASS 行4 取得中の機内モード"
}

r5_force_stop() {
  local a b
  start28; uploading a5
  still_running a5.mp4
  rec_start r5
  adb shell am force-stop "$ID"
  say "強制停止（継続ではなく、次の起動での復元を見る）"
  sleep 5
  a=$(counter up); sleep 20; b=$(counter up)
  [ $((b - a)) -lt 200000 ] || { fail "強制停止の後も送信が続く"; return 1; }
  [ "$(copies a5.mp4 downloads/)" = 0 ] || { fail "強制停止の前に届いていた"; return 1; }
  status_line
  open_app
  done_one a5.mp4
  part1_once
  reopened_done a5.mp4
  rec_stop r5
  say "PASS 行5 送信中の強制停止（次の起動で復元）"
}

r6_reboot() {
  local i base
  start28
  rate src 100000
  base=$(counter src)
  import_page r6.html 3
  wait_until 600 ge counter $((base + 10 * MB)) src || fail "取得が進まない"
  for i in 1 2 3; do [ "$(copies "r6-$i.mp4" downloads/)" = 0 ] || { fail "再起動の前に届いていた"; return 1; }; done
  adb reboot
  say "再起動（3件とも未完了）"
  timeout 60 "$ADB_BIN" wait-for-any-disconnect || true
  timeout 300 "$ADB_BIN" wait-for-device
  wait_until 300 booted || fail "起動しない"
  wake
  status_line
  wait_until 120 on_net WIFI || wifi
  rec_start r6
  open_app
  rate src 3000000
  for i in 1 2 3; do done_one "r6-$i.mp4"; done
  ranged 'r6-[123]\.mp4' || { fail "Range で続きから取っていない"; return 1; }
  rec_stop r6
  say "PASS 行6 3件を積んで再起動（次の起動で復元）"
}

r7_hls() {
  local base a b
  start28
  rate src 700000
  base=$(counter src)
  import_page h.html 1
  wait_until 300 grep -qE "GET[[:space:]]/h/h5\.ts[[:space:]]200" "$WORK/net.log" || fail "HLS が進まない"
  rec_start r7
  swipe_away
  status_line
  cat "$WORK"/pages/h/h{0..29}.ts > "$WORK/media/h.ts"
  done_one h.ts "$WORK/media/h.ts"
  say "画面を開かないうちに完了（継続）"
  rec_stop r7
  adb shell cmd media_session volume --stream 3 --set 0 >/dev/null
  say "メディア音量 0"
  open_app
  tap '写真(\s.*)?'
  tap 'h\.ts(\s.*)?'
  expect '件目 · h.ts' 60
  rec_start r7-play
  a=$(position); sleep 10; b=$(position)
  rec_stop r7-play
  say "再生の位置: ${a} 秒 → ${b} 秒。$(adb shell dumpsys media_session | grep -m1 'state=PlaybackState' | sed 's/^ *//' | cut -c1-120)"
  absent '再生できませんでした' 5
  [ "$b" -gt "$a" ] || { fail "再生の位置が進まない"; return 1; }
  say "PASS 行7 HLS の取得中にタスク一覧から消して再生"
}
# 操作バーは数秒で隠れるので、出ていなければ画面の中央を押してから読む
position() {
  local out t i
  for i in 1 2 3 4 5 6; do
    out=$(screen || true)
    t=$(grep -oE "'[0-9]+:[0-9]{2}" <<<"$out" | head -1 | tr -d "'")
    if [ -n "$t" ]; then echo $((10#${t%:*} * 60 + 10#${t#*:})); return 0; fi
    adb shell input tap 540 900
  done
  printf '%s\n' "$out" >&2
  return 1
}

r8_paused() {
  local a b
  start28; fetching a8
  open_sheet
  tap '一時停止'
  expect '一時停止' 30
  adb shell input keyevent KEYCODE_BACK
  rec_start r8
  swipe_away
  sleep 10
  status_line
  open_app
  expect '一時停止中' 60
  a=$(counter src); sleep 20; b=$(counter src)
  [ $((b - a)) -lt 200000 ] || { fail "一時停止のはずが流れる"; return 1; }
  [ "$(copies a8.mp4 downloads/)" = 0 ] || { fail "一時停止のはずが届いた"; return 1; }
  say "開き直しても一時停止のまま"
  open_sheet
  tap '再開'
  adb shell input keyevent KEYCODE_BACK
  done_one a8.mp4
  ranged a8.mp4 || { fail "Range で続きから取っていない"; return 1; }
  rec_stop r8
  say "PASS 行8 一時停止のままタスク一覧から消す"
}

r9_process_death() {
  local pid
  start28; fetching a9
  still_fetching a9.mp4
  rec_start r9
  home
  pid=$(app_pid)
  adb shell am kill "$ID"
  sleep 5
  if [ "$(app_pid)" = "$pid" ]; then say "am kill ではプロセスは落ちない（サービスが前面にある）"; else say "am kill でプロセスが落ちた"; fi
  # OS がメモリ不足で落とすのと同じく、後始末をさせずに落とす
  as_root
  pid=$(app_pid)
  [ -z "$pid" ] || adb shell kill -9 $pid
  say "プロセスを kill -9"
  unroot
  sleep 10
  status_line
  open_app
  done_one a9.mp4
  ranged a9.mp4 || { fail "Range で続きから取っていない"; return 1; }
  reopened_done a9.mp4
  rec_stop r9
  say "PASS 行9 プロセス破棄"
}

as_root() {
  adb root >/dev/null
  wait_until 60 adb_uid 0 || { fail "adb が root にならない"; return 1; }
}
staged_file() {
  adb shell "find /data/data/$ID -type f -path '*web-stage*'" | tr -d '\r' | head -1
}
drop_staged() {
  local f
  as_root
  f=$(staged_file)
  [ -n "$f" ] || { fail "一時ファイルが見つからない"; return 1; }
  adb shell rm "'$f'"
  say "取得中の一時ファイルを消した: ${f##*/}"
  unroot
}
failed_then_retry() {
  expect '失敗' 300
  open_sheet
  expect '失敗: ' 30
  [ "$(copies "$1" downloads/)" = 0 ] || { fail "欠けた物が届いた"; return 1; }
  tap 'やり直す'
  adb shell input keyevent KEYCODE_BACK
}

r10_lost_file() {
  start28; fetching a10
  drop_staged
  rate src 3000000
  rec_start r10
  failed_then_retry a10.mp4
  done_one a10.mp4
  rec_stop r10
  say "PASS 一時ファイル欠損（直のファイル）"
}

r11_lost_hls() {
  start28
  rate src 700000
  import_page h2.html 1
  wait_until 300 grep -qE "GET[[:space:]]/h2/h5\.ts[[:space:]]200" "$WORK/net.log" || fail "HLS が進まない"
  drop_staged
  rate src 3000000
  rec_start r11
  cat "$WORK"/pages/h2/h{0..29}.ts > "$WORK/media/h2.ts"
  failed_then_retry h2.ts
  done_one h2.ts "$WORK/media/h2.ts"
  rec_stop r11
  say "PASS 一時ファイル欠損（HLS）"
}

make_media28() {
  local m=$WORK/media p=$WORK/pages i n
  mkdir -p "$m" "$p/h"
  enc() { # 秒 出力
    ffmpeg -loglevel error -y -f lavfi -i testsrc=size=1280x720:rate=30 -t "$1" -c:v libx264 -preset ultrafast \
      -b:v 8M -minrate 8M -maxrate 8M -bufsize 8M -x264-params nal-hrd=cbr -pix_fmt yuv420p -movflags +faststart "$2"
  }
  enc 200 "$m/big.mp4"
  enc 30 "$m/mid.mp4"
  # 重複の確認に同じ中身と見なされないように、末尾に行ごとの印を足す
  page() { local out=$1; shift; { echo '<!doctype html><meta charset="utf-8">'; for v in "$@"; do echo "<video src=\"$v\" controls preload=\"none\" width=\"320\"></video>"; done; } > "$p/$out.html"; }
  for n in a1 a2 a3 a4 a5 a8 a9 a10; do { cat "$m/big.mp4"; printf '%s' "$n"; } > "$p/$n.mp4"; page "$n" "$n.mp4"; done
  for i in 1 2 3; do { cat "$m/mid.mp4"; printf 'r6-%s' "$i"; } > "$p/r6-$i.mp4"; done
  page r6 r6-1.mp4 r6-2.mp4 r6-3.mp4
  ffmpeg -loglevel error -y -f lavfi -i testsrc=size=1280x720:rate=30 -t 180 -c:v libx264 -preset ultrafast \
    -b:v 4M -minrate 4M -maxrate 4M -bufsize 4M -x264-params nal-hrd=cbr -pix_fmt yuv420p \
    -g 180 -keyint_min 180 -sc_threshold 0 -f hls -hls_time 6 -hls_playlist_type vod \
    -hls_segment_filename "$p/h/h%d.ts" "$p/h/h.m3u8"
  page h h/h.m3u8
  cp -r "$p/h" "$p/h2"
  mv "$p/h2/h.m3u8" "$p/h2/h2.m3u8"
  page h2 h2/h2.m3u8
  [ -f "$p/h/h29.ts" ] && [ ! -f "$p/h/h30.ts" ] || { echo "HLS の区間が 30 でない" >&2; return 1; }
}

main28() {
  MAIN_APK=$1
  WORK=$2
  MOBILE_IF=
  mkdir -p "$WORK"
  : > "$WORK/results.tsv"
  make_media28
  python3 "$FLOWS/netlab.py" "$WORK" >"$WORK/netlab.log" 2>&1 &
  local lab=$!
  trap 'kill "$lab" 2>/dev/null || true' EXIT
  wait_until 30 curl -sf --noproxy '*' -o /dev/null http://127.0.0.1:8790/health || { cat "$WORK/netlab.log"; exit 1; }

  adb wait-for-device
  say "API level $(adb shell getprop ro.build.version.sdk | tr -d '\r')、$(adb shell getprop ro.product.model | tr -d '\r')"
  say "APK sha256 $(sha256sum "$MAIN_APK" | cut -d' ' -f1)"
  adb install -r "$MAIN_APK" >/dev/null
  wifi

  local r
  for r in ${ROWS:-r1_screen_off r2_swipe_fetch r3_swipe_upload r4_airplane r5_force_stop r6_reboot r7_hls r8_paused r9_process_death r10_lost_file r11_lost_hls}; do
    if ! alive; then
      say "エミュレータが応答しない。$r から先は流せない"
      printf '%s\tNOT_RUN\n' "$r" >> "$WORK/results.tsv"
      continue
    fi
    run_row "$r"
    adb shell 'p=$(pidof screenrecord); [ -z "$p" ] || kill -INT $p' >/dev/null 2>&1 || true
    adb shell cmd connectivity airplane-mode disable >/dev/null || true
  done
  echo "----- 結果"
  cat "$WORK/results.tsv"
  ! grep -qE "FAIL|NOT_RUN" "$WORK/results.tsv"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main28 "$@"
fi
