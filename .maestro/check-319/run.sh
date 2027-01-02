#!/usr/bin/env bash
# PR #319: 他のアプリに音を取られた後、本人が再生を押して鳴るかを、直す前と後の APK で撮る。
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
say "PR の head: $TARGET / 直す前: $BASE / Android $(adb shell getprop ro.build.version.release | tr -d '\r') API $(adb shell getprop ro.build.version.sdk | tr -d '\r')"
cat "$OUT/apk-sha256.txt" | tee -a "$OUT/evidence.log"

focus() { adb shell dumpsys audio | tr -d '\r' | awk '/Audio Focus stack entries/{f=1;print;next} f&&/^[[:space:]]*$/{exit} f' | cut -c1-220; }
focus_top() { focus | grep 'pack:' | tail -1 | sed -n 's/.*pack: \([^ ]*\).*/\1/p'; }
record() { state "$1"; say "音の権利の一番上: $(focus_top)"; focus | tee -a "$OUT/evidence.log"; }
expect() { # head|base 説明。直す後は鳴って権利がこのアプリに戻る。直す前は記録だけ
  record "$2"
  [ "$1" = head ] || return 0
  playing || ng "$2: 再生していない"
  [ "$(focus_top)" = "$ID" ] || ng "$2: 権利の一番上がこのアプリでない"
}
blocked() { # 説明。割込み中は止まり、権利はこのアプリに無い
  record "$1"
  playing && ng "$1: 止まっていない"
  [ "$(focus_top)" = "$ID" ] && ng "$1: 権利がこのアプリに残っている"
  return 0
}

media() { adb shell cmd media_session dispatch "$1" >/dev/null; }
call_start() { say "着信を入れる: $(adb emu gsm call 5551234 | tr -d '\r' | tr '\n' ' ')"; sleep 6; }
call_end() { # 切れて権利が電話から離れるまで待つ
  say "着信を切る: $(adb emu gsm cancel 5551234 | tr -d '\r' | tr '\n' ' ')"
  no_call
}
no_call() {
  local e=$((SECONDS + 40))
  while [ "$(focus_top)" = com.android.server.telecom ]; do
    [ "$SECONDS" -lt "$e" ] || { ng "着信が切れない"; exit 1; }
    sleep 2
  done
  sleep 3
}

scenario() { # head|base
  local w=$1
  no_call
  prep "$w"
  # ホームへ出ると自動で小窓になるので切り、背面の再生を見る
  adb shell appops set "$ID" PICTURE_IN_PICTURE deny
  open_video; record "$w: 割込み前"

  say "== $w 1. 戻らない割込み（Chrome の動画）→ 画面の再生ボタン =="
  adb shell am start -a android.intent.action.VIEW -d http://127.0.0.1:8899/index.html com.android.chrome >/dev/null; sleep 15
  blocked "$w: Chrome が再生中"
  adb shell am start -W -n "$ID/$ID.MainActivity" >/dev/null; sleep 5
  record "$w: アプリへ戻った直後（押す前）"; shot "$w-1-before-press"
  playing && ng "$w: 戻っただけで再生した"
  tap '再生'; sleep 5
  expect "$w" "$w: 画面の再生を押した後"; shot "$w-2-after-press"
  adb shell am force-stop com.android.chrome; sleep 2

  say "== $w 2. 着信中に再生を2回押す → 切ってから押す =="
  open_video; record "$w: 着信前"
  call_start
  blocked "$w: 着信中"
  tap '再生'; sleep 5; blocked "$w: 着信中に1回目を押した後"; shot "$w-5-ringing-press1"
  tap '再生'; sleep 5; blocked "$w: 着信中に2回目を押した後"; shot "$w-6-ringing-press2"
  call_end
  record "$w: 着信が終わった後（押す前）"
  tap '再生'; sleep 5
  expect "$w" "$w: 着信が終わって画面の再生を押した後"; shot "$w-7-after-call-press"

  say "== $w 3. 一時的な割込み（着信）→ 通知の再生ボタン =="
  open_video; record "$w: 着信前"
  key KEYCODE_HOME; sleep 4
  call_start
  blocked "$w: 着信中"
  call_end
  record "$w: 着信が終わった後（押す前）"
  adb shell cmd statusbar expand-notifications; sleep 3; shot "$w-3-notification-before"
  tap '(Play|再生)'; sleep 5
  expect "$w" "$w: 通知の再生を押した後"; shot "$w-4-notification-after"
  adb shell cmd statusbar collapse; sleep 1

  say "== $w 4. 再生の操作を送り続ける間に着信 =="
  open_video
  media pause; sleep 3; want stopped "$w: 操作の pause が届く"
  media play; sleep 3; want playing "$w: 操作の play が届く"
  adb shell 'i=0; while [ $i -lt 40 ]; do cmd media_session dispatch play; i=$((i+1)); done; echo "sent=$i"' >"$OUT/$w-storm.txt" 2>&1 &
  local storm=$!
  sleep 1
  say "着信を入れる: $(adb emu gsm call 5551234 | tr -d '\r' | tr '\n' ' ')"
  wait "$storm"
  say "$w: 再生の操作の送信 $(tail -1 "$OUT/$w-storm.txt")"
  sleep 5; blocked "$w: 送り続けた後の着信中"; shot "$w-8-storm"
  call_end
}

adb shell am set-debug-app --persistent com.android.chrome
adb shell 'echo "chrome --disable-fre --no-default-browser-check --no-first-run --autoplay-policy=no-user-gesture-required" > /data/local/tmp/chrome-command-line'
scenario base
scenario head

adb logcat -d -s flutter:V AndroidRuntime:E | tail -60 > "$OUT/app.log"
say "RESULT ng=$NG"
exit "$NG"
