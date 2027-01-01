#!/usr/bin/env bash
# #28 の検収で配布版を流す時に、検収のスクリプトと流れの識別子を配布版の物へ書き換える。
# CI の作業コピーに当てるだけで commit しない。
# 使い方: use-dist-id.sh <.maestro の場所>
set -euo pipefail
dir=$1
files=("$dir"/check-27.sh "$dir"/check-27/*.yaml "$dir"/common/*.yaml)
# クラス名は applicationId と別の前置きなので先に置き換える
sed -i.orig \
  -e 's#com\.r2gallery\.app\.MainActivity#app.r2gallery.r2_gallery.MainActivity#g' \
  -e 's#com\.r2gallery\.app\.TransferService#app.r2gallery.r2_gallery.TransferService#g' \
  -e 's#com\.r2gallery\.app#app.r2gallery#g' \
  "${files[@]}"
for f in "${files[@]}"; do rm "$f.orig"; done
if grep -n 'com\.r2gallery' "${files[@]}"; then exit 1; fi
