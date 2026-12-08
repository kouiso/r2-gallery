# Flutter `.bin` interoperability fixture

`flutter-cryptography-2.9.0.bin` は Dart SDK 3.12.2 + cryptography 2.9.0 で作った `.bin` である。平文は `byte[i] = i * 19` の 8,193 byte、DEKは `byte[i] = i`、IVは `byte[i] = i * 7 + 2` で、Flutter 版と同じく `iv12 | cipherText | mac16` の順で書いた。

## 作り直し方

kotlinc 2.1.21・JDK・Dart SDK 3.12.2 が要る。このディレクトリで次を実行すると、Kotlin/JVM 側の fixture を作り、Dart 側で復号確認してから `flutter-cryptography-2.9.0.bin` を書き直す。

```sh
sh run-fixture-generation.sh
```

確認できること:
- `generate_kotlin_interop.kt` が `plain.bin` と Kotlin/JVM 生成の `kotlin.bin` を作る
- `generate_interop.dart` が Kotlin/JVM 生成の `kotlin.bin` を Dart cryptography 2.9.0 で復号して平文一致を確認する
- 同じ平文から Dart 生成の `flutter-cryptography-2.9.0.bin` を書く
- `../run-jvm-tests.sh` が Dart 生成 fixture を Kotlin/JVM で復号して平文一致を確認する
