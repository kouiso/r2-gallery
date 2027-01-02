#!/usr/bin/env bash
# 起動と復帰の時間を測る（#24）。先に手元の Worker と中継が動いている事（measure/ci.sh）。
# 使い方: measure.sh <変更前の measure の APK> <今の版の measure の APK> <作業ディレクトリ>
# 環境: ROUNDS（回数）、IDLE_ROUNDS（裏に置く場面も測る回数）、IDLE_SECONDS（裏に置く秒数）
#
# 2 つの版を別のアプリ id で同じ端末に入れ、回ごとに交互に動かす。端末の速さは時間と共に変わるので、
# 片方を流し切ってからもう片方を流すと、後の版が速く出る。順は 2 回ごとに入れ替える（ABBA）
set -euo pipefail

BEFORE_APK=$1
AFTER_APK=$2
WORK=$3
ROUNDS=${ROUNDS:-20}
IDLE_ROUNDS=${IDLE_ROUNDS:-5}
IDLE_SECONDS=${IDLE_SECONDS:-300}
# shellcheck source=measure/device.sh
. "$(dirname "$0")/measure/device.sh"
OUT=$WORK/rows.tsv
: >"$OUT"

row() { # $1=版 $2=場面 $3=回 $4=備考
  adb logcat -d -v epoch -s flutter:I ActivityTaskManager:I >"$WORK/logcat.txt"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" \
    "$(python3 "$MEASURE_DIR/row.py" "$WORK/am.txt" "$WORK/logcat.txt" "$ID")" "$(requests)" "$4" | tee -a "$OUT"
}

pid() { adb shell pidof "$ID" | tr -d '\r' || true; }

start_and_wait() {
  launch
  wait_event grid.painted 90
}

connect_device
for version in before after; do
  use_app "com.r2gallery.app.$version" "$version"
  adb uninstall "$ID" >/dev/null 2>&1 || true
  apk=$BEFORE_APK
  [ "$version" = before ] || apk=$AFTER_APK
  adb install -r "$apk" >/dev/null
  # 「久しぶりに開く」前の状態（控えとサムネの保存）を作り、数回の起動で端末を温める
  start_and_wait || { echo "::error::最初の起動でサムネが出ません: $version"; adb logcat -d -s flutter:V AndroidRuntime:E | tail -60; exit 1; }
  wait_quiet 120
  for _ in 1 2 3; do
    adb shell am force-stop "$ID"
    start_and_wait || true
    sleep 3
  done
  adb shell am force-stop "$ID"
done

measure_one() { # $1=版 $2=回
  local version=$1 i=$2 note before after end
  use_app "com.r2gallery.app.$version" "$version"

  adb shell am force-stop "$ID"
  note=ok
  start_and_wait || note=no-content
  sleep 5
  row "$version" cold "$i" "$note"

  if ((i <= IDLE_ROUNDS)); then
    home
    sleep "$IDLE_SECONDS"
    before=$(pid)
    launch
    sleep 8
    after=$(pid)
    note=ok
    # OS が裏のプロセスを捨てていたら「短い復帰」ではないので、行に残して見分ける
    [ -n "$before" ] && [ "$before" = "$after" ] || note=process-replaced
    row "$version" resume-idle "$i" "$note"
  fi

  home
  sleep 5
  adb shell am kill "$ID"
  end=$((SECONDS + 15))
  while [ -n "$(pid)" ] && ((SECONDS < end)); do sleep 0.5; done
  note=ok
  [ -z "$(pid)" ] || note=not-killed
  if ! start_and_wait && [ "$note" = ok ]; then note=no-content; fi
  sleep 5
  row "$version" killed "$i" "$note"
  adb shell am force-stop "$ID"
}

for i in $(seq 1 "$ROUNDS"); do
  case $((i % 4)) in
    1 | 0) order="before after" ;;
    *) order="after before" ;;
  esac
  for version in $order; do
    measure_one "$version" "$i"
  done
done
