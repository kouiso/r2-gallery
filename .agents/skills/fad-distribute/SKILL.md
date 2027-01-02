---
name: fad-distribute
description: Distribute the r2-gallery Flutter release APK through Firebase App Distribution. Merging to main does not ship anything; dispatch the operator-managed r2-flutter-build workflow with distribute=true. Use this to ship a release or to confirm one.
---

# FAD distribution (r2-gallery)

Distribution is manual: merging to `main` ships nothing. Someone has to dispatch the workflow with `distribute=true`.

## How it works

The signing key and the baked worker token live only in a separate operator-managed build
repository, so this repo does not build the APK itself. That repository's `r2-flutter-build` workflow
runs only on `workflow_dispatch`: it has no `schedule` or `push` trigger.

1. Dispatch it with `ref=main` and `distribute=true`. `distribute` defaults to `false`, which builds and tests only.
2. It builds the Flutter release APK (`app-release.apk`, `applicationId com.r2gallery.app`) with
   `--dart-define=R2_BAKED_ENDPOINT/R2_BAKED_TOKEN` from that repository's secrets, so the app connects on
   first launch without asking for a token.
3. The versionCode is `pubspec build base + git rev-list --count --first-parent HEAD`, printed by
   `node tools/build-number.mjs` in the cloned repo and passed as `--build-number`, so every
   release installs as an update and shares the web build's number for the same commit.
4. It uploads to Firebase App Distribution (project `r2-gallery-c0ca`, tester = the owner only) and writes the
   distributed SHA to the `fad-dist-state` branch of that repository. The recipient is set in the workflow itself;
   it does not run `tools/app-distribute.sh`.

The release build is signed with the pinned debug key from `secrets.DEBUG_KEYSTORE_BASE64`
(`android/app/build.gradle.kts` points `release` at the debug signing config). Keep that key so
tester installs keep updating. Do not switch back to `--debug`: a Flutter debug APK runs JIT and is
several times slower than the KMP client was.

The APK is never uploaded as an artifact: the build repository is public and the APK carries the baked token.

The workflow uploads to the Firebase app written in its `FIREBASE_APP_ID`. When the `applicationId` changes,
register the new package in Firebase and check that this value points to it before distributing.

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

## Ship a release

Dispatch `r2-flutter-build` with `ref=main` and `distribute=true`. Any other ref only builds and
tests. It never distributes, so branch builds cannot reach testers.

## Confirm a release

- Find the run you dispatched:
  list the `r2-flutter-build.yml` runs with `event=workflow_dispatch` in the operator-managed build repository.
  `conclusion=success` alone does not prove distribution, because a run without `distribute=true` also succeeds.
  Check that the `Distribute to Firebase App Distribution` step ran; its log prints the FAD release.
- Read `.source-sha` on `fad-dist-state`. It should equal the `main` SHA you shipped.
