import 'package:flutter/foundation.dart';

/// 端末の既定の回線の様子。
@immutable
class NetState {
  const NetState({
    required this.online,
    required this.wifi,
    required this.metered,
    required this.dataSaver,
    this.serviceRunning = false,
  });

  final bool online, wifi, metered, dataSaver;

  /// 転送の前面サービスが張れているか。起動を拒まれた時や時間切れで消えた時は false
  final bool serviceRunning;

  // 回線の種類が分からない環境で、今まで動いていた転送を止めないための値
  static const unknownOnline =
      NetState(online: true, wifi: true, metered: false, dataSaver: false);
  static const offline =
      NetState(online: false, wifi: false, metered: false, dataSaver: false);

  /// EventChannel の値。bool（古い端末側）と Map を読む。読めなければ null
  static NetState? fromEvent(Object? e) {
    if (e is bool) return e ? unknownOnline : offline;
    if (e is! Map) return null;
    final online = e['online'];
    if (online is! bool) return null;
    // 読めない wifi を true にすると Wi‑Fi 限定の行がモバイル回線へ漏れる。
    // metered と dataSaver は待たせる側の条件なので、読めない時は止める根拠にしない
    return NetState(
      online: online,
      wifi: e['wifi'] == true,
      metered: e['metered'] == true,
      dataSaver: e['dataSaver'] == true,
      serviceRunning: e['serviceRunning'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is NetState &&
      other.online == online &&
      other.wifi == wifi &&
      other.metered == metered &&
      other.dataSaver == dataSaver &&
      other.serviceRunning == serviceRunning;

  @override
  int get hashCode =>
      Object.hash(online, wifi, metered, dataSaver, serviceRunning);

  @override
  String toString() => 'NetState(online: $online, wifi: $wifi, '
      'metered: $metered, dataSaver: $dataSaver, '
      'serviceRunning: $serviceRunning)';
}
