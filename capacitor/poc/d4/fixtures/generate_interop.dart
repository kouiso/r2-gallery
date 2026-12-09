import 'dart:io';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';

Future<void> main(List<String> args) async {
  final workDir = args.isNotEmpty ? args[0] : 'build/interop';
  final outPath = args.length > 1 ? args[1] : 'flutter-cryptography-2.9.0.bin';
  final key = List<int>.generate(32, (i) => i);
  final plain = File('$workDir/plain.bin').readAsBytesSync();
  final raw = File('$workDir/kotlin.bin').readAsBytesSync();
  final box = SecretBox(
    Uint8List.sublistView(raw, 12, raw.length - 16),
    nonce: Uint8List.sublistView(raw, 0, 12),
    mac: Mac(Uint8List.sublistView(raw, raw.length - 16)),
  );
  final decrypted = await AesGcm.with256bits().decrypt(box, secretKey: SecretKey(key));
  if (!_same(decrypted, plain)) throw StateError('kotlin.bin decrypt mismatch');

  final iv = List<int>.generate(12, (i) => (i * 7 + 2) & 0xff);
  final encrypted = await AesGcm.with256bits().encrypt(plain, secretKey: SecretKey(key), nonce: iv);
  final out = BytesBuilder(copy: false)
    ..add(iv)
    ..add(encrypted.cipherText)
    ..add(encrypted.mac.bytes);
  File(outPath).writeAsBytesSync(out.takeBytes());
  print('DART-INTEROP decryptKotlin=true wroteDartBin=true');
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
