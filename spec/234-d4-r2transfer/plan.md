# D4 R2Transfer Kotlin PoC implementation plan

> 実行方法: 子セッション禁止の指示に従い、このセッションが順に実行する。検査を弱めない。引き継いだ実装に対する後追い修正のため、各 test が実装差し戻しを捕まえることは mutation test で確認する。新規の振る舞いは落ちる test から進める。

**Goal:** Issue #234 の端末なしで決められる R2Transfer 要件を Kotlin/JVM の再現可能な証拠として固定する。

**Architecture:** multipart の計画と再開判定を `R2Transfer`、`.bin` の暗号化・復号を `StreamingBin`、台帳を `TransferLedger` に分ける。Dart fixture 生成は `capacitor/poc/d4/fixtures` に閉じ、CI は `capacitor/poc/*/run-jvm-tests.sh` を実行する。

**Tech Stack:** Kotlin 2.1.21, JDK, Dart SDK 3.12.2, cryptography 2.9.0, Capacitor Android。

**Spec:** `spec/234-d4-r2transfer/design.md`

## Global Constraints

- PR の base は `devin/230-capacitor-base`。main へ入れない。
- Issue #234 は実機条件が残るため、この PR では `Closes #234` にしない。
- `.bin` の形式は `iv12 | cipherText | mac16`。
- テストや検査を skip・弱化しない。
- 生成物 `.dart_tool/`・`build/` はコミットしない。

## Review Focus

- part サイズちょうどの入力で空 part が生まれないこと
- 台帳だけが壊れた時に silent resume しないこと
- 認証失敗時に既存の復号出力が消えないこと
- 17MiB強の入力で heap 24MB のまま暗号化できること
- fixture を新規 checkout から再生成できること

---

### Task 1: multipart 台帳の再開判定を硬くする

**Files:**

- Modify: `capacitor/poc/d4/src/main/kotlin/app/r2gallery/poc/d4/R2Transfer.kt`
- Test: `capacitor/poc/d4/src/test/kotlin/app/r2gallery/poc/d4/R2TransferTest.kt`

**Interfaces:**

- Produces: `TransferLedger.read()`, `TransferLedger.write(parts)`, `R2Transfer.pending(size, source)`, `R2Transfer.markUploaded(part, digest, etag)`

- [x] **Step 1: failing tests**

part サイズちょうどの分割、length 不一致、digest 不一致、壊れた台帳行をそれぞれ再送または例外へ戻す assertion を書く。

- [x] **Step 2: verify red**

mutation で digest 比較を外すと `台帳 digest 不一致は再送対象へ戻す` が exit 1 になることを確認する。

- [x] **Step 3: implement**

台帳行の項目数・数値・digest 形を検証し、書込みは一時ファイルから atomic move へ変える。`pending` は source file がある時に digest を実ファイルから再計算する。

- [x] **Step 4: verify green**

Run: `cd capacitor/poc/d4 && sh run-jvm-tests.sh`
Expected: `D4-JVM-TEST PASS ... failurePaths=true`

### Task 2: 認証済み復号だけを最終出力へ置く

**Files:**

- Modify: `capacitor/poc/d4/src/main/kotlin/app/r2gallery/poc/d4/R2Transfer.kt`
- Test: `capacitor/poc/d4/src/test/kotlin/app/r2gallery/poc/d4/R2TransferTest.kt`

**Interfaces:**

- Produces: `StreamingBin.encryptFile(input, output, dek, iv)`, `StreamingBin.decryptFile(input, output, dek)`

- [x] **Step 1: failing tests**

改ざん末尾、12 byte 未満 IV、空入力、既存出力を指定した認証失敗の assertion を書く。

- [x] **Step 2: verify red**

mutation で `doFinal` の認証結果を捨てると小さい復号往復が exit 1 になることを確認する。

- [x] **Step 3: implement**

復号先を `<output>.tmp` にし、`doFinal` 成功後だけ最終出力へ置き換える。失敗時は tmp だけを消す。

- [x] **Step 4: verify green**

Run: `cd capacitor/poc/d4 && sh run-jvm-tests.sh`
Expected: `D4-JVM-TEST PASS ... smallRoundTrip=true ... failurePaths=true`

### Task 3: 17MiB強の暗号化と Dart/Kotlin 相互運用を再現可能にする

**Files:**

- Create: `capacitor/poc/d4/fixtures/generate_kotlin_interop.kt`
- Modify: `capacitor/poc/d4/fixtures/generate_interop.dart`
- Create: `capacitor/poc/d4/fixtures/pubspec.yaml`
- Create: `capacitor/poc/d4/fixtures/run-fixture-generation.sh`
- Modify: `capacitor/poc/d4/fixtures/README.md`
- Test: `capacitor/poc/d4/src/test/kotlin/app/r2gallery/poc/d4/R2TransferTest.kt`

**Interfaces:**

- Consumes: `StreamingBin.decryptFile`
- Produces: `fixtures/flutter-cryptography-2.9.0.bin`, `run-fixture-generation.sh`

- [x] **Step 1: failing tests**

17MiB強の暗号化結果を JCA 参照実装と byte 比較し、`.bin` 全体が一致する assertion を書く。

- [x] **Step 2: implement**

`/tmp` 依存をやめ、fixture の平文・Kotlin 生成 `.bin`・Dart 生成 `.bin` をコミット済み script だけで再生成する。

- [x] **Step 3: verify green**

Run: `cd capacitor/poc/d4/fixtures && sh run-fixture-generation.sh`
Expected: `KOTLIN-INTEROP wrotePlain=true wroteKotlinBin=true` and `DART-INTEROP decryptKotlin=true wroteDartBin=true`

Run: `cd capacitor/poc/d4 && sh run-jvm-tests.sh`
Expected: `D4-JVM-TEST PASS ... largeCipherVerified=true ... dartFixture=true`

### Task 4: Android bridge と CI/文書の整合を取る

**Files:**

- Modify: `capacitor/android/app/src/main/AndroidManifest.xml`
- Modify: `capacitor/android/app/src/main/java/app/r2gallery/MainActivity.kt`
- Modify: `capacitor/README.md`
- Modify: `capacitor/poc/d4/run-jvm-tests.sh`
- Create: `capacitor/scripts/run-poc-tests.mjs`
- Modify: `capacitor/package.json`
- Modify: `.github/workflows/ci.yml`

**Interfaces:**

- Produces: registered `R2TransferPlugin`, INTERNET permission, reproducible version log in `D4-JVM-ENV`, `npm test` からの全 PoC 実行

- [x] **Step 1: verify red**

`capacitor/package.json` の `test` を `npm run build && node scripts/run-poc-tests.mjs` へ先に変え、script 未作成の状態で `npm test` が `MODULE_NOT_FOUND` で失敗することを確認する。

- [x] **Step 2: implement**

plugin を MainActivity で登録し、INTERNET permission を足す。README の Kotlin/JVM PoC 一覧へ d4 を足す。JVM test は head・kotlinc・java version を出力する。`run-poc-tests.mjs` は `poc/*/run-jvm-tests.sh` を列挙して実行し、CI は `npm test` を呼ぶ。

- [x] **Step 3: verify green locally**

Run: `mise exec kotlin@2.1.21 -- npm test`
Expected: vite build pass の後に D2/D4 両方の JVM PASS

- [ ] **Step 4: verify green in CI**

Run: push 後の `capacitor-poc` job
Expected: Kotlin compiler 2.1.21 + Java 21 で `D4-JVM-TEST PASS`
