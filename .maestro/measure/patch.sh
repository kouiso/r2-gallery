#!/usr/bin/env bash
# 確かめ用の APK の下ごしらえ。作業ツリーを書き換えるので、捨てる worktree にだけ当てる。
# 使い方: patch.sh <flutter ディレクトリ> <plain|measure> [アプリ id]
#   plain   … 別のアプリ id（配った版と混ざらん）と、手元の Worker への平文通信だけ
#   measure … 上に加えて、起動を写真タブからにする・ロックの画面を出さない・計測の目印を足す。
#             区間の目印が無い版（変更前）には、同じ所へ同じ目印を足す
set -euo pipefail
FLUTTER_DIR=$1
MODE=$2
APP_ID=${3:-com.r2gallery.app.verify}
HERE=$(cd "$(dirname "$0")" && pwd)

# 置き換えが当たらんまま進むと、違う物を測るので、当たった事を毎回確かめる
swap() { # $1=ファイル $2=元の文字列 $3=置き換え後
  python3 - "$FLUTTER_DIR/$1" "$2" "$3" <<'PY'
import sys
path, old, new = sys.argv[1:4]
text = open(path, encoding='utf-8').read()
if text.count(old) != 1:
    sys.exit(f'置き換え先が1か所ではありません: {path}: {old}')
open(path, 'w', encoding='utf-8').write(text.replace(old, new))
PY
}

# 変更前の版はアプリ id が違うので、その版に書いてある id を読んで置き換える
GRADLE=android/app/build.gradle.kts
found=$(grep -oE 'applicationId = "(com\.r2gallery\.app|app\.r2gallery)"' "$FLUTTER_DIR/$GRADLE" || true)
[ -n "$found" ] || { echo "知らないアプリ id の版です: $GRADLE" >&2; exit 1; }
swap "$GRADLE" "$found" "applicationId = \"$APP_ID\""
swap android/app/src/main/AndroidManifest.xml '<application' '<application android:usesCleartextTraffic="true"'

case "$MODE" in
  plain) ;;
  measure)
    cp "$HERE/probe.dart" "$FLUTTER_DIR/lib/src/diag/measure_probe.dart"
    swap lib/main.dart "import 'src/diag/perf_log.dart';" \
      "import 'src/diag/perf_log.dart';
import 'src/diag/measure_probe.dart';"
    swap lib/main.dart 'PerfLog.watchFrames();' 'PerfLog.watchFrames();
  measureProbe();'
    swap lib/src/ui/home_shell.dart 'widget.initialTab ?? _importTab' 'widget.initialTab ?? HomeShell.photosTab'
    swap lib/src/store/lock_policy.dart 'hasPin || (deviceLockEnabled && !isWeb);' 'false;'
    state=lib/src/state/app_state.dart
    if ! grep -qF "PerfLog.mark('init.read')" "$FLUTTER_DIR/$state"; then
      swap "$state" '    await _loadLockSettings();
    if (intent != _connectionIntent) return;' "    await _loadLockSettings();
    PerfLog.mark('init.read');
    if (intent != _connectionIntent) return;"
      swap "$state" '      libraries = loaded;
      _offlineLibrariesKnown = true;' "      libraries = loaded;
      PerfLog.mark('libs.net', {'n': loaded.length});
      _offlineLibrariesKnown = true;"
      swap "$state" '    showingCached = true;' "    showingCached = true;
    PerfLog.mark('grid.cached', {'n': hit.items.length});"
    fi
    ;;
  *)
    echo "不明な指定: $MODE" >&2
    exit 1
    ;;
esac
