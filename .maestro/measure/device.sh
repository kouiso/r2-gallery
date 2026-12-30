# measure.sh と check-24.sh が読み込む、端末を動かす共通の部品。
# 呼び出し側が WORK（作業ディレクトリ）を決めておく。
ID=app.r2gallery.verify
ACT=$ID/app.r2gallery.r2_gallery.MainActivity
MEASURE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# 端末の 127.0.0.1:8787 は、ホストの中継（proxy.mjs、8788）へ向ける
connect_device() {
  adb wait-for-device
  adb reverse tcp:8787 tcp:8788
  adb logcat -G 16M
  adb shell svc power stayon true
  adb shell settings put system screen_off_timeout 2147483647
}

now_ms() { date +%s%3N; }

# 起動（または前面へ戻す）。直前のログは捨てる。TotalTime と LaunchState を控える
launch() {
  adb logcat -c
  SINCE=$(now_ms)
  adb shell am start -W -n "$ACT" | tr -d '\r' >"$WORK/am.txt"
}

home() { adb shell input keyevent KEYCODE_HOME; }

perf_lines() { adb logcat -d -s flutter:I | grep -o 'r2g\.perf {.*}' || true; }

# 目印が出るまで待つ。出なければ 1 を返す（合否は呼び出し側が決める）
wait_event() { # $1=ev $2=上限秒
  local end=$((SECONDS + $2))
  while ((SECONDS < end)); do
    if perf_lines | grep -q "\"ev\":\"$1\""; then return 0; fi
    sleep 0.5
  done
  return 1
}

# この起動・復帰の間に中継を通った要求の数
requests() {
  awk -F'\t' -v since="$SINCE" '
    $1 >= since {
      if ($3 == "/v1/libraries") libs++
      else if ($3 ~ /^\/v1\/[^/]+\/folders$/) folders++
      else if ($3 ~ /^\/(t|m|v)\//) media++
      if ($4 ~ /^(401|403)$/) denied++
      if ($4 == "offline") offline++
    }
    END { printf "libs=%d folders=%d media=%d denied=%d offline=%d", libs, folders, media, denied, offline }
  ' "$WORK/proxy.tsv" 2>/dev/null || true
}
