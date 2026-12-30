#!/usr/bin/env bash
# 起動と復帰の時間を測る（#24）。先に手元の Worker と中継が動いている事（measure/ci.sh）。
# 使い方: measure.sh <measure の APK> <版の名前> <作業ディレクトリ>
# 環境: RUNS（回数）、IDLE_SECONDS（裏に置く秒数）
set -euo pipefail

APK=$1
NAME=$2
WORK=$3
RUNS=${RUNS:-5}
IDLE_SECONDS=${IDLE_SECONDS:-300}
# shellcheck source=measure/device.sh
. "$(dirname "$0")/measure/device.sh"
OUT=$WORK/$NAME.tsv

connect_device
adb uninstall "$ID" >/dev/null 2>&1 || true
adb install -r "$APK" >/dev/null
: >"$OUT"

row() { # $1=場面 $2=回 $3=備考
  adb logcat -d -v epoch -s flutter:I ActivityTaskManager:I >"$WORK/logcat.txt"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$NAME" "$1" "$2" \
    "$(python3 "$MEASURE_DIR/row.py" "$WORK/am.txt" "$WORK/logcat.txt")" "$(requests)" "$3" | tee -a "$OUT"
}

# 「久しぶりに開く」前の状態（控えとサムネの保存）を作る
launch
wait_event grid.painted 90 || { echo "::error::最初の起動でサムネが出ません"; adb logcat -d -s flutter:V AndroidRuntime:E | tail -60; exit 1; }
wait_quiet 120

for i in $(seq 1 "$RUNS"); do
  adb shell am force-stop "$ID"
  launch
  note=ok
  wait_event grid.painted 60 || note=no-content
  sleep 5
  row cold "$i" "$note"

  home
  sleep "$IDLE_SECONDS"
  before=$(adb shell pidof "$ID" | tr -d '\r' || true)
  launch
  sleep 8
  after=$(adb shell pidof "$ID" | tr -d '\r' || true)
  note=ok
  # OS が裏のプロセスを捨てていたら「短い復帰」ではないので、行に残して見分ける
  [ -n "$before" ] && [ "$before" = "$after" ] || note=process-replaced
  row resume-idle "$i" "$note"

  home
  sleep 5
  adb shell am kill "$ID"
  end=$((SECONDS + 15))
  while [ -n "$(adb shell pidof "$ID" | tr -d '\r' || true)" ] && ((SECONDS < end)); do sleep 0.5; done
  note=ok
  [ -z "$(adb shell pidof "$ID" | tr -d '\r' || true)" ] || note=not-killed
  launch
  wait_event grid.painted 60 || note=no-content
  sleep 5
  row killed "$i" "$note"
done
