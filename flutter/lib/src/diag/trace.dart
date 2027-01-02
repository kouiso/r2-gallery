import 'dart:convert';
import 'dart:math';

/// 1回の Worker 呼び出しをアプリと Worker の記録で結ぶ ID。
/// 写真の key や名前を含まない乱数だけにする。
String newTraceId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return base64UrlEncode(bytes).replaceAll('=', '');
}

/// 診断ログへ残せる Worker の失敗種別。`not_in_library: <key>` のように
/// 写真の key を畳んだ値が来ても、種別だけを残して key は落とす。
String safeTraceErrorCode(String raw) {
  final fixed = RegExp(r'^[a-z0-9_]+$');
  if (fixed.hasMatch(raw)) return raw;
  final prefix = raw.split(':').first.trim();
  if (fixed.hasMatch(prefix)) return prefix;
  return 'dynamic_error';
}

/// 診断ログへ残せる Worker の path。アルバムの id は索引から読む自由な文字列で名前も入りうるので、
/// Worker の `tracePath` と同じ `:id` に置き換える。
String safeTracePath(String path) => path.replaceFirstMapped(
    RegExp(r'(/v1/[^/]+/albums/)[^/]+(?=/|$)'), (m) => '${m[1]}:id');
