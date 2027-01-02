import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/state/app_state.dart';
import 'package:r2_gallery/src/store/capture_access.dart';
import 'package:r2_gallery/src/store/device_auth.dart';
import 'package:r2_gallery/src/store/kv.dart';
import 'package:r2_gallery/src/store/lock_platform.dart';
import 'package:r2_gallery/main.dart';
import 'package:r2_gallery/src/ui/settings_tab.dart';
import 'package:r2_gallery/src/ui/theme.dart';

class _NoAuth implements DeviceAuth {
  @override
  Future<bool> isAvailable() async => false;
  @override
  Future<bool> verify(String reason) async => false;
}

class _Api extends ApiClient {
  int verifyCalls = 0;
  String? lastState;
  Object? verifyError;

  /// 次の1回だけ、答えを試験の側から好きな時に返す。遅れて届く応答を作るため。
  Completer<int>? nextAnswer;
  int expiresAt = DateTime.now().millisecondsSinceEpoch + 600000;

  @override
  Future<List<Library>> libraries() async => const [];

  @override
  Future<bool> probe(String endpoint, String token) async => true;

  @override
  Future<ProbeOutcome> probeOutcome(String endpoint, String token) async =>
      const ProbeOutcome.ok();

  @override
  Future<int> verifyCaptureAccess(String jwt, String state) async {
    verifyCalls++;
    lastState = state;
    final answer = nextAnswer;
    if (answer != null) {
      nextAnswer = null;
      return answer.future;
    }
    final err = verifyError;
    if (err != null) throw err;
    return expiresAt;
  }
}

class _Window implements SecureWindow {
  final values = <bool>[];
  @override
  Future<void> setSecure(bool on) async {
    values.add(on);
  }
}

class _Browser implements ExternalBrowser {
  final urls = <String>[];
  bool result = true;
  @override
  Future<bool> open(String url) async {
    urls.add(url);
    return result;
  }
}

AppState _app(
  _Api api, {
  _Browser? browser,
  bool disableCaptureProtection = false,
}) => AppState(
  api: api,
  bakedEndpoint: '',
  bakedToken: '',
  deviceAuth: _NoAuth(),
  isWeb: false,
  externalBrowser: browser ?? _Browser(),
  disableCaptureProtection: disableCaptureProtection,
);

Future<void> _pumpSettings(WidgetTester tester, AppState app) async {
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: app,
          builder: (_, _) => SettingsTab(app: app),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

const captureState = 'abcdefghijklmnopqrstuvwxyzabcdef';

Future<void> seedPendingCaptureState() =>
    Kv.set(Keys.captureAccessPendingState, captureState);

final _permitLink = Uri.parse('r2g://capture-access#token=aaa.bbb.ccc');
final _deniedLink = Uri.parse('r2g://capture-access#error=access_denied');

/// 確かめの失敗の種類。どれでも保護は ON へ倒れる。
const _failures = <String, Object>{
  '403': ApiError(403, 'denied', code: 'access_denied'),
  '401': ApiError(401, 'unauthorized'),
  '404': ApiError(404, 'not found'),
  '503': ApiError(503, 'unavailable'),
  '通信断': ApiError(0, 'network error'),
};

/// 待たずに始まる確かめ直しと端末への書込みを終わらせる。
Future<void> _settle() async {
  for (var i = 0; i < 50; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// 接続先 A で許可を得て、保護を OFF にした所まで進める。
Future<AppState> _offOnA(_Api api) async {
  final app = _app(api);
  addTearDown(app.dispose);
  expect(await app.connect('https://a.example', 'ta'), isNull);
  await seedPendingCaptureState();
  await app.onCaptureAccessLink(_permitLink);
  await app.setCaptureProtectionEnabled(false);
  await _settle();
  expect(app.wantsSecureWindow, isFalse);
  return app;
}

/// 前回の起動で許可を得て OFF にした端末を、もう一度起動する。
Future<AppState> _restartedWithOff(_Api api) async {
  FlutterSecureStorage.setMockInitialValues({
    Keys.endpoint: 'https://a.example',
    Keys.token: 'ta',
    Keys.captureProtection: '0',
    Keys.captureAccessToken: 'aaa.bbb.ccc',
    Keys.captureAccessExpiresAt: '${api.expiresAt}',
    Keys.captureAccessState: captureState,
  });
  final app = _app(api);
  addTearDown(app.dispose);
  await app.init();
  await _settle();
  return app;
}

Future<void> _expectPermitAndOffGone(AppState app) async {
  expect(app.captureAccessActive, isFalse);
  expect(app.captureProtectionEnabled, isTrue);
  expect(await Kv.get(Keys.captureAccessToken), isNull);
  expect(await Kv.get(Keys.captureAccessExpiresAt), isNull);
  expect(await Kv.get(Keys.captureAccessState), isNull);
  expect(await Kv.get(Keys.captureProtection), isNull);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('画面保護は既定ONで、許可が無ければOFFへ変えられない', () async {
    final app = _app(_Api());
    app.locked = true;
    expect(app.captureProtectionEnabled, isTrue);
    expect(app.wantsSecureWindow, isTrue);
    await app.setCaptureProtectionEnabled(false);
    expect(app.captureProtectionEnabled, isTrue);
    expect(app.wantsSecureWindow, isTrue);
  });

  test('端末ロックを使わなくても画面保護は既定ONで効く', () async {
    final app = _app(_Api());
    app.connected = true;
    app.deviceLockProbe = DeviceLockProbe.unavailable;
    expect(app.canLock, isFalse);
    expect(app.captureProtectionEnabled, isTrue);
    expect(app.wantsSecureWindow, isTrue);
  });

  test('検証用に保護を外す印では、許可がなくても窓を保護しない', () {
    final app = _app(_Api(), disableCaptureProtection: true);
    app.connected = true;
    app.captureProtectionEnabled = true;
    expect(app.captureAccessActive, isFalse);
    expect(app.captureProtectionEffective, isFalse);
    expect(app.wantsSecureWindow, isFalse);
  });

  test('許可済みならOFFへ変えられ、FLAG_SECUREの希望が外れる', () async {
    final app = _app(_Api());
    app.locked = true;
    app.captureAccessAllowed = true;
    app.captureAccessExpiresAt = DateTime.now().millisecondsSinceEpoch + 600000;
    await app.setCaptureProtectionEnabled(false);
    expect(app.captureProtectionEnabled, isFalse);
    expect(app.wantsSecureWindow, isFalse);
    expect(await Kv.get(Keys.captureProtection), '0');

    app.captureAccessAllowed = false;
    expect(app.wantsSecureWindow, isTrue, reason: '許可が失われたら保存済みのOFFでも保護へ戻す');
  });

  test('起動の接続復元を待ってからAccessリンクの証しを確かめる', () async {
    FlutterSecureStorage.setMockInitialValues({
      'r2g.endpoint': 'https://w.example',
      'r2g.token': 'tok',
      'r2g.capture.accessPendingState': captureState,
    });
    final api = _Api();
    final app = _app(api);
    final restoring = app.init();

    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=aaa.bbb.ccc'),
    );

    expect(api.verifyCalls, 1);
    expect(app.captureAccessAllowed, isTrue);
    await restoring;
    app.dispose();
  });

  test('Accessリンクの証しはWorkerで確かめてから許可済みにする', () async {
    final api = _Api();
    final app = _app(api);
    app.api.setConnection(const Connection('https://w.example', 'tok'));
    await seedPendingCaptureState();

    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=aaa.bbb.ccc'),
    );

    expect(api.verifyCalls, 1);
    expect(app.captureAccessAllowed, isTrue);
    expect(await Kv.get(Keys.captureAccessToken), 'aaa.bbb.ccc');
  });

  test('許可外のAccessリンクではスイッチを出さず理由を残す', () async {
    final api = _Api()
      ..verifyError = const ApiError(403, 'denied', code: 'access_denied');
    final app = _app(api);
    app.api.setConnection(const Connection('https://w.example', 'tok'));
    await seedPendingCaptureState();

    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=aaa.bbb.ccc'),
    );

    expect(app.captureAccessAllowed, isFalse);
    expect(app.captureAccessError, 'Cloudflare Access で許可されていません');
    expect(await Kv.get(Keys.captureAccessToken), isNull);
  });

  test('署名の無い拒否リンクだけでは既存の許可を消さない', () async {
    final api = _Api();
    final app = _app(api);
    app.api.setConnection(const Connection('https://w.example', 'tok'));
    await seedPendingCaptureState();
    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=aaa.bbb.ccc'),
    );
    expect(app.captureAccessAllowed, isTrue);

    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#error=access_denied'),
    );

    expect(api.verifyCalls, 2);
    expect(app.captureAccessAllowed, isTrue);
    expect(await Kv.get(Keys.captureAccessToken), 'aaa.bbb.ccc');
  });

  test('署名の無い偽の証しリンクだけでは既存の許可を消さない', () async {
    final api = _Api();
    final app = _app(api);
    app.api.setConnection(const Connection('https://w.example', 'tok'));
    await seedPendingCaptureState();
    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=aaa.bbb.ccc'),
    );
    expect(app.captureAccessAllowed, isTrue);

    api.verifyError = const ApiError(403, 'bad', code: 'bad_access_token');
    await seedPendingCaptureState();
    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=evil.evil.evil'),
    );

    expect(api.verifyCalls, 2);
    expect(app.captureAccessAllowed, isTrue);
    expect(await Kv.get(Keys.captureAccessToken), 'aaa.bbb.ccc');
  });

  test('ブラウザへ出した state が無い証しは許可にしない', () async {
    final api = _Api();
    final app = _app(api);
    app.api.setConnection(const Connection('https://w.example', 'tok'));

    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=aaa.bbb.ccc'),
    );

    expect(api.verifyCalls, 0);
    expect(app.captureAccessAllowed, isFalse);
    expect(await Kv.get(Keys.captureAccessToken), isNull);
  });

  test('Accessの確認は接続先の capture-policy を外部ブラウザで開く', () async {
    final browser = _Browser();
    final app = _app(_Api(), browser: browser);
    app.api.setConnection(const Connection('https://w.example', 'tok'));

    expect(await app.openCaptureAccess(), isTrue);
    final opened = Uri.parse(browser.urls.single);
    expect(opened.origin, 'https://w.example');
    expect(opened.path, '/access/capture-policy');
    final storedState = await Kv.get(Keys.captureAccessPendingState);
    expect(storedState, isNotNull);
    final rawState = storedState!;
    expect(opened.queryParameters['state_hash'], hash.sha256.convert(utf8.encode(rawState)).toString());
    expect(browser.urls.single.contains(rawState), isFalse);
  });

  testWidgets('未許可ではスイッチを出さず管理行だけを出す', (tester) async {
    final app = _app(_Api());
    app.connected = true;
    await _pumpSettings(tester, app);

    expect(
      find.byKey(const ValueKey('capture-protection-switch')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('capture-access-manage')), findsOneWidget);
  });

  testWidgets('iOSではAndroid専用の保護管理行を出さない', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final app = _app(_Api());
    app.connected = true;
    await _pumpSettings(tester, app);

    expect(find.byKey(const ValueKey('capture-access-manage')), findsNothing);
    expect(
      find.byKey(const ValueKey('capture-protection-switch')),
      findsNothing,
    );
    // widget test の invariant は tearDown より先に走るので、通る経路ではここで戻す
    debugDefaultTargetPlatformOverride = null;
  });

  test('許可の期限が切れるとOFF設定でも保護ONへ戻る', () {
    final app = _app(_Api());
    app.locked = true;
    app.captureAccessAllowed = true;
    app.captureProtectionEnabled = false;
    app.captureAccessExpiresAt = DateTime.now().millisecondsSinceEpoch - 1000;
    expect(app.captureAccessActive, isFalse);
    expect(app.captureProtectionEffective, isTrue);
    expect(app.wantsSecureWindow, isTrue);
  });

  test('閉じている間に期限が切れたOFFは、次の許可へ持ち越さない', () async {
    final api = _Api();
    FlutterSecureStorage.setMockInitialValues({
      Keys.endpoint: 'https://a.example',
      Keys.token: 'ta',
      Keys.captureProtection: '0',
      Keys.captureAccessToken: 'aaa.bbb.ccc',
      Keys.captureAccessExpiresAt:
          '${DateTime.now().millisecondsSinceEpoch - 1000}',
      Keys.captureAccessState: captureState,
    });
    final app = _app(api);
    addTearDown(app.dispose);

    await app.init();
    await _settle();

    expect(app.captureProtectionEnabled, isTrue);
    expect(await Kv.get(Keys.captureAccessToken), isNull);
    expect(await Kv.get(Keys.captureProtection), isNull);

    await seedPendingCaptureState();
    await app.onCaptureAccessLink(_permitLink);

    expect(app.captureAccessActive, isTrue);
    expect(app.captureProtectionEnabled, isTrue);
    expect(app.wantsSecureWindow, isTrue);
  });

  test('前面に置いたまま期限を迎えてもスイッチと保護をONへ戻す', () async {
    final api = _Api()
      ..expiresAt = DateTime.now().millisecondsSinceEpoch + 300;
    final app = _app(api);
    app.locked = true;
    app.api.setConnection(const Connection('https://w.example', 'tok'));
    await seedPendingCaptureState();

    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=aaa.bbb.ccc'),
    );
    await app.setCaptureProtectionEnabled(false);
    expect(app.captureAccessActive, isTrue);
    expect(app.wantsSecureWindow, isFalse);

    await Future<void>.delayed(const Duration(milliseconds: 500));

    expect(app.captureAccessAllowed, isFalse);
    expect(app.captureAccessActive, isFalse);
    expect(app.wantsSecureWindow, isTrue);
    app.dispose();
  });

  testWidgets('スイッチOFFがアプリのFLAG_SECURE要求へそのまま効く', (tester) async {
    final app = _app(_Api());
    final window = _Window();
    app.locked = true;
    app.captureAccessAllowed = true;
    app.captureAccessExpiresAt = DateTime.now().millisecondsSinceEpoch + 600000;
    await tester.pumpWidget(
      R2GalleryApp(app: app, secureWindow: window, listenDeepLinks: false),
    );
    await tester.pump();
    expect(window.values, [true]);

    await app.setCaptureProtectionEnabled(false);
    await tester.pump();
    expect(window.values.last, isFalse);
  });

  testWidgets('許可済みならスイッチを出し、管理行は出さない', (tester) async {
    final app = _app(_Api());
    app.connected = true;
    app.captureAccessAllowed = true;
    app.captureAccessExpiresAt = DateTime.now().millisecondsSinceEpoch + 600000;
    await _pumpSettings(tester, app);

    expect(
      find.byKey(const ValueKey('capture-protection-switch')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('capture-access-manage')), findsNothing);
    expect(find.text('スクリーンショット保護'), findsOneWidget);
  });

  for (final MapEntry(key: label, value: error) in _failures.entries) {
    test('接続先を替えた後の確かめが$labelでも、前の許可とOFFを持ち込まない', () async {
      final api = _Api();
      final app = await _offOnA(api);
      final seen = <bool>[];
      app.addListener(() => seen.add(app.wantsSecureWindow));

      api.verifyError = error;
      expect(await app.saveConnection('https://b.example', 'tb'), isNull);
      await _settle();

      expect(app.wantsSecureWindow, isTrue);
      expect(seen, everyElement(isTrue), reason: '切替の途中も保護を外さない');
      await _expectPermitAndOffGone(app);
    });

    test('起動時の確かめ直しが$labelなら、保存済みのOFFがあっても保護はON', () async {
      final api = _Api()..verifyError = error;
      final app = await _restartedWithOff(api);

      expect(api.verifyCalls, 1);
      expect(app.captureAccessActive, isFalse);
      expect(app.wantsSecureWindow, isTrue);
      expect(app.captureAccessError, isNotNull);
    });

    test('使っている間の確かめ直しが$labelなら保護はONへ戻る', () async {
      final api = _Api();
      final app = await _offOnA(api);

      api.verifyError = error;
      await app.onCaptureAccessLink(_deniedLink);

      expect(app.captureAccessActive, isFalse);
      expect(app.wantsSecureWindow, isTrue);
    });
  }

  test('確かめに失敗しても確認済みにせず、前面へ戻った時に確かめ直す', () async {
    final api = _Api()..verifyError = const ApiError(503, 'unavailable');
    final app = await _restartedWithOff(api);
    expect(app.wantsSecureWindow, isTrue);

    api.verifyError = null;
    await app.onForeground();
    await _settle();

    expect(api.verifyCalls, 2);
    expect(app.captureAccessActive, isTrue);
    expect(app.wantsSecureWindow, isFalse, reason: '許可を確かめられたら端末のOFF設定へ戻す');

    await app.onForeground();
    await _settle();
    expect(api.verifyCalls, 2, reason: '確かめ終えた接続では問い合わせを繰り返さない');
  });

  test('起動時は確かめ終わるまで保護をONにする', () async {
    final answer = Completer<int>();
    final api = _Api()..nextAnswer = answer;
    final app = await _restartedWithOff(api);

    expect(api.verifyCalls, 1);
    expect(app.captureAccessActive, isFalse);
    expect(app.wantsSecureWindow, isTrue);

    answer.complete(api.expiresAt);
    await _settle();
    expect(app.captureAccessActive, isTrue);
    expect(app.wantsSecureWindow, isFalse);
  });

  test('取り消された許可はOFF設定ごと消し、ブラウザで確認中のstateは残す', () async {
    final api = _Api();
    final app = await _offOnA(api);
    await seedPendingCaptureState();

    api.verifyError = const ApiError(403, 'denied', code: 'access_denied');
    await app.onCaptureAccessLink(_deniedLink);
    await _settle();

    await _expectPermitAndOffGone(app);
    expect(await Kv.get(Keys.captureAccessPendingState), captureState);
  });

  test('ペアリングで接続先を替えた時も許可とOFFを消す', () async {
    final api = _Api();
    final app = await _offOnA(api);

    api.verifyError = const ApiError(404, 'not found');
    expect(await app.connect('https://b.example', 'tb'), isNull);
    await _settle();

    expect(app.wantsSecureWindow, isTrue);
    await _expectPermitAndOffGone(app);
  });

  test('切断した時に許可とOFFを消し、繋ぎ直しても保護はON', () async {
    final api = _Api();
    final app = await _offOnA(api);
    await seedPendingCaptureState();

    await app.disconnect();
    await _settle();
    await _expectPermitAndOffGone(app);
    expect(await Kv.get(Keys.captureAccessPendingState), isNull);

    expect(await app.connect('https://a.example', 'ta'), isNull);
    await _settle();
    expect(app.wantsSecureWindow, isTrue);
  });

  for (final existing in [true, false]) {
    test('前の接続先の遅れた成功は捨てる（${existing ? '保存済みの証し' : '届いたばかりの証し'}）', () async {
      final api = _Api();
      final app = await _offOnA(api);
      if (!existing) await seedPendingCaptureState();
      final answer = Completer<int>();
      api.nextAnswer = answer;
      final delayed = app.onCaptureAccessLink(existing ? _deniedLink : _permitLink);
      await _settle();
      expect(api.verifyCalls, 2);

      api.verifyError = const ApiError(404, 'not found');
      expect(await app.saveConnection('https://b.example', 'tb'), isNull);
      await _settle();
      answer.complete(api.expiresAt);
      await delayed;
      await _settle();

      expect(app.wantsSecureWindow, isTrue);
      await _expectPermitAndOffGone(app);
    });
  }

  test('前の接続先の遅れた失敗は、新しい接続先の許可と表示に触れない', () async {
    final api = _Api();
    final app = await _offOnA(api);
    final answer = Completer<int>();
    api.nextAnswer = answer;
    final delayed = app.onCaptureAccessLink(_deniedLink);
    await _settle();

    expect(await app.saveConnection('https://b.example', 'tb'), isNull);
    await _settle();
    await seedPendingCaptureState();
    await app.onCaptureAccessLink(
      Uri.parse('r2g://capture-access#token=bbb.bbb.bbb'),
    );
    answer.completeError(
      const ApiError(403, 'denied', code: 'access_denied'),
    );
    await delayed;
    await _settle();

    expect(app.captureAccessActive, isTrue);
    expect(app.captureAccessError, isNull);
    expect(await Kv.get(Keys.captureAccessToken), 'bbb.bbb.bbb');
  });
}
