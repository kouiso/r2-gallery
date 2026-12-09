import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/main.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/state/app_state.dart';
import 'package:r2_gallery/src/store/device_auth.dart';
import 'package:r2_gallery/src/store/kv.dart';
import 'package:r2_gallery/src/store/lock_platform.dart';

class _Api extends ApiClient {
  _Api({List<Library>? libs})
    : libs =
          libs ??
          const [
            Library(id: 'rw', title: 'Personal'),
            Library(id: 'ro', title: 'Shared', readOnly: true),
          ];

  final List<Library> libs;
  final folderLibs = <String>[];
  final albumLibs = <String>[];

  @override
  Future<List<Library>> libraries() async => libs;

  @override
  Future<FolderPage> folder(
    String libId, {
    String prefix = '',
    String? cursor,
    bool recursive = false,
    String? sort,
    String? type,
    bool fresh = false,
  }) async {
    folderLibs.add(libId);
    return const FolderPage(items: []);
  }

  @override
  Future<List<Album>> albums(String libId) async {
    albumLibs.add(libId);
    return const [];
  }

  @override
  Future<TrashPage> trashList(String libId, {String? cursor}) async =>
      const TrashPage([], null);
}

class _Window implements SecureWindow {
  @override
  Future<void> setSecure(bool on) async {}
}

class _NoAuth implements DeviceAuth {
  @override
  Future<bool> isAvailable() async => false;
  @override
  Future<bool> verify(String reason) async => false;
}

AppState _app(_Api api) => AppState(
  api: api,
  bakedEndpoint: '',
  bakedToken: '',
  deviceAuth: _NoAuth(),
  isWeb: false,
);

Future<void> _pumpShell(WidgetTester tester, AppState app) async {
  FlutterSecureStorage.setMockInitialValues({
    Keys.deviceLock: '0',
    Keys.endpoint: 'https://w.example',
    Keys.token: 'tk',
  });
  await tester.pumpWidget(
    R2GalleryApp(app: app, secureWindow: _Window(), listenDeepLinks: false),
  );
  await app.init();
  await tester.pumpAndSettle();
}

Finder _tab(String label) =>
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label));

Future<void> _openTab(WidgetTester tester, String label) async {
  await tester.tap(_tab(label));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('題を押してライブラリを選ぶと、写真の一覧がそのライブラリの物に変わる', (tester) async {
    final api = _Api();
    final app = _app(api);
    await _pumpShell(tester, app);
    await _openTab(tester, '写真');

    expect(find.byKey(const ValueKey('libraryMenu')), findsOneWidget);
    expect(api.folderLibs.last, 'rw');

    await tester.tap(find.byKey(const ValueKey('libraryMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shared'));
    await tester.pumpAndSettle();

    expect(app.activeLib, 'ro');
    expect(api.folderLibs.last, 'ro');

    await _openTab(tester, '取り込み');
    expect(find.byKey(const ValueKey('libraryMenu')), findsOneWidget);
  });

  testWidgets('アルバムタブで替えると、アルバム一覧がそのライブラリの物に変わる', (tester) async {
    final api = _Api();
    final app = _app(api);
    await _pumpShell(tester, app);
    await _openTab(tester, 'アルバム');

    expect(api.albumLibs.last, 'rw');
    await tester.tap(find.byKey(const ValueKey('libraryMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shared'));
    await tester.pumpAndSettle();

    expect(app.activeLib, 'ro');
    expect(api.albumLibs.last, 'ro');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('libraryMenu')),
        matching: find.byIcon(Icons.lock),
      ),
      findsOneWidget,
    );
  });

  testWidgets('設定とゴミ箱には切替が出ない', (tester) async {
    final app = _app(_Api());
    await _pumpShell(tester, app);
    await _openTab(tester, 'アルバム');

    await tester.tap(find.widgetWithText(ListTile, 'ゴミ箱'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'ゴミ箱'), findsOneWidget);
    expect(find.byKey(const ValueKey('libraryMenu')), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);

    await _openTab(tester, '設定');
    expect(find.byKey(const ValueKey('libraryMenu')), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    await tester.scrollUntilVisible(find.text('重複・似ている写真を探す'), 200);
    await tester.pumpAndSettle();
    expect(find.textContaining('今のライブラリ（Personal）'), findsOneWidget);
  });

  testWidgets('ライブラリが1つなら名前だけで押せない', (tester) async {
    final app = _app(
      _Api(libs: const [Library(id: 'rw', title: 'Personal')]),
    );
    await _pumpShell(tester, app);
    await _openTab(tester, '写真');

    expect(find.byKey(const ValueKey('libraryTitle')), findsOneWidget);
    expect(find.text('Personal'), findsOneWidget);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
  });

  testWidgets('ライブラリ名が長くても題は1行に収め、切替の印は残る', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = _app(
      _Api(
        libs: const [
          Library(id: 'rw', title: 'とても長い名前のプライベートライブラリ'),
          Library(id: 'ro', title: 'Shared', readOnly: true),
        ],
      ),
    );
    await _pumpShell(tester, app);

    expect(find.byKey(const ValueKey('libraryMenu')), findsOneWidget);
    expect(find.byIcon(Icons.expand_more), findsOneWidget);
  });
}
