import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'net_state.dart';

/// 転送を裏でも続けるための端末側の口。テストでは差し替える。
abstract class TransferPlatform {
  /// 動いている転送がある間、フォアグラウンドサービス（通知つき）でプロセスを生かしておく。
  /// [waiting] は Wi‑Fi を待つ件数。通知が「待ち」に変わるので、動いている行が1件でもあれば 0 を渡す。
  Future<void> setKeepAlive(bool active, {int waiting = 0});

  /// 張っている間の件数の変化を通知へ写す。裏からサービスを起動し直すと OS に拒まれ得るので別の口にしている。
  Future<void> updateKeepAlive({required int waiting});

  /// 既定の回線の様子。変わるたびに流す。分からん環境では何も流さない（常に繋がっている扱い）。
  Stream<NetState> get network;
}

bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

class PlatformTransferBridge implements TransferPlatform {
  static const _channel = MethodChannel('com.r2gallery.app/transfer');
  static const _events = EventChannel('com.r2gallery.app/connectivity');

  @override
  Future<void> setKeepAlive(bool active, {int waiting = 0}) => active
      ? _invoke('start', {'waiting': waiting})
      : _invoke('stop');

  @override
  Future<void> updateKeepAlive({required int waiting}) =>
      _invoke('update', {'waiting': waiting});

  Future<void> _invoke(String method, [Map<String, Object>? args]) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // 古い MainActivity の上で動いた時。前面にいる間の転送は今まで通り続く
      debugPrint('transfer keep-alive is not available on this build');
    } on PlatformException catch (e) {
      // Android 12 以降は裏からサービスを始められないことがある。前面に戻れば次の切り替えで張り直す
      debugPrint('transfer keep-alive failed: ${e.code}');
    }
  }

  @override
  Stream<NetState> get network {
    if (!_isAndroid) return const Stream.empty();
    return _events
        .receiveBroadcastStream()
        .map(NetState.fromEvent)
        .where((s) => s != null)
        .cast<NetState>()
        .handleError((Object e) {
      debugPrint('connectivity feed failed: ${e.runtimeType}');
    });
  }
}
