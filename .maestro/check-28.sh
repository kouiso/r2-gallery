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
# 判定の根拠を行ごとに引けるように、確かめた事は表の形でも残す
say() {
  echo "[$(date -u +%T)] $*" | tee -a "$WORK/evidence.log"
  printf '%s\t%s\t%s\n' "${ROW:-準備}" "$(date -u +%T)" "$*" >> "$WORK/facts.tsv"
}
transfer_notes() { adb shell dumpsys notification --noredact | grep -c 'android.title=String (転送中)' || true; }
# 届くまで何度も見て、その間ずっとサービスと「転送中」の通知があることを確かめる
notified_until_done() { # 名前
  local end=$((SECONDS + 900)) seen=0 missing=0 s n
  while [ "$(copies "$1" downloads/)" = 0 ]; do
    [ "$SECONDS" -lt "$end" ] || { fail "$1 が届かない"; return 1; }
    device_alive || { fail "端末が落ちた"; return 1; }
    s=$(services); n=$(transfer_notes)
    # 見た直後にも届いていない時だけ数える。終わった後は通知が消えて正しい
    [ "$(copies "$1" downloads/)" = 0 ] || break
    if [ "$s" -ge 1 ] && [ "$n" -ge 1 ]; then seen=$((seen + 1)); else missing=$((missing + 1)); say "欠け: サービス $s 件、通知 $n 件"; fi
    sleep 5
  done
  say "届くまでに ${seen} 回見て、サービスか「転送中」の通知が無かった回は ${missing} 回"
  [ "$seen" -ge 2 ] && [ "$missing" = 0 ] || { fail "通知が出たまま最後まで、を確かめられない"; return 1; }
}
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
  notified_until_done a1.mp4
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
  notified_until_done a2.mp4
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
  notified_until_done a3.mp4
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
  local i base staged rebooted
  start28
  rate src 100000
  base=$(counter src)
  import_page r6.html 3
  wait_until 600 ge counter $((base + 10 * MB)) src || fail "取得が進まない"
  for i in 1 2 3; do [ "$(copies "r6-$i.mp4" downloads/)" = 0 ] || { fail "再起動の前に届いていた"; return 1; }; done
  # 一時ファイルの名前の末尾は積んだ順なので、r6-1〜3 に対応する
  as_root
  staged=$(adb shell "find /data/data/$ID -type f -path '*web-stage*' -exec stat -c '%n %s' {} +" | tr -d '\r' | sed 's#.*/##')
  unroot
  adb reboot
  say "再起動（3件とも未完了）。直前の一時ファイル: $(tr '\n' ' ' <<<"$staged")"
  rebooted=$(date +%s)
  command timeout 60 adb wait-for-any-disconnect || true
  command timeout 300 adb wait-for-device
  wait_until 300 booted || fail "起動しない"
  wake
  status_line
  wait_until 120 on_net WIFI || wifi
  rec_start r6
  open_app
  rate src 3000000
  for i in 1 2 3; do done_one "r6-$i.mp4"; done
  check_resumed "$staged" "$rebooted"
  rec_stop r6
  say "PASS 行6 3件を積んで再起動（次の起動で復元）"
}

# 取りかけだった物は持っていた所より後ろから、順番待ちだった物は最初から取る
check_resumed() { # 再起動の直前の「一時ファイル名 大きさ」 再起動の時刻
  local i have from after
  # 再起動の後に始まった要求だけを見る。前の要求は切れた時に遅れて記録される
  after=$(awk -F'\t' -v t="$2" '$1 > t' "$WORK/net.log")
  for i in 1 2 3; do
    have=$(awk -v s="_$i.mp4" 'index($1, s) { print $2 }' <<<"$1")
    from=$(awk -F'\t' -v p="/r6-$i.mp4" '$3 == "src" && $4 == "GET" && $5 == p { print $6, $9 }' <<<"$after" | tr '\n' ';')
    say "r6-$i: 直前の一時ファイル ${have:-無し} bytes、再起動の後の要求: ${from}"
    if [ -n "$have" ] && [ "$have" -gt 0 ]; then
      # 見るのは最初の要求だけ。0 から取り直した後で切れて続きを取っても、続きからにはならない
      awk -F'\t' -v p="/r6-$i.mp4" -v have="$have" '$3 == "src" && $4 == "GET" && $5 == p && (first == "" || $1 + 0 < first) { first = $1 + 0; status = $6; split($9, r, /[=-]/); from = r[3] + 0 } END { exit !(status == 206 && from >= have + 0) }' <<<"$after" ||
        { fail "r6-$i は再起動の後の最初の要求で、持っていた ${have} bytes の後ろから取っていない"; return 1; }
    fi
  done
  [ "$(grep -c . <<<"$1")" = 2 ] || { fail "再起動の直前に取りかけが2件ではない"; return 1; }
}

r7_hls() {
  local a b state
  start28
  rate src 700000
  import_page h.html 1
  wait_until 300 grep -qE "GET[[:space:]]/h/h5\.ts[[:space:]]200" "$WORK/net.log" || fail "HLS が進まない"
  rec_start r7
  swipe_away
  status_line
  cat "$WORK"/pages/h/h{0..29}.ts > "$WORK/media/h.ts"
  notified_until_done h.ts
  done_one h.ts "$WORK/media/h.ts"
  say "画面を開かないうちに完了（継続）"
  rec_stop r7
  adb shell cmd media_session volume --stream 3 --set 0 >/dev/null
  say "メディア音量 0"
  open_app
  tap '写真(\s.*)?'
  tap 'h\.ts(\s.*)?'
  sleep 10
  rec_start r7-play
  a=$(frame); state=$(playback); sleep 10; b=$(frame)
  rec_stop r7-play
  say "再生の状態: ${state:-取れない}。10秒の前後の画面: ${a:0:16} → ${b:0:16}"
  absent '再生できませんでした' 5
  grep -qE 'state=(PLAYING\(3\)|3),' <<<"$state" || { fail "再生中になっていない"; return 1; }
  [ "$a" != "$b" ] || { fail "画面が進まない"; return 1; }
  say "PASS 行7 HLS の取得中にタスク一覧から消して再生"
}
# 再生中の画面は読み上げの木が取れないので、OS が持つ再生の状態と画面の絵の変化で見る。素材は時刻が動く絵
frame() { adb exec-out screencap -p | sha256sum | cut -d' ' -f1; }
playback() { adb shell dumpsys media_session | tr -d '\r' | grep -A25 "package=$ID" | grep -m1 -oE 'state=PlaybackState \{state=[^,]+, position=[0-9]+' | sed 's/^state=PlaybackState {//; s/$/,/'; }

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
  # 失敗が出ない版は、欠けたまま完了にしている。届いた大きさを残す
  if ! wait_until 300 ui_has '失敗'; then
    say "失敗は出ない。R2 の h2.ts は $(size_of h2.ts) bytes（元は $(stat -c %s "$WORK/media/h2.ts") bytes）"
    # この版は次の操作で落ちて録画を取り出せないので、直す前の画面の証跡はここで残す
    rec_stop r11-no-fail
    adb exec-out screencap -p > "$WORK/video/r11-no-fail.png"
  fi
  failed_then_retry h2.ts
  done_one h2.ts "$WORK/media/h2.ts"
  rec_stop r11
  say "PASS 一時ファイル欠損（HLS）"
}

ui_has() { screen | grep -qF -- "$1"; }
size_of() {
  curl -sf --noproxy '*' -H "$AUTH" "$API/v1/a/folders?prefix=downloads/" | jq -r --arg k "downloads/$1" '[.items[] | select(.key == $k) | .size][0] // 0'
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
  python3 "$FLOWS/netlab.py" "$WORK" >"$WORK/netlab.log" 2>&1 &
  local lab=$!
  # shellcheck disable=SC2064
  trap "kill $lab 2>/dev/null || true" EXIT
  wait_until 30 curl -sf --noproxy '*' -o /dev/null http://127.0.0.1:8790/health || { cat "$WORK/netlab.log"; exit 1; }

  adb wait-for-device
  say "API level $(adb shell getprop ro.build.version.sdk | tr -d '\r')、$(adb shell getprop ro.product.model | tr -d '\r')"
  say "APK sha256 $(sha256sum "$MAIN_APK" | cut -d' ' -f1)"
  adb install -r "$MAIN_APK" >/dev/null
  wifi

  local r
  for r in ${ROWS:-r1_screen_off r2_swipe_fetch r3_swipe_upload r4_airplane r5_force_stop r6_reboot r7_hls r8_paused r9_process_death r10_lost_file r11_lost_hls}; do
    if ! device_alive; then
      say "エミュレータが応答しない。$r から先は流せない"
      printf '%s\tNOT_RUN\n' "$r" >> "$WORK/results.tsv"
      continue
    fi
    ROW=$r
    run_row "$r"
    adb shell 'p=$(pidof screenrecord); [ -z "$p" ] || kill -INT $p' >/dev/null 2>&1 || true
    adb shell cmd connectivity airplane-mode disable >/dev/null || true
  done
  echo "----- 結果"
  cat "$WORK/results.tsv"
  ! grep -qE "FAIL|NOT_RUN" "$WORK/results.tsv"
}

# ---------- エミュレータ本体の停止 ----------
# 本体が落ちた行だけを新しい端末で最初からやり直す。アプリや検収の失敗は、やり直すと隠れるのでそのまま赤にする。
EMU_RETRIES=2
STOP_GRACE=${STOP_GRACE:-30} # 秒。端末が見えなくなってから、終了の番号が書かれるまで待つ長さ
emu_pid() { pgrep -o qemu-system || true; }
# adb が切れただけ・画面が読めないだけを停止と数えないように、処理が無い事と終了の番号の両方を見る
emulator_gone() {
  local i
  [ -n "${EMU_PID:-}" ] || return 1
  for ((i = 0; i <= STOP_GRACE; i++)); do
    if ! kill -0 "$EMU_PID" 2>/dev/null && [ -s "$EMULATOR_EXIT" ]; then return 0; fi
    if device_alive; then return 1; fi
    sleep 1
  done
  return 1
}
# 落ちた行の後始末の間に本体が止まっても、行の失敗の理由にはしない。行が落ちた直後の状態を残す
on_row_fail() { if emulator_gone; then : > "$WORK/emulator.stopped"; fi; }
stopped_by_emulator() {
  if grep -q FAIL "$WORK/results.tsv"; then [ -e "$WORK/emulator.stopped" ]; else emulator_gone; fi
}

launch_emulator() {
  # shellcheck disable=SC2086
  "$ANDROID_HOME/emulator/emulator" -port 5554 -avd test $EMULATOR_OPTIONS -wipe-data
}
# 前の端末のデータを消して起動する。起動の待ちと動きの停止は、1台目を起こす action と同じ
boot_emulator() {
  rm -f "$EMULATOR_EXIT"
  rm -rf "${ANDROID_AVD_HOME:-$HOME/.android/avd}"/test.avd/*.lock
  { launch_emulator && echo 0 > "$EMULATOR_EXIT" || echo $? > "$EMULATOR_EXIT"; } </dev/null >> "$WORK/emulator.log" 2>&1 &
  sleep 5
  EMU_PID=$(emu_pid)
  local end=$((SECONDS + 600)) k
  until [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; do
    [ "$SECONDS" -lt "$end" ] && [ ! -s "$EMULATOR_EXIT" ] || return 1
    sleep 2
  done
  adb shell input keyevent 82
  for k in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global "$k" 0.0; done
}
# 前の回に届いた物が残ると、同じ中身の重複や「操作の前に送り終えていた」になるので、R2 も作り直す
reset_worker() {
  pkill -f 'wrangler.*--port 8787' || true
  pkill -x workerd || true
  local end=$((SECONDS + 30))
  while curl -s --noproxy '*' -o /dev/null "$API/health"; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 1; done
  rm -rf "$WORK/state"
  bash "$HERE/prepare.sh" "$HERE/.." "$WORK"
}

run28() {
  WORK=$2
  mkdir -p "$WORK"
  : > "$WORK/facts.tsv"
  : > "$WORK/emulator.tsv"
  make_media28
  EMU_PID=$(emu_pid)
  local stops=0 st code
  while :; do
    say "$((stops + 1)) 回目。エミュレータの処理の番号は ${EMU_PID:-不明}"
    rm -f "$WORK/emulator.stopped"
    : > "$WORK/results.tsv"
    set +e
    (set -euo pipefail; main28 "$@")
    st=$?
    set -e
    [ "$st" -ne 0 ] || break
    # 行が2つ以上ある時にやり直すと、先にアプリの失敗で落ちた行まで流し直す
    [ "$(wc -w <<<"${ROWS:-}")" -eq 1 ] && stopped_by_emulator || break
    stops=$((stops + 1))
    code=$(cat "$EMULATOR_EXIT")
    say "エミュレータ本体が止まった（処理 $EMU_PID は無い、終了の番号 ${code}）"
    printf 'エミュレータ本体の停止（%s 回目）\t終了の番号 %s\n' "$stops" "$code" >> "$WORK/emulator.tsv"
    [ "$stops" -le "$EMU_RETRIES" ] || { say "やり直しは $EMU_RETRIES 回まで。赤にする"; break; }
    say "$ROWS を新しいエミュレータで最初からやり直す（$stops 回目のやり直し）"
    echo "::warning title=エミュレータ本体の停止::$ROWS をやり直す（$stops 回目、終了の番号 ${code}）"
    reset_worker || { say "NG: 手元の Worker を作り直せない"; break; }
    boot_emulator || say "新しいエミュレータが起動しない"
  done
  printf 'やり直し\t%s 回\n' "$((stops < EMU_RETRIES ? stops : EMU_RETRIES))" >> "$WORK/emulator.tsv"
  cat "$WORK/emulator.tsv" | tee -a "$WORK/results.tsv"
  return "$st"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  run28 "$@"
fi
