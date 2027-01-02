# measure.sh と check-24.sh が読み込む、端末を動かす共通の部品。
# 呼び出し側が WORK（作業ディレクトリ）を決めておく。

# 動かすアプリを選ぶ。時間の測定は 2 つの版を別の id で並べて入れる
use_app() { # $1=アプリ id $2=版（before は識別子を変える前の版）
  ID=$1
  local activity=com.r2gallery.app.MainActivity
  # Activity のクラス名は版の namespace で決まるので、識別子を変える前の版は別の名前
  if [ "${2:-}" = before ]; then activity=app.r2gallery.r2_gallery.MainActivity; fi
  ACT=$ID/$activity
}
use_app com.r2gallery.app.verify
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

# 中継を通る要求が 5 秒止まるまで待つ（裏の取得が残ったまま次を測らないため）
wait_quiet() { # $1=上限秒
  local end=$((SECONDS + $1)) seen=-1 now
  while ((SECONDS < end)); do
    now=$(wc -l <"$WORK/proxy.tsv")
    [ "$now" = "$seen" ] && return 0
    seen=$now
    sleep 5
  done
  echo "::warning::要求が止まりません"
}

# この起動・復帰の間に中継を通った要求の数。failed は画像・動画の要求のうち中身が返らなかった数
# （401・403 も含む）、apifail は一覧などの要求のうち 200 が返らなかった数。返り切っていない
# （pending の）要求はどちらにも失敗として数える
requests() {
  awk -F'\t' -v since="$SINCE" '
    $1 >= since {
      id = $5 == "" ? "line" NR : $5
      method[id] = $2; path[id] = $3; status[id] = $4
    }
    END {
      for (id in status) {
        p = path[id]; s = status[id]
        if (p ~ /^\/v1\// && s != "200" && s != "201") apifail++
        if (p == "/v1/libraries") libs++
        else if (p ~ /^\/v1\/[^\/]+\/folders$/) folders++
        else if (p ~ /^\/(t|m|v)\//) {
          media++
          if (s !~ /^(200|206|304)$/) failed++
        }
        if (s ~ /^(401|403)$/) denied++
        if (s == "offline") offline++
        if (method[id] == "PUT" && p ~ /\/thumb$/) backfill++
      }
      printf "libs=%d folders=%d media=%d denied=%d offline=%d backfill=%d failed=%d apifail=%d", libs, folders, media, denied, offline, backfill, failed, apifail
    }
  ' "$WORK/proxy.tsv" 2>/dev/null || true
}

# 画像・動画を 1 件以上取りに行き、断られず、全部返った時だけ真。
# 401・403 が無いだけでは、404 や 5xx で絵が出ていなくても通ってしまう
loaded_ok() { # $1=requests の出力
  grep -q ' media=[1-9][0-9]* denied=0 .* failed=0 ' <<<"$1 "
}

# 画面の項目が同じ。どちらかが読めていなければ同じとは言わない
same_names() { # $1=基準 $2=今
  [ -n "$1" ] && [ -n "$2" ] && [ "$1" = "$2" ]
}

# 認証の画面が出ていて、一覧の項目が 1 つも無い。画面が読めていないだけでは合格にしない
auth_hides_list() { # $1=ui.py texts の出力
  grep -Eq '(Authentication required|Verify identity|Enter your PIN)' <<<"$1" &&
    ! grep -Eq '(seed-[0-9a-z-]+\.(jpg|mp4|heic)|b-[0-9]+\.jpg)' <<<"$1"
}

# 回線が戻った後に取り直せた。控えの一覧が出ているだけ（要求が無い）では合格にしない
recovered() { # $1=requests の出力 $2=画面の項目 $3=ui.py texts の出力
  grep -q '^libs=[1-9][0-9]* folders=[1-9][0-9]* ' <<<"$1" && grep -q ' apifail=0$' <<<"$1" &&
    [ -n "$2" ] && ! grep -Eq '(connection errored|再試行)' <<<"$3"
}
