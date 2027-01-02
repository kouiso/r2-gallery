#!/usr/bin/env bash
# app_links を上げた時に、ペアリングのリンクで確認ダイアログが何回出るかをエミュレータで数える（PR 328 の確認用）。
# 接続先は CI の中の手元の Worker だけ。8787 を接続中の送り先、8788 を同じ Worker を指す「別の送り先」として使う。
# 使い方: evidence-328.sh <APK> <出力ディレクトリ>
set -euo pipefail

APK=$1
OUT=$2
HERE=$(cd "$(dirname "$0")" && pwd)
FLOW=$HERE/evidence-328
PKG=com.r2gallery.app
# & は端末側の shell で切れるので、端末に渡す命令の中で URI を単引用符で囲む
LINK='r2g://setup?endpoint=http%3A%2F%2F127.0.0.1%3A8788&token=live-token'
mkdir -p "$OUT"

adb wait-for-device
adb reverse tcp:8787 tcp:8787
adb reverse tcp:8788 tcp:8787
adb install -r "$APK"

open_link() { adb shell "am start -W -a android.intent.action.VIEW -d '$LINK' $PKG"; }
screen() { maestro hierarchy 2>/dev/null | python3 "$HERE/hierarchy-text.py"; }
rec_start() {
  adb shell screenrecord --time-limit 180 "/sdcard/$1.mp4" &
  REC=$!
  sleep 2
}
rec_stop() {
  adb shell pkill -2 screenrecord || true
  wait "$REC" || true
  sleep 2
  adb pull "/sdcard/$1.mp4" "$OUT/$1.mp4"
}
# 「やめる」を押して、次のダイアログが出て来なくなるまで数える
count_dialogs() {
  local n=0 text
  if ! maestro test "$FLOW/wait-dialog.yaml" >&2; then
    screen >&2
    echo 0
    return
  fi
  while [ "$n" -lt 4 ]; do
    sleep 8
    text=$(screen)
    grep -q '接続先を変更しますか' <<<"$text" || break
    n=$((n + 1))
    adb exec-out screencap -p >"$OUT/$1-dialog$n.png"
    grep -E '接続先' <<<"$text" >&2 || true
    maestro test "$FLOW/tap-cancel.yaml" >&2
  done
  echo "$n"
}
record_result() { printf '%s\t%s\n' "$1" "$2" | tee -a "$OUT/results.tsv"; }

# 1. アプリが終了している時
maestro test "$FLOW/boot.yaml"
adb shell am force-stop "$PKG"
sleep 2
rec_start cold
open_link
record_result "終了中に開く: ダイアログの回数" "$(count_dialogs cold)"
sleep 5
rec_stop cold

# 2. アプリが起動中の時
rec_start warm
open_link
record_result "起動中に開く: ダイアログの回数" "$(count_dialogs warm)"
sleep 5
rec_stop warm

# 3. 「変更する」を押すと送り先が切り替わり、同じリンクでは確認が出なくなる（endpoint と token が届いた証拠）
rec_start switch
open_link
maestro test "$FLOW/wait-dialog.yaml"
maestro test "$FLOW/tap-ok.yaml"
sleep 8
screen | grep -E '接続先を変更しますか|接続できません|書けるA' || true
adb exec-out screencap -p >"$OUT/switch-after.png"
if screen | grep -q '接続先を変更しますか'; then
  record_result "変更するを押した後に残ったダイアログ" yes
  maestro test "$FLOW/tap-cancel.yaml"
else
  record_result "変更するを押した後に残ったダイアログ" no
fi
open_link
sleep 8
if screen | grep -q '接続先を変更しますか'; then
  record_result "切り替えた後に同じリンク: 確認" 出た
else
  record_result "切り替えた後に同じリンク: 確認" 出ない
fi
rec_stop switch
cat "$OUT/results.tsv"
