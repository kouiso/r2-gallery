import 'dart:convert';
import 'dart:math';

/// 1回の Worker 呼び出しをアプリと Worker の記録で結ぶ ID。
/// 写真の key や名前を含まない乱数だけにする。
String newTraceId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return base64UrlEncode(bytes).replaceAll('=', '');
}
