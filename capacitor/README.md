# Ionic React + Capacitor 8.6 PoC

#230/D1〜D6 を確かめる試作。main へ入れず、PoC 統合枝 `devin/230-capacitor-base` へ入れる。applicationId は Flutter 版と同じ `app.r2gallery` で、移行時に上書き更新できる形を確かめる。

## 手元検査

```sh
cd capacitor
npm ci
npm run build
```

Kotlin/JVM の根拠試験はこの枝にある `poc/d2`・`poc/d4`・`poc/d5` を使う。kotlinc 2.1.21 と JDK が要る。

```sh
cd capacitor/poc/d2
sh run-jvm-tests.sh
cd ../d4
sh run-jvm-tests.sh
cd ../d5
sh run-jvm-tests.sh
```

Android のビルドは JDK 21 と Android SDK が要る。

```sh
cd capacitor/android
./gradlew --no-daemon :app:assembleDebug
```
