# Ionic React + Capacitor 8.6 PoC

#230 / #231 の D1 を確かめる試作。実機確認が終わるまでは draft PR のままにし、main へ入れない。applicationId は Flutter 版と同じ `app.r2gallery` で、移行時に上書き更新できる形を確かめる。

## 手元検査

```sh
cd capacitor
npm ci
npm test
```

`npm test` は AndroidManifest の INTERNET 権限を確かめる静的 test と、`tsc --noEmit && vite build` を通す。

## Android APK

JDK 21 と Android SDK を入れた端末で次を実行する。

```sh
cd capacitor
npm ci
npm run build
npx cap sync android
cd android
./gradlew :app:assembleDebug
```

`android/gradlew` は `@capacitor/cli` 8.6.0 の android template にある Gradle wrapper を使う。

## この枝でやっていないこと

- 実機での背景再生・画面OFF・ロック画面操作・通知操作・音声フォーカス・PiP・FLAG_SECURE の確認
- Media3 の MediaSession・フォアグラウンドサービス・音声フォーカス制御
- 保存済み暗号化動画を使った確認
- Android APK のビルド確認（この作業環境には Android SDK が無い）

Kotlin/JVM の根拠試験は SBI ごとの枝にある `poc/` を使う。
