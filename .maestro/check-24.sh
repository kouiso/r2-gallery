#!/usr/bin/env bash
# 復帰・失敗時の動きを確かめる（#24）。位置の保持、期限切れの署名 URL、圏外、
# ライブラリの切り替え、再ロック。先に手元の Worker（URL_TTL_SECONDS=180）と中継が動いている事。
# 使い方: check-24.sh <plain の APK> <版の名前> <作業ディレクトリ> <strict|record>
# strict は期待と違えば終了コード 1。record は変更前の版の記録用で、落とさない。
set -euo pipefail

APK=$1
NAME=$2
WORK=$3
STRICT=$4
# shellcheck source=measure/device.sh
. "$(dirname "$0")/measure/device.sh"
use_app "$ID" "$NAME"
OUT=$WORK/check-$NAME.tsv
FAILED=0
LOCK_PIN=1234

screen() { { maestro hierarchy 2>/dev/null || true; } | python3 "$MEASURE_DIR/ui.py" "$@"; }

result() { # $1=項目 $2=OK|NG|INFO $3=見えた事
  printf '%s\t%s\t%s\t%s\n' "$NAME" "$1" "$2" "$3" | tee -a "$OUT"
  if [ "$2" = NG ] && [ "$STRICT" = strict ]; then FAILED=1; fi
}

judge() { # $1=項目 $2=見えた事 $3...=条件
  local item=$1 seen=$2
  shift 2
  if "$@"; then result "$item" OK "$seen"; else result "$item" NG "$seen"; fi
}

# 一覧の位置が同じ。画面の読み取りに失敗した時は、位置の違いと分けて書く
judge_position() { # $1=項目 $2=基準 $3=今
  if [ -z "$2" ] || [ -z "$3" ]; then
    result "$1" NG "画面の項目が読めない（基準: ${2:-なし} / 今: ${3:-なし}）"
  else
    judge "$1" "$3" same_names "$2" "$3"
  fi
}

# 画面に出るまで待つ。画面の読み取りが 1 回数秒かかるので、間は空けない
see() { # $1=正規表現 $2=上限秒
  local end=$((SECONDS + ${2:-60}))
  while ((SECONDS < end)); do
    if screen has "$1"; then return 0; fi
  done
  return 1
}

tap() { # $1=正規表現
  local xy
  see "$1" 60 || return 1
  xy=$(screen center "$1") || return 1
  # shellcheck disable=SC2086
  adb shell input tap $xy
}

swipe_up() { adb shell input swipe 540 1800 540 700 400; }

open_photos() {
  # 画面ロックの無い端末では案内が出るので閉じる
  if see '(ロックなしで続ける|写真(\s.*)?)' 60 && screen has 'ロックなしで続ける'; then tap 'ロックなしで続ける'; fi
  tap '写真(\s.*)?'
  see 'seed-.*' 60
}

# 短い復帰で署名の期限まで何秒残っていたかと、復帰の後に出た要求の種類・件数・時刻。
# 期限は worker/src/lib/sign.ts と同じ式で、この回の最初の一覧の要求の時刻から出す（URL と署名は出さない）
short_resume_record() {
  local ttl
  ttl=$(sed -n 's/^URL_TTL_SECONDS = "\([0-9]*\)".*/\1/p' "$(dirname "$0")/wrangler.maestro.toml")
  awk -F'\t' -v start="$RUN_START" -v since="$SINCE" -v ttl="$ttl" '
    $1 >= start && $3 ~ /^\/v1\/[^\/]+\/folders$/ && !first { first = $1 }
    $1 >= since && !($5 in seen) {
      seen[$5] = 1
      if ($3 == "/v1/libraries") k = "libs"
      else if ($3 ~ /^\/v1\/[^\/]+\/folders$/) k = "folders"
      else if ($3 ~ /^\/(t|m|v)\//) k = "media"
      else k = "other"
      n[k]++
      if (k == "libs" || k == "folders") at = at sprintf(" %s+%.1fs", k, ($1 - since) / 1000)
    }
    END {
      left = first ? int((int(first / 1000 / ttl) + 2) * ttl - since / 1000) : "?"
      printf "ttl=%s left=%ss libs=%d folders=%d media=%d other=%d%s", ttl, left, n["libs"], n["folders"], n["media"], n["other"], at
    }
  ' "$WORK/proxy.tsv"
}

connect_device
adb uninstall "$ID" >/dev/null 2>&1 || true
adb install -r "$APK" >/dev/null
: >"$OUT"
SINCE=0
RUN_START=$(now_ms)

launch
open_photos || { echo "::error::写真の一覧が出ません: $(screen texts)"; exit 1; }
for _ in 1 2 3 4 5 6; do swipe_up; done
sleep 3
top=$(screen names)
result scroll INFO "$top"

# 短い復帰: 位置が変わらず、一覧を取り直さない
home
sleep 5
launch
sleep 8
now=$(screen names)
judge_position short-resume-position "$top" "$now"
# 一覧とライブラリを取り直していない事を、中継を通った要求の数で見る
req=$(requests)
judge short-resume-no-full-reload "$req" grep -q 'libs=0 folders=0' <<<"$req"
result short-resume-record INFO "$(short_resume_record)"

# 署名 URL の期限（この確認では 180〜360 秒）を越えた復帰
home
sleep 370
launch
sleep 10
now=$(screen names)
judge_position expired-resume-position "$top" "$now"
result expired-resume-events INFO "$(perf_lines | grep -E '"ev":"(resume|resign.done|page.ask)"' | tr '\n' ' ')"
result expired-resume-requests INFO "$(requests)"
# 復帰の後にまだ読んでいないサムネを出し、断られた（401/403）数を数える
SINCE=$(now_ms)
for _ in 1 2 3 4; do swipe_up; done
sleep 8
req=$(requests)
judge expired-scroll-thumbnails "$req" loaded_ok "$req"
# 端の行は下の帯に隠れて押せないことがあるので、真ん中の写真を開く
target=$(screen names | tr ' ' '\n' | grep '\.jpg$' | awk '{ a[NR] = $0 } END { print a[int((NR + 1) / 2)] }')
SINCE=$(now_ms)
tap "${target//./\\.}.*"
sleep 8
req=$(requests)
judge expired-open-item "$target $req" loaded_ok "$req"
adb shell input keyevent KEYCODE_BACK
see 'seed-.*' 30 || true
top=$(screen names)

# 圏外で戻る: 出ていた一覧が残る
home
touch "$WORK/offline"
adb shell svc wifi disable
adb shell svc data disable
sleep 5
launch
sleep 10
now=$(screen names)
judge_position offline-resume-keeps-list "$top" "$now"
result offline-resume-screen INFO "$(screen texts)"

# 圏外で起動し直す: 控えの一覧が出て、落ちない
adb shell am force-stop "$ID"
launch
sleep 3
if screen has 'ロックなしで続ける'; then tap 'ロックなしで続ける'; fi
tap '写真(\s.*)?' || true
sleep 5
now=$(screen names)
judge offline-cold-shows-cached-list "${now:-なし}" [ -n "$now" ]
result offline-cold-screen INFO "$(screen texts)"
# ここまでに一覧の取得は失敗している（帯が出ている）。下の間隔はここから数える
offline_failed_at=$SECONDS
result offline-cold-events INFO "$(perf_lines | grep -E '"ev":"(libs.cached|grid.cached|libs.net)"' | tr '\n' ' ')"
alive=$(adb shell pidof "$ID" | tr -d '\r' || true)
judge offline-no-crash "pid=$alive" [ -n "$alive" ]

# 回線が戻った後。アプリは一覧の取得に失敗してから 30 秒は取り直さないので、越えてから戻す
while ((SECONDS - offline_failed_at < 35)); do sleep 1; done
rm -f "$WORK/offline"
adb shell svc wifi enable
adb shell svc data enable
home
sleep 5
launch
sleep 15
now=$(screen names)
texts=$(screen texts)
req=$(requests)
judge online-again "$req / $now" recovered "$req" "$now" "$texts"

# ライブラリの切り替え。前の段の圏外の影響を残さないよう、起動し直してから
switch_lib() { # $1=行き先 $2=今の名前（切り替えが一覧の中にある版は、先に開く）
  screen has "$1" || tap "$2" || true
  tap "$1" || true
}
adb shell am force-stop "$ID"
launch
sleep 5
if screen has 'ロックなしで続ける'; then tap 'ロックなしで続ける'; fi
tap '写真(\s.*)?' || true
see 'seed-.*' 60 || true
switch_lib '.*読み取り専用B' '.*書けるA.*'
see 'b-001\.jpg.*' 30 || true
now=$(screen names)
judge library-switch-to-b "$now" [ "$now" = 'b-001.jpg b-002.jpg b-003.jpg' ]
switch_lib '.*書けるA' '.*読み取り専用B.*'
see 'seed-.*' 30 || true
now=$(screen names)
judge library-switch-back "$now" [ "${now#seed-}" != "$now" ]

# 再ロック: 端末の PIN を付け、猶予 1 分にする。猶予の内はそのまま、越えたら認証して同じ位置へ
if [ "$STRICT" = strict ]; then
  adb shell locksettings set-pin "$LOCK_PIN"
  AUTH='.*(Authentication required|Verify identity|Enter your PIN).*'
  unlock_app() {
    if ! see "$AUTH" 30; then
      result unlock-prompt NG "認証の画面が出ない: $(screen texts)"
      return 0
    fi
    adb shell input text "$LOCK_PIN"
    adb shell input keyevent KEYCODE_ENTER
    sleep 4
  }
  adb shell am force-stop "$ID"
  launch
  see "$AUTH" 30 || true
  texts=$(screen texts)
  judge lock-on-start-hides-list "$texts" auth_hides_list "$texts"
  unlock_app
  tap '設定(\s.*)?'
  tap '再ロックまでの時間.*'
  tap '1分'
  tap '写真(\s.*)?'
  see 'seed-.*' 30 || true
  for _ in 1 2 3 4; do swipe_up; done
  sleep 3
  top=$(screen names)
  home
  sleep 5
  launch
  sleep 6
  now=$(screen names)
  judge_position relock-within-grace "$top" "$now"
  home
  sleep 75
  launch
  see "$AUTH" 30 || true
  texts=$(screen texts)
  judge relock-after-grace "$texts" auth_hides_list "$texts"
  unlock_app
  see 'seed-.*' 30 || true
  now=$(screen names)
  judge_position relock-position-after-unlock "$top" "$now"
  adb shell locksettings clear --old "$LOCK_PIN"
fi

exit "$FAILED"
