/// アプリ側の診断行を同じ envelope に寄せる。
/// 集計側は `v`・`src`・`ev`・`at` だけを見れば、perf と exit を同じ入力として扱える。
Map<String, Object?> diagEnvelope(
  String src,
  String ev,
  Map<String, Object?> fields, {
  int? at,
}) {
  final safeFields = Map<String, Object?>.of(fields)
    ..remove('v')
    ..remove('src')
    ..remove('ev')
    ..remove('at');
  return {
    'v': 1,
    'src': src,
    'ev': ev,
    'at': at ?? DateTime.now().millisecondsSinceEpoch,
    ...safeFields,
  };
}
