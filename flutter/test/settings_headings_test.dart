import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/state/app_state.dart';
import 'package:r2_gallery/src/offline/offline_store.dart' show SecretKv;
import 'package:r2_gallery/src/store/device_auth.dart';
import 'package:r2_gallery/src/store/kv.dart';
import 'package:r2_gallery/src/ui/settings_tab.dart';
import 'package:r2_gallery/src/ui/theme.dart';

class _NoAuth implements DeviceAuth {
  @override
  Future<bool> isAvailable() async => false;
  @override
  Future<bool> verify(String reason) async => false;
}

class _Api extends ApiClient {
  @override
  Future<bool> probe(String endpoint, String token) async => true;
  @override
  Future<List<Library>> libraries() async => const [
    Library(id: 'a', title: 'A'),
    Library(id: 'b', title: 'B'),
  ];
}

/// 非対応環境（Web）の再現。テストは VM なので OfflineStore.supported は true になり、
/// そのままでは「出さない」分岐を通れない
class _NoOfflineApp extends AppState {
  _NoOfflineApp({
    super.api,
    super.deviceAuth,
    super.isWeb,
    super.bakedEndpoint,
    super.bakedToken,
  });
  @override
  bool get offlineSupported => false;
}

/// 読み書きが失敗する保存先（端末の秘密置き場が一時的に使えない場面）
class _BrokenKv implements SecretKv {
  @override
  Future<String?> get(String key) async => throw Exception('storage busy');
  @override
  Future<void> set(String key, String value) async =>
      throw Exception('storage busy');
}

const _upTitle = 'アップロード：Wi‑Fi接続時のみ';
const _downTitle = 'ダウンロード：Wi‑Fi接続時のみ';

SwitchListTile _switch(WidgetTester t, String title) =>
    t.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title));

AppState _mk({bool offline = true, ApiClient? api, bool isWeb = false}) {
  if (!offline) {
    return _NoOfflineApp(
      api: api ?? ApiClient(),
      bakedEndpoint: '',
      bakedToken: '',
      deviceAuth: _NoAuth(),
      isWeb: isWeb,
    );
  }
  return AppState(
    api: api ?? ApiClient(),
    bakedEndpoint: '',
    bakedToken: '',
    deviceAuth: _NoAuth(),
    isWeb: isWeb,
  );
}

Future<void> _pump(WidgetTester t, AppState app,
    {Map<String, String> stored = const {}}) async {
  FlutterSecureStorage.setMockInitialValues({...stored});
  PackageInfo.setMockInitialValues(
    appName: 'R2 Gallery',
    packageName: 'com.r2gallery.app',
    version: '0.4.0',
    buildNumber: '400',
    buildSignature: '',
  );
  t.view.physicalSize = const Size(390, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
      // 実機では親が AppState を聞いて作り直すので、同じ形にする
      body: ListenableBuilder(
          listenable: app, builder: (_, _) => SettingsTab(app: app)),
    ),
    ),
  );
  await t.pumpAndSettle();
}

Finder _heading(String s) => find.widgetWithText(SettingsHeading, s);

void main() {
  testWidgets('設定タブは見出しで区切られ、今ある操作が全部残っている', (t) async {
    await _pump(t, _mk());
    // テストは VM なので OfflineStore.supported が true: オフライン保存の見出しも出る
    for (final h in ['接続', 'ロック', '転送', 'オフライン保存', '不具合の調査', 'このアプリについて']) {
      expect(_heading(h), findsOneWidget, reason: h);
    }
    double y(String s) => t.getTopLeft(_heading(s)).dy;
    expect(y('接続') < y('ロック'), isTrue);
    expect(y('ロック') < y('転送'), isTrue);
    expect(y('転送') < y('オフライン保存'), isTrue);
    expect(y('オフライン保存') < y('不具合の調査'), isTrue);
    expect(y('不具合の調査') < y('このアプリについて'), isTrue);
    for (final s in [
      '画面ロックで保護',
      '開くとき指紋・顔・PINを求めます',
      '再ロックまでの時間',
      '今すぐロック',
      '端末に暗号化して保存中',
      '一覧',
      'オフライン保存をすべて削除',
      'バージョン',
      '0.4.0（400）',
    ]) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
  });

  testWidgets('見出しごとに枠は1つで、行の間は線で区切る', (t) async {
    await _pump(t, _mk());
    // 接続 / ロック / 転送 / オフライン保存 / 不具合の調査 / このアプリについて
    expect(find.byType(SettingsGroup), findsNWidgets(6));
    expect(find.byType(Card), findsNWidgets(6));
    // ロックは3行（PINの行は web だけ #29）→ 線は2本
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('今すぐロック'),
          matching: find.byType(SettingsGroup),
        ),
        matching: find.byType(Divider),
      ),
      findsNWidgets(2),
    );
  });

  testWidgets('端末側の設定に PIN の新設・変更・解除は出ない（#29）', (t) async {
    await _pump(t, _mk());
    expect(find.text('PINを設定'), findsNothing);
    expect(find.text('PINを変更'), findsNothing);
    expect(find.byIcon(Icons.pin_outlined), findsNothing);
  });

  testWidgets('web には PIN の設定・解除の行が残る（端末認証が無いため #29）',
      (t) async {
    await _pump(t, _mk(isWeb: true));
    expect(find.text('PINを設定'), findsOneWidget);
  });

  testWidgets('非対応環境ではオフライン保存の見出しも行も出さない', (t) async {
    await _pump(t, _mk(offline: false));
    expect(_heading('オフライン保存'), findsNothing);
    expect(find.text('端末に暗号化して保存中'), findsNothing);
    expect(find.text('オフライン保存をすべて削除'), findsNothing);
    for (final h in ['接続', 'ロック', 'このアプリについて']) {
      expect(_heading(h), findsOneWidget, reason: h);
    }
  });

  testWidgets('転送の見出しと 2 つのスイッチ', (t) async {
    // 接続していなくても出す
    final app = _mk();
    await _pump(t, app);
    expect(_heading('転送'), findsOneWidget);
    for (final s in [
      _upTitle,
      '写真・動画のアップロードと、取り込んだ物の保存。モバイル回線では待機します',
      _downTitle,
      'ネットからの取り込みとオフライン保存。一覧の表示と再生は制限しません',
    ]) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    expect(_switch(t, _upTitle).value, isFalse);
    expect(_switch(t, _downTitle).value, isFalse);

    await t.tap(find.text(_upTitle));
    await t.pumpAndSettle();
    expect(_switch(t, _upTitle).value, isTrue);
    expect(_switch(t, _downTitle).value, isFalse);
    expect(await Kv.get(Keys.uploadWifiOnly), '1');
    expect(await Kv.get(Keys.downloadWifiOnly), isNull);

    await t.tap(find.text(_upTitle));
    await t.tap(find.text(_downTitle));
    await t.pumpAndSettle();
    expect(await Kv.get(Keys.uploadWifiOnly), '0');
    expect(await Kv.get(Keys.downloadWifiOnly), '1');
    expect(app.netPolicy.downloadWifiOnly, isTrue);
  });

  testWidgets('保存してある値を読んでスイッチに出す', (t) async {
    await _pump(t, _mk(), stored: {Keys.downloadWifiOnly: '1'});
    expect(_switch(t, _upTitle).value, isFalse);
    expect(_switch(t, _downTitle).value, isTrue);
  });

  testWidgets('設定の読み書きに失敗しても画面は壊れず、保存できない事を知らせる', (t) async {
    final app = AppState(
      api: ApiClient(),
      bakedEndpoint: '',
      bakedToken: '',
      deviceAuth: _NoAuth(),
      isWeb: false,
      netSettings: _BrokenKv(),
    );
    await _pump(t, app);
    expect(_switch(t, _upTitle).value, isFalse);
    await t.tap(find.text(_upTitle));
    await t.pumpAndSettle();
    // 使う側に倒れないよう、この起動の間は効かせる
    expect(_switch(t, _upTitle).value, isTrue);
    expect(app.netPolicy.uploadWifiOnly, isTrue);
    expect(find.text('設定を保存できませんでした。アプリを開き直すと元に戻ります'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('web は回線の種類が分からず効かないので、転送の設定を出さない', (t) async {
    await _pump(t, _mk(isWeb: true));
    expect(_heading('転送'), findsNothing);
    expect(find.text(_upTitle), findsNothing);
    expect(find.text(_downTitle), findsNothing);
  });

  testWidgets('接続中は切断が接続の枠に入り、押すと確認のうえ未接続に戻る', (t) async {
    final app = _mk(api: _Api());
    await app.connect('https://w.example', 'tk');
    await _pump(t, app);
    expect(find.text('接続中'), findsOneWidget);
    final group = find.ancestor(
      of: find.text('接続中'),
      matching: find.byType(SettingsGroup),
    );
    expect(
      find.descendant(of: group, matching: find.text('切断')),
      findsOneWidget,
    );
    // 切断は接続のすぐ下で、ロックの見出しより上
    expect(
      t.getTopLeft(find.text('切断')).dy > t.getTopLeft(find.text('接続中')).dy,
      isTrue,
    );
    expect(
      t.getTopLeft(find.text('切断')).dy < t.getTopLeft(_heading('ロック')).dy,
      isTrue,
    );

    await t.tap(find.text('切断'));
    await t.pumpAndSettle();
    expect(find.text('切断しますか？'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, '切断'));
    await t.pumpAndSettle();
    expect(app.connected, isFalse);
    expect(find.text('未接続'), findsOneWidget);
    expect(find.text('切断'), findsNothing);
  });
}
