#!/usr/bin/env bash
# エミュレータの中で measure-24 の 1 つの組を流す。
# 使い方: ci.sh <timing|behavior> <中継の遅れ ms> <APK の置き場> <作業ディレクトリ>
set -euo pipefail

MODE=$1
DELAY=$2
APKS=$3
WORK=$4
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
WORKER=http://127.0.0.1:8787
mkdir -p "$WORK"

# 期限切れの確認だけ署名 URL の寿命を縮める（本番の 1 時間を待たないため）
if [ "$MODE" = behavior ]; then
  sed -i 's/^URL_TTL_SECONDS = .*/URL_TTL_SECONDS = "60"/' "$ROOT/.maestro/wrangler.maestro.toml"
  grep -q '^URL_TTL_SECONDS = "60"$' "$ROOT/.maestro/wrangler.maestro.toml"
fi
# 手元の Worker は裏で動き続けるので、終わりに止めないとエミュレータの段が終わらない。
# prepare.sh を別のプロセスグループで流し、グループごと止める
PROXY=
setsid bash "$ROOT/.maestro/prepare.sh" "$ROOT" "$WORK" >/dev/null &
PREPARE=$!
trap 'kill ${PROXY:+"$PROXY"} 2>/dev/null || true; kill -- "-$PREPARE" 2>/dev/null || true' EXIT
wait "$PREPARE"

# 件数の多いライブラリにする（合成の写真 1000 枚）。読み取り専用のライブラリにも 3 枚置く
node "$HERE/seed.mjs" "$WORKER" live-token "$WORK/seed-photo.jpg" 1000
for i in 1 2 3; do
  (cd "$ROOT/worker" && npx wrangler r2 object put "maestro-b/b-00$i.jpg" --file "$WORK/seed-photo.jpg" \
    --local --persist-to "$WORK/state" -c wrangler.maestro.toml >/dev/null)
done

: >"$WORK/proxy.tsv"
node "$HERE/proxy.mjs" 8788 8787 "$DELAY" "$WORK" &
PROXY=$!

status=0
case "$MODE" in
  timing)
    bash "$ROOT/.maestro/measure.sh" "$APKS/before.apk" before "$WORK"
    bash "$ROOT/.maestro/measure.sh" "$APKS/after.apk" after "$WORK"
    echo "=== summary delay=${DELAY}ms"
    python3 "$HERE/summary.py" "$WORK/before.tsv" "$WORK/after.tsv" | sed 's/^/R24SUM\t/'
    sed 's/^/R24ROW\t/' "$WORK/before.tsv" "$WORK/after.tsv"
    ;;
  behavior)
    bash "$ROOT/.maestro/check-24.sh" "$APKS/before.apk" before "$WORK" record || status=$?
    rm -f "$WORK/offline"
    bash "$ROOT/.maestro/check-24.sh" "$APKS/after.apk" after "$WORK" strict || status=$?
    sed 's/^/R24CHK\t/' "$WORK"/check-*.tsv
    ;;
  *)
    echo "不明な指定: $MODE" >&2
    exit 1
    ;;
esac
exit "$status"
