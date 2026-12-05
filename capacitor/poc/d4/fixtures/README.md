# Flutter `.bin` interoperability fixture

`flutter-cryptography-2.9.0.bin` は Dart SDK 3.12.2 + cryptography 2.9.0 で作った `.bin` である。平文は `byte[i] = i * 19` の 8,193 byte、DEKは `byte[i] = i`、IVは `byte[i] = i * 7 + 2` で、Flutter 版と同じく `iv12 | cipherText | mac16` の順で書いた。

作成時の検証: 同じ平文を Kotlin/JVM の AES-256-GCM で暗号化した `/tmp/r2interop/kotlin.bin` を Dart 側で復号し、`DART-INTEROP decryptKotlin=true wroteDartBin=true` を確認した。
