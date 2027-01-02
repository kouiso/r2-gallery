#!/usr/bin/env bash
# PR #319: 小窓の × の後と、背景再生のスイッチを切った後の動きを、配布と同じ形の APK で撮る。
# 使い方: run.sh <作業ディレクトリ>（head.apk・base.apk を置いておく）
set -uo pipefail
WORK=$1
OUT=$WORK/out
ID=com.r2gallery.app
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
NG=0
mkdir -p "$OUT"

say() { echo "[$(date -u +%T)] $*" | tee -a "$OUT/evidence.log"; }
ng() { say "NG: $*"; NG=1; }
shot() { adb exec-out screencap -p > "$OUT/$1.png"; say "画像: $1.png"; }
key() { adb shell input keyevent "$1"; }
tree() { timeout -k 5 90 maestro hierarchy 2>/dev/null; }
node() { tree | python3 "$HERE/../check-27/ui.py" "$@"; }
tap() { # 正規表現
  local end=$((SECONDS + 90)) p x y
  until p=$(node "$1"); do
    [ "$SECONDS" -lt "$end" ] || { ng "押す所が無い: $1"; tree | python3 "$HERE/../hierarchy-text.py"; shot "ng-$SECONDS"; return 1; }
    sleep 1
  done
  read -r x y _ <<<"$p"
  adb shell input tap "$x" "$y"
}
flow() { timeout -k 10 300 maestro test "$1" >"$OUT/flow.log" 2>&1 || { cat "$OUT/flow.log"; shot "ng-flow"; ng "flow $1"; }; }

session() { adb shell dumpsys media_session | tr -d '\r' | awk -v p="package=$ID" 'index($0,p){f=1} f&&/state=PlaybackState/{sub(/^ */,"");print substr($0,1,150);exit}'; }
sounding() { # このアプリが音を出している口の数
  adb shell dumpsys audio | tr -d '\r' | grep 'AudioPlaybackConfiguration' | grep "u/pid:$APPUID/" | grep -c 'state:started'
}
playing() { [[ "$(session)" == *PLAYING* ]] && [ "$(sounding)" -gt 0 ]; }
state() { say "$1 | media_session: $(s=$(session); echo "${s:-このアプリのセッションなし}") | 鳴っている音声: $(sounding)"; }
want() { # playing|stopped 説明
  state "$2"
  if playing; then [ "$1" = playing ] || ng "$2: 止まっていない"
  else
    [ "$1" = stopped ] || { ng "$2: 再生していない"; return; }
    [ "$(sounding)" = 0 ] || ng "$2: 音が残っている"
  fi
}
wait_playing() { local e=$((SECONDS + 40)); until playing; do [ "$SECONDS" -lt "$e" ] || { ng "再生が始まらない"; shot "ng-play-$SECONDS"; return 1; }; sleep 1; done; }
pinned() { adb shell am stack list | tr -d '\r' | python3 -c '
import re,sys
b=None
for l in sys.stdin:
    m=re.search(r"bounds=\[(\d+),(\d+)\]\[(\d+),(\d+)\]",l)
    if m and "RootTask" in l: b=m.groups()
    if "mWindowingMode=pinned" in l and b: print(*b); sys.exit(0)
sys.exit(1)'; }

MENU=
open_video() { # どの画面にいても一覧まで戻り、動画を開き直す。× の後は画面が作り直されて最初のタブから始まる
  adb shell am start -W -n "$ID/$ID.MainActivity" 2>&1 | grep -iE 'error|warning' ; sleep 3
  local t p x y end=$((SECONDS + 150))
  while [ "$SECONDS" -lt "$end" ]; do
    t=$(tree)
    at() { p=$(python3 "$HERE/../check-27/ui.py" "$1" <<<"$t"); }
    if at 'seed-long\.mp4(\s.*)?'; then
      read -r x y _ <<<"$p"; adb shell input tap "$x" "$y"; sleep 4
      wait_playing && say "一覧から動画を開いた"; return
    elif at 'ロックなしで続ける' || at '写真(\s.*)?'; then
      read -r x y _ <<<"$p"; adb shell input tap "$x" "$y"; sleep 3
    elif grep -q "com.r2gallery.app/" <<<"$(adb shell dumpsys activity activities | grep -m1 topResumedActivity)"; then
      key KEYCODE_BACK; sleep 2
    else
      adb shell am start -W -n "$ID/$ID.MainActivity" >/dev/null; sleep 3
    fi
  done
  ng "一覧に戻れない"; python3 "$HERE/../hierarchy-text.py" <<<"$t"; shot "ng-list-$SECONDS"; return 1
}
watch_pip() { # 小窓の出入りを細かく追う
  local i
  for i in 1 2 3 4 5 6 7 8; do say "  追跡$i | 小窓: $(pinned || echo なし) | $(session | cut -c1-70) | 鳴っている音声: $(sounding)"; done
}
find_menu() { # 操作バーは再生中だけ隠れる。止めて位置を1度だけ測り、後は同じ位置を押す
  adb shell cmd media_session dispatch pause; sleep 2
  local p
  p=$(node '再生方法') || { adb shell input tap 540 900; sleep 1; p=$(node '再生方法'); } || { ng "再生方法のボタンが無い"; tree | python3 "$HERE/../hierarchy-text.py"; shot ng-menu; return 1; }
  read -r x y _ <<<"$p"; MENU="$x $y"
  say "再生方法の位置: $MENU"
  adb shell cmd media_session dispatch play; wait_playing
}
switch_state() { node 'バックグラウンド再生(\s.*)?' | awk '{print $3}'; }
open_menu() { # 期待する checked 画像名
  local i s=
  for i in 1 2 3 4; do
    adb shell input tap $MENU; sleep 1.5
    s=$(switch_state) && [ -n "$s" ] && break
    adb shell input tap 540 700; sleep 0.9
    adb shell input tap $MENU; sleep 1.5
    s=$(switch_state) && [ -n "$s" ] && break
  done
  say "「バックグラウンド再生」スイッチ: checked=$s（期待 $1）"
  [ "$s" = "$1" ] || ng "スイッチが $1 でない"
  shot "$2"
}
prep() { # APK
  adb uninstall "$ID" >/dev/null 2>&1
  adb install -r "$WORK/$1.apk"
  APPUID=$(adb shell cmd package list packages -U "$ID" | tr -d '\r' | sed -n 's/.*uid://p')
  say "APK: $1 / uid $APPUID"
  flow "$HERE/../01-first-launch.yaml"
  flow "$HERE/open.yaml"
}

adb wait-for-device
adb reverse tcp:8787 tcp:8787
adb reverse tcp:8899 tcp:8899
adb shell settings put global hide_error_dialogs 1
# 小窓のメニュー（×）は数秒で消えるので、利用者補助の設定で長く出す
adb shell settings put secure accessibility_interactive_ui_timeout_ms 60000
adb shell settings put secure accessibility_non_interactive_ui_timeout_ms 60000
adb shell svc power stayon true
# 使わないアプリの裏の処理で端末が遅くなるので止める
for a in com.google.android.youtube com.google.android.apps.photos com.google.android.gm com.google.android.googlequicksearchbox com.google.android.apps.messaging com.google.android.apps.maps; do adb shell pm disable-user --user 0 $a >/dev/null 2>&1; done
sleep 45
say "PR の head: $TARGET / Android $(adb shell getprop ro.build.version.release | tr -d '\r') API $(adb shell getprop ro.build.version.sdk | tr -d '\r')"
cat "$OUT/apk-sha256.txt" | tee -a "$OUT/evidence.log"

say "== 変更前 $BASE の既定値 =="
prep base; open_video; find_menu; open_menu false 00-base-default

say "== PR の head の既定値 =="
prep head; open_video; find_menu; open_menu true 01-head-default

say "== 1. 小窓の × =="
adb logcat -c
tap '小窓で再生(\s.*)?'; sleep 2; shot 02-pip; watch_pip
if ! pinned >/dev/null; then
  say "「小窓で再生」の小窓が続かないので、ホームへ出て自動で入る小窓で見る"
  adb logcat -d -b all | grep -E 'r2gallery|[Pp]ip' | cut -c1-260 | tail -150 > "$OUT/pip-button.log"
  open_video; key KEYCODE_HOME; sleep 2; shot 02-pip-home; watch_pip
fi
pinned >/dev/null && say "小窓になった: $(pinned)" || { ng "小窓にならない"; shot ng-pip; }
want playing "小窓で再生中"
read -r l t r b <<<"$(pinned)"
adb shell input tap $(((l + r) / 2)) $(((t + b) / 2)); sleep 2
shot 02-pip-menu
if p=$(node 'com\.android\.systemui:id/dismiss'); then read -r x y _ <<<"$p"; say "× の位置は画面の部品から: $x $y"
else read -r l t r b <<<"$(pinned)"; x=$((r - 63)); y=$((t + 63)); say "× の位置は小窓の右上から: $x $y"; fi
adb shell input tap "$x" "$y"; sleep 1
if pinned >/dev/null; then ng "× の後も小窓が残る"; else say "小窓は閉じた"; fi
want stopped "× の1秒後"; sleep 6
want stopped "× の7秒後"; shot 03-after-dismiss
adb logcat -d -b all | grep -E 'r2gallery|[Pp]ip' | cut -c1-260 | tail -300 > "$OUT/pip.log"
open_video; open_menu true 04-reopen-after-dismiss
key KEYCODE_BACK; sleep 1

say "== 2. スイッチがオンの対照 =="
# 再生中にホームへ出ると自動で小窓になる。背面だけの動きを見るため、小窓の許可を端末の設定で切る
adb shell appops set "$ID" PICTURE_IN_PICTURE deny; say "小窓の許可を切った"
wait_playing; key KEYCODE_HOME; sleep 1; want playing "オン・ホームの1秒後"; sleep 7; want playing "オン・ホームの8秒後"
adb shell cmd statusbar expand-notifications; sleep 3; shot 05-notification-playing
tap '(Pause|一時停止)'; sleep 2; state "通知の一時停止を押した後"; playing && ng "通知で止まらない"; shot 06-notification-paused
tap '(Play|再生)'; sleep 3; want playing "通知の再生を押した後"
adb shell cmd statusbar collapse; sleep 1
key KEYCODE_SLEEP; sleep 2; want playing "オン・画面オフの2秒後"; sleep 6; want playing "オン・画面オフの8秒後"
say "$(adb shell dumpsys power | tr -d '\r' | grep -m1 mWakefulness=)"
key KEYCODE_WAKEUP; adb shell wm dismiss-keyguard; sleep 2

say "== 3. 別のアプリが音を出した時 =="
adb shell am set-debug-app --persistent com.android.chrome
adb shell 'echo "chrome --disable-fre --no-default-browser-check --no-first-run --autoplay-policy=no-user-gesture-required" > /data/local/tmp/chrome-command-line'
adb shell am start -a android.intent.action.VIEW -d http://127.0.0.1:8899/index.html com.android.chrome >/dev/null; sleep 15
state "Chrome で別の動画を再生"; playing && ng "Chrome の再生で止まらない"
adb shell dumpsys audio | tr -d '\r' | grep -A4 'Audio Focus stack entries' | cut -c1-220 | tee -a "$OUT/evidence.log"
shot 07-chrome
adb shell am force-stop com.android.chrome; key KEYCODE_HOME; sleep 2

say "== 4. スイッチを切った後 =="
open_video; open_menu true 08-before-off
tap 'バックグラウンド再生(\s.*)?'; sleep 2
s=$(switch_state); say "スイッチを押した後: checked=$s（期待 false）"; [ "$s" = false ] || ng "切れていない"
shot 09-switched-off
key KEYCODE_BACK; sleep 1; wait_playing; want playing "オフ・画面を見ている間"
key KEYCODE_HOME; sleep 4; want stopped "オフ・ホームの4秒後"; sleep 6; want stopped "オフ・ホームの10秒後"; shot 10-off-home
open_video; open_menu false 11-reopen-still-off
key KEYCODE_BACK; sleep 1; wait_playing
key KEYCODE_SLEEP; sleep 4; want stopped "オフ・画面オフの4秒後"; sleep 6; want stopped "オフ・画面オフの10秒後"
say "$(adb shell dumpsys power | tr -d '\r' | grep -m1 mWakefulness=)"
key KEYCODE_WAKEUP

adb logcat -d -s flutter:V AndroidRuntime:E | tail -60 > "$OUT/app.log"
say "RESULT ng=$NG"
exit "$NG"
