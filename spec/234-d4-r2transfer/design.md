# D4 R2Transfer Kotlin PoC design

## 目的

Issue #234 のうち、端末なしで決められる部分を Kotlin/JVM で固定する。multipart の分割・途中再開・台帳の壊れ方・`.bin` の流し書き暗号化・Flutter 版との相互運用を、実機へ組み込む前に検証可能な形へ揃える。

## スコープ

やること:

- 5MiB 以上の part へ分割し、末尾の端数と part サイズちょうどの境界を正しく扱う
- part ごとの offset・length・etag・digest を台帳へ残し、途中再開では未送信または内容が合わない part だけへ戻す
- 台帳の行・数値・digest の形が壊れていたら黙って再送せず失敗させる
- 台帳は一時ファイルへ書いてから置き換え、書込み途中の電源断で半分だけ残る状態を避ける
- `.bin` を `iv12 | cipherText | mac16` の形で流し書きする
- 復号は認証が終わるまで最終出力へ置かず、失敗時に既存の出力を消さない
- Dart cryptography 2.9.0 との相互運用 fixture を、コミットされた手順だけで再生成できるようにする
- Android 側で bridge が見えるよう plugin を登録し、通信に必要な permission を足す

やらないこと:

- 実ネットワーク multipart、UIDT/dataSync FGS、バックグラウンド継続、HLS 入力、実機での時間・メモリ計測。これらは端末なしでは合格判定できないため、この PR では Issue #234 を閉じない
- 本番 Pages への配信。base は `devin/230-capacitor-base` で、main へは入れない
- 大きな GCM 復号を低 heap で行う経路。Java の復号 stream は認証完了まで平文を解放できないため、配信側の範囲復号は D5 で確かめる

## 設計判断

### multipart 台帳

台帳は TSV で `partNumber / offset / length / etag / digest` を持つ。再開判定は計画した part と台帳の offset・length を比較し、source file が渡されている時は記録済み digest も実ファイルから計算し直す。digest が合わない完了記録は完了とみなさない。台帳が読めない時は、データを壊したまま再送するより失敗させる方が安全なので例外にする。

### `.bin` の書き込みと復号

暗号化は `CipherOutputStream` で流し、先頭に IV 12 byte を置く。復号は一時ファイルへ書き、`doFinal` の認証が通ってから最終出力へ置き換える。認証失敗では一時ファイルだけを消し、上書き前からあった出力は残す。

### Flutter 相互運用

fixture は固定の平文・鍵・IV で作る。Kotlin 側の生成器が `plain.bin` と Kotlin 生成 `.bin` を作り、Dart 側がそれを復号してから Flutter 相当の `.bin` を書く。反対方向は JVM テストがコミット済み fixture を復号して確認する。

## 失敗モード

- part サイズちょうどの入力で空 part を足さないこと
- 台帳の offset/length/digest が実ファイルとずれた時は再送対象へ戻ること
- 壊れた台帳を黙って読み飛ばさないこと
- `.bin` の末尾を改ざんした時は復号が失敗し、平文を残さないこと
- IV が 12 byte 未満または空入力は復号しないこと
- 既存出力への上書きに失敗した時でも、既存出力を壊さないこと
