# Ionic React + Capacitor への置き換え設計（再構築版）

作成日: 2026-12-05。対象: #230。子 SBI: #231（D1）〜#236（D6）。

この文書は 2026-11-27 に作られて失われた設計書の作り直し。現行 Flutter 版を壊さず、置き換えるかどうかの判断材料をそろえる。置き換える・やめるの決定は持ち主が行う。ここでの「確定」は端末なしで確かめられる範囲。「未確定」は実機確認が要る。

## 方針

- UI と画面遷移は TypeScript（Ionic React）へ寄せる。
- Android OS 依存・暗号・長時間転送・再生は Kotlin の Capacitor plugin へ寄せる。
- Web 版は Ionic React のまま使い、Android だけ Kotlin plugin を足す。iOS は今回の配布対象外。
- Worker / R2 / 署名 URL / 既存の `.bin` 形式は変えない。互換性は Kotlin と JVM 試験で固定する。
- Flutter 版の利用者機能は `doc/feature-parity.md` に全件残し、置き換え後の作り方と確かめ方を1行ずつ決める。落とす機能は作らない。

## D1〜D6 の結論

| 番号 | 論点 | 端末なしの結論 | 実機で残る確認 |
| --- | --- | --- | --- |
| D1 #231 | 動画再生 | 道A（`<video>`+media-session+可視性）と道B（透過 WebView 下の Media3 ExoPlayer）の両方を試作する。道Aは実装が小さいが Android WebView のバックグラウンド/PiP/FLAG_SECURE 制約に弱い。道Bはネイティブ再生として本筋だが bridge と画面合成が重い | バックグラウンド、画面ロック、PiP、FLAG_SECURE、targetSdk 36、復帰時の再生位置 |
| D2 #232 | 秘密情報の移行 | flutter_secure_storage 11.2.0 の形式は JVM で再現できる。RSA/ECB/OAEPPadding は SHA-256 + MGF1 SHA-1 で通り、MGF1 SHA-256 では落ちる。値は Base64(iv12・AES-128-GCM ciphertext・tag16)。8キーの往復は `doc/evidence/ionic-feasibility-20261205/results.json` で確認 | AndroidKeyStore の実鍵で unwrap できるか、端末移行・初期化済み端末で落ちた時の復帰 |
| D3 #233 | 写真選択・メディア権限 | TypeScript 側は UI、Kotlin 側は Photo Picker / MediaStore / 権限とファイル解決。Android 13+ の写真権限と選択済み URI の持ち越しを分ける | 権限の部分許可、再選択、回転、大量選択、SAF/Photo Picker の実機差 |
| D4 #234 | R2Transfer | multipart・台帳・暗号化の流し書きは Kotlin で実装可能。JVM 試験で固定できる。UIDT より dataSync foreground service が本筋。WorkManager だけでは大容量の連続転送を保証できない | 画面OFF、ネットワーク切替、OS に殺された後の再開、500MB級、バッテリー制限 |
| D5 #235 | `/_vault/<token>` | 既存 `.bin` は AES-256-GCM で先頭12byte IV・末尾16byte tag。GCM内部のCTR性質を使い、認証前だが範囲復号はできる。1,010範囲一致と300MiB全体SHA一致を確認済み。Service Worker ではなく Kotlin/Capacitor の HTTP 口で返すのが本筋 | WebView へ見せる時のメモリ、Range 要求の実パターン、平文キャッシュが残らないこと |
| D6 #236 | Web 版との共通化 | Ionic React を単一ソースにし、Android だけ Capacitor plugin を差し込む。Flutter 固有の画面・状態遷移は移植し直す。Worker API は共通 | Android WebView と desktop browser の差、CSP、Service Worker の更新 |

## 画面・機能ごとの割り当て

| 画面/機能 | TypeScript | Kotlin | 根拠 |
| --- | --- | --- | --- |
| 接続・ライブラリ選択・設定 | UI、入力検証、状態表示 | AndroidKeyStore/移行処理 | 画面は React、秘密情報だけ OS 依存 |
| 写真タブ・アルバム・ゴミ箱 | 一覧、仮想スクロール、操作 | MediaStore/ファイル解決が要る場合だけ | Worker API は共通 |
| ビューワー画像 | 表示、ズーム、スワイプ | `/_vault` の復号口 | 画像表示は Web で足りる |
| 動画再生 | 道Aの `<video>` UI | 道Bの ExoPlayer/R2Player | D1 の勝者を実機で決める |
| アップロード・ダウンロード | 進捗表示、台帳画面 | R2Transfer、multipart、FGS | 長時間・OS制約は TypeScript へ置けない |
| オフライン保存 | 目録画面、操作 | `.bin` 暗号化/復号、DEK、範囲復号 | 暗号とファイルは Kotlin で固定 |
| PIN/端末ロック | ロック画面 | Keystore・BiometricPrompt | 生体認証と鍵はネイティブ |
| 終了理由・診断 | 表示/送信導線 | ApplicationExitInfo | Android API 依存 |
| Web 取り込み履歴 | 一覧・再試行UI | 転送実行 | 既存機能を落とさない |

## 移行設計（D2）

現行 Flutter の秘密情報は Android では `shared_prefs/FlutterSecureStorage.xml` にあり、キー名は `VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg_` + 元キー。値は Base64 文字列で、復号すると `iv12 | ciphertext | tag16`。AES-128-GCM 鍵は `FlutterSecureKeyStorage.xml` に Base64 で入り、RSA alias `<package>.FlutterSecureStoragePluginKeyOAEP` で wrap されている。

移行処理は Kotlin で次を行う。

1. RSA alias を `RSA/ECB/OAEPPadding`・SHA-256/MGF1 SHA-1 で unwrap する。
2. AES 鍵を使い、対象キーを読み出して復号する。
3. Capacitor 側の新しい置き場へ平文を一度だけ書く。
4. 完了したキーだけ移行済み台帳へ記録する。
5. 途中で落ちた場合は台帳を見て未完了キーだけやり直す。

対象は少なくとも `r2g.endpoint`、`r2g.token`、`r2g.pin.hash`、`r2g.pin.salt`、`r2g.pin.len`、`r2g.deviceLock`、`r2g.offline.dek`、`r2g.offline.manifest`。必要に応じて `r2g.transferQueue` など全 `r2g.*` を列挙する。

## `.bin` と転送（D4/D5）

- `.bin`: AES-256-GCM。先頭12byte IV、続いて ciphertext、末尾16byte tag。DEK は `r2g.offline.dek`。
- 書き込みは平文をメモリへ載せず、小さい buffer で GCM streaming する。JVM 証拠では heap 24MB・300MiBで成功。
- 範囲復号は GCM 認証を通す前の CTR カウンタ操作。96bit nonce の内部カウンタは `nonce || be32(2 + blockIndex)`。読み出しは UI 用だが、完全性は全体を通常復号する時の GCM tag で別に担保する。
- `/_vault/<token>` は Kotlin 側で token から対象 `.bin` と DEK を解決し、Range ごとに復号して返す。平文ファイルは作らない。
- R2Transfer は multipart part 台帳を端末に持ち、part ごと再開する。暗号化アップロードは stream で part を作る。アプリ内台帳と Worker/R2 の UploadId を両方残す。

## 未確定

- D1 の勝者。実機でしか決まらない。
- AndroidKeyStore の実鍵での unwrap。JVM は疑似 RSA 鍵での証明で、実機とは別。
- Photo Picker / MediaStore の実機差。
- FGS の OS 制限、バッテリー最適化、メーカー差。
- Capacitor 版を同じ applicationId・同じ署名鍵で上書き配布した時の flutter_secure_storage 移行。
- Web 版と Android 版で UI 差分をどこまで許すか。

## 直近の試作

- `capacitor/` に Ionic React + Capacitor 8.6 の骨組みを作る。
- D1/D2/D4/D5 は SBI ごとに別枝・下書き PR。main へ入れない。
- D2/D4/D5 は JVM 試験を先に作り、D1 は UI/ネイティブ合成を実機前提で作る。
