import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('com.r2gallery.app/access');

/// 画面撮影の保護は Android の FLAG_SECURE に依存するため、確認入口も Android だけへ出す。
bool get supportsCaptureAccess =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Cloudflare Access の確認だけは内蔵 WebView へ入れない。
/// Google 系の IdP は埋め込み WebView を断ることがあり、端末のブラウザなら
/// 既存のログインをそのまま使える。
abstract class ExternalBrowser {
  Future<bool> open(String url);
}

class PlatformExternalBrowser implements ExternalBrowser {
  @override
  Future<bool> open(String url) async {
    if (!supportsCaptureAccess) return false;
    try {
      return await _channel.invokeMethod<bool>('openUrl', url) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      debugPrint('openUrl failed: ${e.message}');
      return false;
    }
  }
}
