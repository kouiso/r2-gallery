---
name: fad-distribute
description: Distribute the r2-gallery Flutter release APK through Firebase App Distribution. Merging to main ships it automatically via the operator-managed r2-flutter-build lane; use this to confirm a release or to force one.
---

# FAD distribution (r2-gallery)

Distribution is automatic: merge to `main` and it ships. Nobody needs to dispatch anything.

## How it works

The signing key and the baked worker token live only in a separate operator-managed build
repository, so this repo does not build the APK itself. Its `r2-flutter-build` workflow polls
instead, like `r2-web-deploy` does for the web build:

1. Every 30 minutes it reads the `main` SHA and compares it with `.source-sha` on the
   `fad-dist-state` branch of that repository (the last SHA it distributed).
2. When they differ it builds the Flutter release APK (`app-release.apk`, `applicationId com.r2gallery.app`) with
   `--dart-define=R2_BAKED_ENDPOINT/R2_BAKED_TOKEN` from that repository's secrets, so the app connects on
   first launch without asking for a token.
3. The versionCode is `pubspec build base + git rev-list --count --first-parent HEAD`, printed by
   `node tools/build-number.mjs` in the cloned repo and passed as `--build-number`, so every
   release installs as an update and shares the web build's number for the same commit.
4. It uploads to Firebase App Distribution (project `r2-gallery-c0ca`, app
   `com.r2gallery.app`, tester = the owner only, see `ALLOWED_TESTER_SHA256` in `tools/app-distribute.sh`) and writes the
   distributed SHA to `fad-dist-state`.

The release build is signed with the pinned debug key from `secrets.DEBUG_KEYSTORE_BASE64`
(`android/app/build.gradle.kts` points `release` at the debug signing config). Keep that key so
tester installs keep updating. Do not switch back to `--debug`: a Flutter debug APK runs JIT and is
several times slower than the KMP client was.

The APK is never uploaded as an artifact: the build repository is public and the APK carries the baked token.

The lane reads `applicationId` from this repo and looks up the Firebase app with that package name before it
builds. When the ID changes, register the new package in Firebase first, or the lane stops there.

## 新しい ID の版への入れ替え（2026-12）

ID を `app.r2gallery` から `com.r2gallery.app` に変えたので、端末には別のアプリとして入る。サーバー側の写真・
アルバム・共有リンクはそのまま。端末の中の設定だけが移らない。

1. 前の版で、終わっていないアップロードと取り込みを終わらせる。途中の物は新しい版へ移らない
2. FAD の案内から新しい版を入れて開く。接続先は APK に入っているので、一覧まで自動で進む。
   前の版で別の接続先につないでいた時は、`r2g://setup` のリンクでつなぎ直す
3. 一覧が出たら、前の版を消す。両方あると `r2g://setup` のリンクがどちらで開くか選ぶ画面になる。
   オフライン用に保存した物は、新しい版で保存し直す

ロックは端末の画面ロックをそのまま使う。「画面ロックで保護」は既定のオンに、「再ロックまでの時間」は
既定の1時間に戻るので、変えていた時は設定で選び直す。

## Confirm a release

- Find the latest run:
  list the `r2-flutter-build.yml` runs with `event=schedule` in the operator-managed build repository.
  `conclusion=success` means it was distributed. The log prints the FAD release.
- Read `.source-sha` on `fad-dist-state`. It should equal the merged `main` SHA.

## Force a release

Dispatch `r2-flutter-build` with `ref=main` and `distribute=true`. Any other ref only builds and
tests. It never distributes, so branch builds cannot reach testers.
