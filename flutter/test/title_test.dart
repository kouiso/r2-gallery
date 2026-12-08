import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/state/app_state.dart';
import 'package:r2_gallery/src/ui/viewer_screen.dart';

/// worker の代わり。送られた要求を記録し、案・保存の答えを差し替える。
class _Api extends ApiClient {
  final List<String> calls = [];
  final List<Object?> bodies = [];
  Object? suggestError;
  Object? saveError;
  Completer<void>? saveGate;
  String? savedTitle;
  String suggestion = 'AIの案';

  @override
  Future<dynamic> sendJson(
    String method,
    String path, {
    Object? body,
    Map<String, dynamic>? query,
  }) async {
    calls.add('$method $path');
    bodies.add(body);
    if (path.endsWith('/title/suggest')) {
      if (suggestError != null) throw suggestError!;
      return {'key': 'a.jpg', 'title': suggestion};
    }
    if (path.endsWith('/title')) {
      if (saveError != null) throw saveError!;
      await saveGate?.future;
      return {'ok': true, 'title': ?savedTitle};
    }
    return null;
  }
}

class _NoCache extends Fake implements BaseCacheManager {
  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => Stream.error(Exception('no network in tests'));
}

AppState _app(_Api api, {bool readOnly = false}) {
  api.setConnection(
    const Connection('https://fixture.invalid', 'fixture-only'),
  );
  final app = AppState(api: api, bakedEndpoint: '', bakedToken: '');
  app.connected = true;
  app.libraries = [Library(id: 'l', title: 'L', readOnly: readOnly)];
  app.activeLib = 'l';
  return app;
}

Future<void> _openInfo(
  WidgetTester tester,
  AppState app,
  MediaItem item,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: ViewerScreen(
        app: app,
        lib: 'l',
        items: [item],
        imageCacheManager: _NoCache(),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.text('情報'));
  await tester.pumpAndSettle();
}

const _photo = MediaItem(
  key: 'trip/a.jpg',
  type: 'image',
  url: 'https://w.example/m/a',
);

void main() {
  test('title が無ければ key の末尾、あれば title が名前になる', () {
    expect(_photo.name, 'a.jpg');
    final j = {...(_photo.toJson()), 'title': '  海辺  '};
    expect(MediaItem.fromJson(j).name, '海辺');
    expect(MediaItem.fromJson({...j, 'title': '   '}).name, 'a.jpg');
    expect(MediaItem.fromJson(MediaItem.fromJson(j).toJson()).title, '海辺');
  });

  testWidgets('手動で入力して保存でき、情報シートの名前が変わる', (tester) async {
    final api = _Api();
    await _openInfo(tester, _app(api), _photo);
    expect(find.text('a.jpg'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('viewer-edit-title')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('title-field')), '海辺の朝');
    await tester.tap(find.byKey(const ValueKey('title-save')));
    await tester.pumpAndSettle();
    expect(api.calls, ['PUT /v1/l/title']);
    expect(api.bodies.single, {'key': 'trip/a.jpg', 'title': '海辺の朝'});
    expect(find.text('海辺の朝'), findsWidgets);
    // 情報シートを閉じても、上バーの名前が新しくなっている
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();
    expect(find.text('海辺の朝'), findsOneWidget);
    expect(find.text('a.jpg'), findsNothing);
  });

  testWidgets('保存した名前は Worker が畳んだ形で受け取り、保存の最中は閉じられない', (tester) async {
    final api = _Api()
      ..saveGate = Completer<void>()
      ..savedTitle = '海 辺';
    await _openInfo(tester, _app(api), _photo);
    await tester.tap(find.byKey(const ValueKey('viewer-edit-title')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('title-field')), '海  辺');
    await tester.tap(find.byKey(const ValueKey('title-save')));
    await tester.pump();
    // 保存の最中は戻る操作で閉じない
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const ValueKey('title-field')), findsOneWidget);
    api.saveGate!.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('title-field')), findsNothing);
    expect(find.text('海 辺'), findsWidgets);
    expect(find.text('海  辺'), findsNothing);
  });

  testWidgets('案は許可を取ってから出し、保存を押すまで保存されない', (tester) async {
    final api = _Api()..suggestion = '夕焼けの海';
    await _openInfo(tester, _app(api), _photo);
    await tester.tap(find.byKey(const ValueKey('viewer-edit-title')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('title-suggest')));
    await tester.pumpAndSettle();
    // 許可の確認が先に出て、まだ送っていない
    expect(find.byKey(const ValueKey('title-consent-yes')), findsOneWidget);
    expect(api.calls, isEmpty);
    await tester.tap(find.byKey(const ValueKey('title-consent-yes')));
    await tester.pumpAndSettle();
    expect(api.calls, ['POST /v1/l/title/suggest']);
    expect(api.bodies.single, {'key': 'trip/a.jpg', 'consent': true});
    expect(find.text('夕焼けの海'), findsOneWidget);
    expect(find.byKey(const ValueKey('title-suggested-note')), findsOneWidget);
    // 案の段階では保存の呼び出しが無い
    expect(api.calls.where((c) => c.startsWith('PUT')), isEmpty);
    // 直してから保存する
    await tester.enterText(find.byKey(const ValueKey('title-field')), '夕焼けの海岸');
    await tester.tap(find.byKey(const ValueKey('title-save')));
    await tester.pumpAndSettle();
    expect(api.bodies.last, {'key': 'trip/a.jpg', 'title': '夕焼けの海岸'});
  });

  testWidgets('許可しなければ何も送らない', (tester) async {
    final api = _Api();
    await _openInfo(tester, _app(api), _photo);
    await tester.tap(find.byKey(const ValueKey('viewer-edit-title')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('title-suggest')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('title-consent-no')));
    await tester.pumpAndSettle();
    expect(api.calls, isEmpty);
  });

  testWidgets('案が失敗してもエラーを出して手動で付けて続けられる', (tester) async {
    final api = _Api()
      ..suggestError = const ApiError(503, 'x', code: 'ai_not_configured');
    await _openInfo(tester, _app(api), _photo);
    await tester.tap(find.byKey(const ValueKey('viewer-edit-title')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('title-suggest')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('title-consent-yes')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('title-error')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('title-field')), '手書き');
    await tester.tap(find.byKey(const ValueKey('title-save')));
    await tester.pumpAndSettle();
    expect(api.bodies.last, {'key': 'trip/a.jpg', 'title': '手書き'});
  });

  testWidgets('空の名前は保存せず、名前を外すは null を送る', (tester) async {
    final api = _Api();
    await _openInfo(tester, _app(api), _photo.withTitleForTest('旧名'));
    await tester.tap(find.byKey(const ValueKey('viewer-edit-title')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('title-field')), '  ');
    await tester.tap(find.byKey(const ValueKey('title-save')));
    await tester.pumpAndSettle();
    expect(api.calls, isEmpty);
    expect(find.byKey(const ValueKey('title-error')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('title-clear')));
    await tester.pumpAndSettle();
    expect(api.bodies.single, {'key': 'trip/a.jpg', 'title': null});
  });

  testWidgets('読み取り専用のライブラリでは編集ボタンを出さない', (tester) async {
    await _openInfo(tester, _app(_Api(), readOnly: true), _photo);
    expect(find.byKey(const ValueKey('viewer-edit-title')), findsNothing);
  });
}

extension on MediaItem {
  MediaItem withTitleForTest(String t) =>
      MediaItem.fromJson({...toJson(), 'title': t});
}
