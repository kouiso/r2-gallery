import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'private_storage.dart';

/// 小さい文字列KVの抽象。web は localStorage（`r2g.*` キーを従来Web版と共有）、
/// モバイルは flutter_secure_storage（Keychain/Keystore 経由）に分ける。
class Kv {
  static const _secure = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
      synchronizable: false,
    ),
  );

  static Future<String?> get(String key) async {
    if (kIsWeb) {
      final p = await SharedPreferences.getInstance();
      return p.getString(key);
    }
    await PrivateStoragePolicy.shared.prepare();
    return _secure.read(key: key);
  }

  static Future<void> set(String key, String value) async {
    if (kIsWeb) {
      final p = await SharedPreferences.getInstance();
      await p.setString(key, value);
      return;
    }
    await PrivateStoragePolicy.shared.prepare();
    await _secure.write(key: key, value: value);
  }

  static Future<void> remove(String key) async {
    if (kIsWeb) {
      final p = await SharedPreferences.getInstance();
      await p.remove(key);
      return;
    }
    await PrivateStoragePolicy.shared.prepare();
    await _secure.delete(key: key);
  }
}

class Keys {
  static const endpoint = 'r2g.endpoint';
  static const token = 'r2g.token';
  static const pinHash = 'r2g.pin.hash';
  static const pinSalt = 'r2g.pin.salt';
  static const pinLen = 'r2g.pin.len';
  static const pinFailures = 'r2g.pin.fails';
  static const pinLockedUntil = 'r2g.pin.lockedUntil';
  static const deviceLock = 'r2g.deviceLock';
  static const lockGraceMs = 'r2g.lockGraceMs';
  static const library = 'r2g.library';
  // 接続先ごとのライブラリ一覧の控え。起動で回線の答えを待たずに出す（#24 作業A）
  static const libraries = 'r2g.libraries';
  static const webHistory = 'r2g.webHistory';
  static const transferConns = 'r2g.transferConns';

  /// ピッカーを開いた時のライブラリ。アプリが落ちた後の選択は次の起動で拾い直すための控え
  static const pendingPickLib = 'r2g.upload.pendingPickLib';

  /// 失敗の詳しい理由を画面に出すか（#237）。'1' で ON
  static const errorDetails = 'r2g.errorDetails';

  /// '1' の時は Wi‑Fi でだけ転送する。無ければ今まで通りモバイル回線でも動く（#27）
  static const uploadWifiOnly = 'r2g.net.uploadWifiOnly';
  static const downloadWifiOnly = 'r2g.net.downloadWifiOnly';

  /// 画面保護を利用者が OFF にした時だけ '0'。無ければ既定どおり ON。
  static const captureProtection = 'r2g.capture.protection';

  /// Cloudflare Access の確認で Worker が署名した証しと期限。期限が切れたら保護は ON へ戻す。
  static const captureAccessToken = 'r2g.capture.accessToken';
  static const captureAccessExpiresAt = 'r2g.capture.accessExpiresAt';

  /// 保存した証しと結び付いた値。証しを使う間だけ残し、許可を消す時に一緒に消す。
  static const captureAccessState = 'r2g.capture.accessState';

  /// 開いたばかりのブラウザ確認と、その戻りだけを結び付ける値。確かめ終わるまで保存済みの許可とは分ける。
  static const captureAccessPendingState = 'r2g.capture.accessPendingState';
}
