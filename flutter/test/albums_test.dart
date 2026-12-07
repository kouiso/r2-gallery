import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/albums/album_detail_screen.dart';
import 'package:r2_gallery/src/albums/album_states.dart';
import 'package:r2_gallery/src/ui/folder_browse_screen.dart';
import 'package:r2_gallery/src/ui/gallery_tab.dart';
import 'package:r2_gallery/src/grid/day_label.dart';
import 'package:r2_gallery/src/grid/sort_mode.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/state/app_state.dart';
import 'package:r2_gallery/src/ui/albums_tab.dart';
import 'package:r2_gallery/src/ui/media_tile.dart';
import 'package:r2_gallery/src/ui/viewer_screen.dart';
import 'package:r2_gallery/src/grid/state_views.dart';

MediaItem _img(String key, {String? lib, int? at, int? size}) => MediaItem(
    key: key,
    type: 'image',
    url: 'https://w.example/m/$key',
    lib: lib,
    createdAt: at,
    size: size);

/// worker の代わり。書き込み系は sendJson に来るので、メソッドとパスを記録して中身を変える。
class _FakeApi extends ApiClient {
  final List<String> calls = [];
  final List<Object?> bodies = [];
  List<Album> albumList = [];
  final Map<String, List<MediaItem>> albumItems = {};
  final Map<String, bool> albumRO = {};
  final Map<String, String> albumTitle = {};

  /// prefix → (items, subfolders)
  final Map<String, ({List<MediaItem> items, List<String> folders})> tree = {};
  int albumPageSize = 1000;
  final List<String> restored = [];
  int restoreStatus = 0;

  @override
  Future<List<Album>> albums(String libId) async {
    calls.add('GET albums $libId');
    return [
      for (final a in albumList)
        Album(
            id: a.id,
            title: albumTitle[a.id] ?? a.title,
            count: albumItems[a.id]?.length ?? a.count,
            readOnly: a.readOnly),
    ];
  }

  @override
  Future<AlbumPage> album(String libId, String albumId,
      {String? cursor, int limit = 60}) async {
    calls.add('GET album $albumId cursor=$cursor');
    final all = albumItems[albumId] ?? const <MediaItem>[];
    final size = limit < albumPageSize ? limit : albumPageSize;
    final start = cursor == null ? 0 : int.parse(cursor);
    final end = start + size > all.length ? all.length : start + size;
    return AlbumPage(
      items: all.sublist(start, end),
      cursor: end < all.length ? '$end' : null,
      title: albumTitle[albumId] ?? albumId,
      count: all.length,
      readOnly: albumRO[albumId] ?? false,
    );
  }

  @override
  Future<FolderPage> folder(String libId,
      {String prefix = '', String? cursor, bool recursive = false, String? sort, String? type, bool fresh = false}) async {
    calls.add('GET folder $prefix');
    final t = tree[prefix];
    return FolderPage(
        items: t?.items ?? const [], folders: t?.folders ?? const []);
  }

  @override
  Future<String> trash(String libId, String key) async {
    calls.add('trash $libId:$key');
    for (final e in albumItems.entries) {
      e.value.removeWhere((i) => i.key == key);
    }
    return '.trash/1/$key';
  }

  @override
  Future<String> restore(String libId, String trashKey) async {
    if (restoreStatus != 0) throw ApiError(restoreStatus, 'conflict');
    restored.add(trashKey);
    return trashKey;
  }

  @override
  Future<dynamic> sendJson(String method, String path,
      {Object? body, Map<String, dynamic>? query}) async {
    calls.add('$method $path');
    bodies.add(body);
    final m = RegExp(r'^/v1/([^/]+)/albums(?:/([^/]+))?(/.*)?$').firstMatch(path);
    if (m != null && body is Map) {
      final id = m.group(2);
      final rest = m.group(3);
      if (method == 'POST' && id == null) {
        final nid = 'new${albumList.length}';
        albumList = [...albumList, Album(id: nid, title: '${body['title']}', readOnly: false)];
        albumItems[nid] = [];
        return {'id': nid, 'title': body['title']};
      }
      if (method == 'PATCH' && id != null) albumTitle[id] = '${body['title']}';
      if (rest == '/items/remove' && id != null) {
        final keys = body['keys'];
        if (keys is List) {
          albumItems[id]!.removeWhere((i) => keys.contains(i.key));
        }
      }
      if (rest == '/order' && id != null) {
        final order = body['items'];
        if (order is List) {
          final byKey = {for (final i in albumItems[id]!) i.key: i};
          albumItems[id] = [
            for (final o in order)
              if (o is Map) byKey[o['key']]!,
          ];
        }
      }
    }
    if (method == 'DELETE' && m != null) {
      albumList = albumList.where((a) => a.id != m.group(2)).toList();
    }
    return {'ok': true};
  }
}

AppState _app(_FakeApi api, {bool readOnly = false}) {
  final app = AppState(api: api, bakedEndpoint: '', bakedToken: '');
  // 書き込みのガード（#145）は未接続だと止めるので、接続済みから始める
  app.connected = true;
  app.libraries = [Library(id: 'a', title: 'A', readOnly: readOnly)];
  app.activeLib = 'a';
  return app;
}

Widget _host(Widget child) =>
    MaterialApp(home: Scaffold(body: child));

/// 1件の引き直しが失敗する worker（圏外）。
class _NoObjectApi extends _FakeApi {
  @override
  Future<MediaItem?> objectAt(String libId, String key) =>
      Future.error(const ApiError(503, 'offline'));
}

const _openFailed = '開けませんでした。消えたか、通信の不調かもしれません。もう一度お試しください';

Finder _tile(String key) =>
    find.byWidgetPredicate((w) => w is MediaTile && w.item.key == key);

void main() {
  group('アルバム一覧', () {
    testWidgets('A1: 新規アルバムカードから名前を入れて作成すると一覧に出る', (t) async {
      final api = _FakeApi();
      await t.pumpWidget(_host(AlbumsTab(app: _app(api), lib: 'a')));
      await t.pumpAndSettle();
      expect(find.text('アルバムがありません'), findsNothing);
      await t.tap(find.text('アルバム作成'));
      await t.pumpAndSettle();
      expect(find.text('アルバムを作成'), findsOneWidget);
      await t.enterText(find.byType(TextField), '  旅行 ');
      await t.pump();
      await t.tap(find.text('作成'));
      await t.pumpAndSettle();
      expect(api.calls, contains('POST /v1/a/albums'));
      expect(api.bodies.last, {'title': '旅行'});
      expect(find.text('旅行'), findsOneWidget);
    });

    testWidgets('A1: 読み取り専用ライブラリでは作成の入口を出さない', (t) async {
      final api = _FakeApi();
      await t.pumpWidget(
          _host(AlbumsTab(app: _app(api, readOnly: true), lib: 'a')));
      await t.pumpAndSettle();
      expect(find.text('アルバム作成'), findsNothing);
      expect(find.byTooltip('アルバムを作成'), findsNothing);
    });

    testWidgets('A2: 長押しメニューから名前変更・確認つき削除', (t) async {
      final api = _FakeApi()
        ..albumList = [const Album(id: 'x', title: '家族', readOnly: false)];
      await t.pumpWidget(_host(AlbumsTab(app: _app(api), lib: 'a')));
      await t.pumpAndSettle();

      await t.longPress(find.text('家族'));
      await t.pumpAndSettle();
      await t.tap(find.text('名前を変更'));
      await t.pumpAndSettle();
      expect(find.text('アルバム名を変更'), findsOneWidget);
      await t.enterText(find.byType(TextField), '家族2');
      await t.pump();
      await t.tap(find.text('変更'));
      await t.pumpAndSettle();
      expect(api.calls, contains('PATCH /v1/a/albums/x'));
      expect(find.text('家族2'), findsOneWidget);

      await t.longPress(find.text('家族2'));
      await t.pumpAndSettle();
      await t.tap(find.text('削除'));
      await t.pumpAndSettle();
      expect(find.text('アルバムを削除しますか？'), findsOneWidget);
      expect(find.text('「家族2」を削除します。写真や動画は削除されません。'), findsOneWidget);
      await t.tap(find.widgetWithText(TextButton, '削除'));
      await t.pumpAndSettle();
      expect(api.calls, contains('DELETE /v1/a/albums/x'));
      expect(find.text('家族2'), findsNothing);
    });

    testWidgets('A2: 取り込みで作られたアルバムは長押ししてもメニューを出さない', (t) async {
      final api = _FakeApi()
        ..albumList = [const Album(id: 'p', title: '自動', readOnly: true)];
      await t.pumpWidget(_host(AlbumsTab(app: _app(api), lib: 'a')));
      await t.pumpAndSettle();
      await t.longPress(find.text('自動'));
      await t.pumpAndSettle();
      expect(find.text('名前を変更'), findsNothing);
    });

    testWidgets('A9: フォルダに切り替えると一覧が出て、フォルダを作成できる', (t) async {
      final api = _FakeApi()
        ..tree[''] = (items: <MediaItem>[], folders: ['seed/', 'trip/']);
      await t.pumpWidget(_host(AlbumsTab(app: _app(api), lib: 'a')));
      await t.pumpAndSettle();
      expect(find.text('seed'), findsNothing);
      await t.tap(find.text('フォルダ'));
      await t.pumpAndSettle();
      expect(find.text('seed'), findsOneWidget);
      expect(find.text('trip'), findsOneWidget);
      await t.tap(find.text('フォルダ作成'));
      await t.pumpAndSettle();
      expect(find.text('フォルダを作成'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'made');
      await t.pump();
      await t.tap(find.text('作成'));
      await t.pumpAndSettle();
      expect(api.calls, contains('POST /v1/a/ops/mkdir'));
      expect(api.bodies.last, {'prefix': 'made'});
    });

    testWidgets('B1: フォルダを開くと階層をたどれ、空なら空と出す', (t) async {
      final api = _FakeApi()
        ..tree[''] = (items: <MediaItem>[], folders: ['seed/'])
        ..tree['seed/'] = (items: [_img('seed/a.jpg')], folders: ['seed/sub/'])
        ..tree['seed/sub/'] = (items: <MediaItem>[], folders: <String>[]);
      await t.pumpWidget(_host(AlbumsTab(app: _app(api), lib: 'a')));
      await t.pumpAndSettle();
      await t.tap(find.text('フォルダ'));
      await t.pumpAndSettle();
      await t.tap(find.text('seed'));
      await t.pumpAndSettle();
      expect(find.byType(FolderBrowseScreen), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'seed'), findsOneWidget);
      expect(_tile('seed/a.jpg'), findsOneWidget);
      await t.tap(find.text('sub'));
      await t.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'sub'), findsOneWidget);
      expect(find.text('このフォルダは空です'), findsOneWidget);
      expect(api.calls, contains('GET folder seed/sub/'));
    });
  });

  group('フォルダ閲覧', () {
    // フォルダ閲覧は写真タブと同じ画面（#146）で、見出しの基準は端末の今日
    final today = DateTime.now();
    final day1 = DateTime(today.year, today.month, today.day, 10).millisecondsSinceEpoch;
    final day0 = DateTime(today.year, today.month, today.day - 1, 10).millisecondsSinceEpoch;

    _FakeApi seeded() => _FakeApi()
      ..albumList = [
        const Album(id: 'w', title: '書ける', readOnly: false),
        const Album(id: 'p', title: '自動', readOnly: true),
        const Album(id: '__other__', title: 'その他', readOnly: true),
      ]
      ..albumItems['w'] = []
      ..tree['f/'] = (
        items: [
          _img('f/b.jpg', at: day1, size: 10),
          _img('f/a.jpg', at: day1, size: 30),
          _img('f/c.jpg', at: day0, size: 20),
        ],
        folders: <String>[],
      );

    testWidgets('切れた署名URLの行を引き直せなかったら、フォルダでも無反応にせず知らせる（#24）', (t) async {
      final api = _NoObjectApi()
        ..tree['f/'] = (
          items: [
            MediaItem(
                key: 'f/1.jpg',
                type: 'image',
                url: 'https://w.example/m/f/1.jpg?e=1'),
          ],
          folders: <String>[],
        );
      await t.pumpWidget(_host(FolderBrowseScreen(
          app: _app(api), lib: 'a', prefix: 'f/')));
      await t.pumpAndSettle();
      await t.tap(_tile('f/1.jpg'));
      await t.pumpAndSettle();
      expect(find.text(_openFailed), findsOneWidget);
    });

    testWidgets('切れた署名URLの行を引き直せなかったら、写真タブでも無反応にせず知らせる（#24）', (t) async {
      final api = _NoObjectApi()
        ..tree[''] = (
          items: [
            MediaItem(
                key: '1.jpg',
                type: 'image',
                url: 'https://w.example/m/1.jpg?e=1'),
          ],
          folders: <String>[],
        );
      await t.pumpWidget(_host(GalleryTab(app: _app(api), lib: 'a')));
      await t.pumpAndSettle();
      await t.tap(_tile('1.jpg'));
      await t.pumpAndSettle();
      expect(find.text(_openFailed), findsOneWidget);
    });

    testWidgets('A3: 複数選択して「アルバムへ」→書けるアルバムだけ出て追加できる', (t) async {
      final api = seeded();
      await t.pumpWidget(_host(FolderBrowseScreen(
          app: _app(api), lib: 'a', prefix: 'f/')));
      await t.pumpAndSettle();
      await t.longPress(_tile('f/b.jpg'));
      await t.pump();
      await t.tap(_tile('f/c.jpg'));
      await t.pump();
      expect(find.text('2件を選択'), findsOneWidget);
      await t.tap(find.text('アルバムへ'));
      await t.pumpAndSettle();
      expect(find.text('書ける（0）'), findsOneWidget);
      expect(find.text('自動（0）'), findsNothing);
      expect(find.textContaining('その他'), findsNothing);
      await t.tap(find.text('書ける（0）'));
      await t.pumpAndSettle();
      expect(api.calls, contains('POST /v1/a/albums/w/items'));
      expect(api.bodies.last, {
        'keys': ['f/b.jpg', 'f/c.jpg']
      });
      expect(find.text('2件をアルバムに追加しました'), findsOneWidget);
      expect(find.text('2件を選択'), findsNothing);
    });

    testWidgets('A3: 新しい名前で作成してから追加する', (t) async {
      final api = seeded();
      await t.pumpWidget(_host(FolderBrowseScreen(
          app: _app(api), lib: 'a', prefix: 'f/')));
      await t.pumpAndSettle();
      await t.longPress(_tile('f/a.jpg'));
      await t.pump();
      await t.tap(find.text('アルバムへ'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '新規');
      await t.pump();
      await t.tap(find.text('作成して追加'));
      await t.pumpAndSettle();
      expect(api.calls, containsAllInOrder(['POST /v1/a/albums', 'POST /v1/a/albums/new3/items']));
      expect(find.text('1件をアルバムに追加しました'), findsOneWidget);
    });

    testWidgets('B2: 日付見出しと日ごとの丸選択、名前順で見出しが消える', (t) async {
      final api = seeded();
      await t.pumpWidget(_host(FolderBrowseScreen(
          app: _app(api), lib: 'a', prefix: 'f/')));
      await t.pumpAndSettle();
      expect(find.text('今日'), findsOneWidget);
      expect(find.text('昨日'), findsOneWidget);

      await t.longPress(_tile('f/c.jpg'));
      await t.pump();
      expect(find.text('1件を選択'), findsOneWidget);
      // 今日の丸で今日の2件をまとめて選ぶ
      await t.tap(find.byKey(const ValueKey('day:今日')));
      await t.pump();
      expect(find.text('3件を選択'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('day:今日')));
      await t.pump();
      expect(find.text('1件を選択'), findsOneWidget);
      await t.tap(find.byTooltip('選択を解除'));
      await t.pump();

      await t.tap(find.byTooltip('並び替え'));
      await t.pumpAndSettle();
      await t.tap(find.text('名前順'));
      await t.pumpAndSettle();
      expect(find.text('今日'), findsNothing);
      final xs = t
          .widgetList<MediaTile>(find.byType(MediaTile))
          .map((w) => w.item.key)
          .toList();
      expect(xs, ['f/a.jpg', 'f/b.jpg', 'f/c.jpg']);
    });

    test('B2: 並び順の4種', () {
      final items = [
        _img('B.jpg', at: 2, size: 1),
        _img('a.jpg', at: 3, size: 5),
        _img('c.jpg', at: 1, size: 3),
      ];
      List<String> k(SortMode m) => m.sorted(items).map((e) => e.key).toList();
      expect(k(SortMode.dateNew), ['a.jpg', 'B.jpg', 'c.jpg']);
      expect(k(SortMode.dateOld), ['c.jpg', 'B.jpg', 'a.jpg']);
      expect(k(SortMode.name), ['a.jpg', 'B.jpg', 'c.jpg']);
      expect(k(SortMode.size), ['a.jpg', 'c.jpg', 'B.jpg']);
    });

    test('B2: 日付見出しの文言', () {
      final n = DateTime(2026, 10, 19, 12);
      int ms(DateTime d) => d.millisecondsSinceEpoch;
      expect(formatDayHeader(null, n), '日付不明');
      expect(formatDayHeader(ms(DateTime(2026, 10, 19, 1)), n), '今日');
      expect(formatDayHeader(ms(DateTime(2026, 10, 18, 23)), n), '昨日');
      expect(formatDayHeader(ms(DateTime(2026, 10, 8)), n), '10月8日 木曜日');
      expect(formatDayHeader(ms(DateTime(2025, 1, 1)), n), '2025年1月1日 水曜日');
    });

    testWidgets('B1: 読み取り専用では選択にも入らず操作バーを出さない', (t) async {
      final api = seeded();
      await t.pumpWidget(_host(FolderBrowseScreen(
          app: _app(api, readOnly: true), lib: 'a', prefix: 'f/')));
      await t.pumpAndSettle();
      await t.longPress(_tile('f/a.jpg'));
      await t.pump();
      // 写真タブと同じ画面（#146）なので、読み取り専用でも選べるのはオフライン保存だけ
      expect(find.text('アルバムへ'), findsNothing);
      expect(find.text('ゴミ箱へ'), findsNothing);
    });
  });

  group('アルバムの中', () {
    _FakeApi seeded({bool ro = false}) => _FakeApi()
      ..albumList = [Album(id: 'x', title: '旅', readOnly: ro)]
      ..albumTitle['x'] = '旅'
      ..albumRO['x'] = ro
      ..albumItems['x'] = [
        _img('1.jpg', lib: 'a'),
        _img('2.jpg', lib: 'a'),
        _img('3.jpg', lib: 'b'),
      ];

    Widget screen(_FakeApi api, {bool libRO = false}) => MaterialApp(
          home: AlbumDetailScreen(
            app: _app(api, readOnly: libRO),
            lib: 'a',
            album: const Album(id: 'x', title: '旅', readOnly: false),
          ),
        );

    testWidgets('A6/A8: 件数つきの見出し、長押しで選択、すべて選択/解除', (t) async {
      final api = seeded();
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      expect(find.text('旅（3）'), findsOneWidget);
      await t.longPress(_tile('1.jpg'));
      await t.pump();
      expect(find.text('1件を選択'), findsOneWidget);
      expect(find.text('前へ'), findsOneWidget);
      await t.tap(find.text('すべて選択'));
      await t.pump();
      expect(find.text('3件を選択'), findsOneWidget);
      // 2件以上では並び替えは出さない
      expect(find.text('前へ'), findsNothing);
      expect(find.text('外す'), findsOneWidget);
      await t.tap(find.text('すべて解除'));
      await t.pump();
      expect(find.text('旅（3）'), findsOneWidget);
    });

    testWidgets('A5: 選択1件を後ろへ動かすと全件の並びを書き戻す', (t) async {
      final api = seeded();
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      await t.longPress(_tile('1.jpg'));
      await t.pump();
      await t.tap(find.text('後ろへ'));
      await t.pumpAndSettle();
      expect(api.calls, contains('POST /v1/a/albums/x/order'));
      expect(api.bodies.last, {
        'items': [
          {'key': '2.jpg', 'lib': 'a'},
          {'key': '1.jpg', 'lib': 'a'},
          {'key': '3.jpg', 'lib': 'b'},
        ]
      });
      final xs = t
          .widgetList<MediaTile>(find.byType(MediaTile))
          .map((w) => w.item.key)
          .toList();
      expect(xs, ['2.jpg', '1.jpg', '3.jpg']);
    });

    testWidgets('A4: 選択して外すと、項目のライブラリごとに外す', (t) async {
      final api = seeded();
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      await t.longPress(_tile('1.jpg'));
      await t.pump();
      await t.tap(_tile('3.jpg'));
      await t.pump();
      await t.tap(find.text('外す'));
      await t.pumpAndSettle();
      expect(api.calls, contains('POST /v1/a/albums/x/items/remove'));
      expect(api.calls, contains('POST /v1/b/albums/x/items/remove'));
      expect(_tile('1.jpg'), findsNothing);
      expect(_tile('3.jpg'), findsNothing);
      expect(find.text('旅（1）'), findsOneWidget);
    });

    testWidgets('切れた署名URLの行を引き直せなかったら、無反応にせず知らせる（#24）', (t) async {
      final api = _NoObjectApi()
        ..albumList = [const Album(id: 'x', title: '旅', readOnly: false)]
        ..albumTitle['x'] = '旅'
        ..albumItems['x'] = [
          MediaItem(key: '1.jpg', type: 'image', url: 'https://w.example/m/1.jpg?e=1'),
        ];
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      await t.tap(_tile('1.jpg'));
      await t.pumpAndSettle();
      expect(find.text(_openFailed),
          findsOneWidget);
    });

    testWidgets('A7: ゴミ箱へ→元に戻すで復元する', (t) async {
      final api = seeded();
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      await t.longPress(_tile('2.jpg'));
      await t.pump();
      await t.tap(find.text('ゴミ箱へ'));
      await t.pumpAndSettle();
      expect(api.calls, contains('trash a:2.jpg'));
      expect(find.text('1件をゴミ箱に移しました'), findsOneWidget);
      await t.tap(find.text('元に戻す'));
      await t.pumpAndSettle();
      expect(api.restored, ['.trash/1/2.jpg']);
    });

    testWidgets('A7: 元に戻すが 409 なら同名があると伝える', (t) async {
      final api = seeded()..restoreStatus = 409;
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      await t.longPress(_tile('2.jpg'));
      await t.pump();
      await t.tap(find.text('ゴミ箱へ'));
      await t.pumpAndSettle();
      await t.tap(find.text('元に戻す'));
      await t.pumpAndSettle();
      expect(find.text('同じ名前の項目が元の場所にあるため戻せませんでした'), findsOneWidget);
    });

    testWidgets('A7: 選択中の長押しで個別メニュー、そこから外す', (t) async {
      final api = seeded();
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      await t.longPress(_tile('1.jpg'));
      await t.pump();
      await t.longPress(_tile('2.jpg'));
      await t.pumpAndSettle();
      expect(find.text('前に移す'), findsOneWidget);
      expect(find.text('アルバムに追加'), findsOneWidget);
      await t.tap(find.text('このアルバムから外す'));
      await t.pumpAndSettle();
      expect(_tile('2.jpg'), findsNothing);
    });

    testWidgets('A8: 読み取り専用アルバムでは並び替え・外すを出さない', (t) async {
      final api = seeded(ro: true);
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      await t.longPress(_tile('1.jpg'));
      await t.pump();
      expect(find.text('前へ'), findsNothing);
      expect(find.text('外す'), findsNothing);
      expect(find.text('ゴミ箱へ'), findsOneWidget);
    });

    testWidgets('A8: 読み取り専用ライブラリでは選択に入らない', (t) async {
      final api = seeded();
      await t.pumpWidget(screen(api, libRO: true));
      await t.pumpAndSettle();
      await t.longPress(_tile('1.jpg'));
      await t.pump();
      expect(find.text('1件を選択'), findsNothing);
    });

    testWidgets('A8: 末尾付近で続きを読み、引っ張って取り直す', (t) async {
      final api = _FakeApi()
        ..albumPageSize = 20
        ..albumTitle['x'] = '多い'
        ..albumItems['x'] = [for (var i = 0; i < 30; i++) _img('$i.jpg', lib: 'a')];
      await t.pumpWidget(screen(api));
      await t.pumpAndSettle();
      await t.drag(find.byType(CustomScrollView), const Offset(0, -3000));
      await t.pumpAndSettle();
      expect(api.calls, contains('GET album x cursor=20'));
      expect(_tile('29.jpg'), findsOneWidget);
      expect(find.text('多い（30）'), findsOneWidget);

      final before = api.calls.length;
      await t.drag(find.byType(CustomScrollView), const Offset(0, 3000));
      await t.pumpAndSettle();
      await t.fling(find.byType(CustomScrollView), const Offset(0, 600), 2000);
      await t.pumpAndSettle();
      expect(api.calls.sublist(before), contains('GET album x cursor=null'));
    });
  });

  test('A8: 続きの取得に失敗したら倍の待ちを空けて頼み直す（写真タブと同じ規則）', () async {
    final api = _FailMoreApi();
    final s = AlbumDetailState(api, 'a', 'x',
        loadMoreBackoff: const Duration(milliseconds: 50));
    await s.refresh();
    await s.loadMore();
    expect(api.pages, ['null', '1']);
    expect(s.error, isNotNull);
    // 失敗の直後は、待ちが明けるまで頼み直さない
    await s.loadMore();
    expect(api.pages, ['null', '1']);
    // 待ちが明けたら、取り直しを待たずに頼める（自動の頼み直しはグリッドの通知から起きる）
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await s.loadMore();
    expect(api.pages, ['null', '1', '1']);
    // 待ちは失敗のたびに倍になる（50ms → 100ms）
    await s.loadMore();
    expect(api.pages, ['null', '1', '1']);
    await Future<void>.delayed(const Duration(milliseconds: 110));
    await s.loadMore();
    expect(api.pages, ['null', '1', '1', '1']);
  });

  test('A8b: 続きの失敗の「再試行」は先頭ではなく続きを頼み直す', () async {
    final api = _FailMoreApi()..failuresLeft = 1;
    final s = AlbumDetailState(api, 'a', 'x',
        loadMoreBackoff: const Duration(milliseconds: 50));
    await s.refresh();
    await s.loadMore();
    expect(api.pages, ['null', '1']);
    expect(s.error, isNotNull);
    // 待ちが残っていても、「再試行」は待ちを消して続きを頼み直す
    await s.retry();
    // 1回の失敗のあとは取れる: 先頭を取り直さず cursor=1 の続きだけを引く
    expect(api.pages, ['null', '1', '1']);
    expect(s.error, isNull);
    expect(s.items.length, 2);
  });

  // 統合（#145 の書き込みガードをアルバム操作とフォルダ作成にもつないだ）
  group('書き込みガード', () {
    testWidgets('書けないライブラリではアルバム作成もフォルダ作成も送らず理由を出す', (t) async {
      final api = _FakeApi();
      // 一覧に無いライブラリは書けるか分からないので、作成の入口は出ても送らない
      await t.pumpWidget(_host(AlbumsTab(app: _app(api), lib: 'zz')));
      await t.pumpAndSettle();
      await t.tap(find.text('アルバム作成'));
      await t.pumpAndSettle();
      expect(find.text('アルバムを作成'), findsNothing);
      expect(find.text('接続先にライブラリが見つかりません。接続先と権限を確認してください。'),
          findsOneWidget);

      await t.tap(find.text('フォルダ'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('フォルダを作成'));
      await t.pumpAndSettle();
      expect(find.text('新しいフォルダ名'), findsNothing);
      expect(api.calls.where((c) => c.startsWith('POST')), isEmpty);
    });
  });

  // 引き直しの間にロックされたら、下の画面は残っていても開かず、失敗の帯も出さない
  group('引き直し中のロック', () {
    testWidgets('アルバムの中: 引き直しの間にロックされたら開かず帯も出さない', (t) async {
      final gate = Completer<void>();
      final api = _GatedObjectApi(gate)
        ..albumList = [const Album(id: 'x', title: '旅', readOnly: false)]
        ..albumTitle['x'] = '旅'
        ..albumItems['x'] = [
          MediaItem(key: '1.jpg', type: 'image', url: 'https://w.example/m/1.jpg?e=1'),
        ];
      final app = _app(api);
      await t.pumpWidget(MaterialApp(
          home: AlbumDetailScreen(
              app: app,
              lib: 'a',
              album: const Album(id: 'x', title: '旅', readOnly: false))));
      await t.pumpAndSettle();
      await t.tap(_tile('1.jpg'));
      await t.pump();
      app.locked = true;
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text(_openFailed), findsNothing);
    });

    testWidgets('フォルダ: 引き直しの間にロックされたら開かず帯も出さない', (t) async {
      final gate = Completer<void>();
      final api = _GatedObjectApi(gate)
        ..tree['f/'] = (
          items: [
            MediaItem(key: 'f/1.jpg', type: 'image', url: 'https://w.example/m/f/1.jpg?e=1'),
          ],
          folders: <String>[],
        );
      final app = _app(api);
      await t.pumpWidget(
          _host(FolderBrowseScreen(app: app, lib: 'a', prefix: 'f/')));
      await t.pumpAndSettle();
      await t.tap(_tile('f/1.jpg'));
      await t.pump();
      app.locked = true;
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text(_openFailed), findsNothing);
    });

    testWidgets('写真タブ: 引き直しの間にロックされたら開かず帯も出さない', (t) async {
      final gate = Completer<void>();
      final api = _GatedObjectApi(gate)
        ..tree[''] = (
          items: [
            MediaItem(key: '1.jpg', type: 'image', url: 'https://w.example/m/1.jpg?e=1'),
          ],
          folders: <String>[],
        );
      final app = _app(api);
      await t.pumpWidget(_host(GalleryTab(app: app, lib: 'a')));
      await t.pumpAndSettle();
      await t.tap(_tile('1.jpg'));
      await t.pump();
      app.locked = true;
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text(_openFailed), findsNothing);
    });
  });

  // 引き直しの返事を待つ間の連打で、ビューアを二重に積まない（1回だけ引き直して開く）
  group('開く途中の連打', () {
    testWidgets('アルバムの中: 引き直しの間の2回目のタップは無視する', (t) async {
      final gate = Completer<void>();
      final api = _GatedObjectApi(gate)
        ..albumList = [const Album(id: 'x', title: '旅', readOnly: false)]
        ..albumTitle['x'] = '旅'
        ..albumItems['x'] = [
          MediaItem(key: '1.jpg', type: 'image', url: 'https://w.example/m/1.jpg?e=1'),
        ];
      final app = _app(api);
      await t.pumpWidget(MaterialApp(
          home: AlbumDetailScreen(
              app: app,
              lib: 'a',
              album: const Album(id: 'x', title: '旅', readOnly: false))));
      await t.pumpAndSettle();
      await t.tap(_tile('1.jpg'));
      await t.pump();
      await t.tap(_tile('1.jpg'));
      await t.pump();
      expect(api.objectAtCalls, 1);
      gate.complete();
      await t.pumpAndSettle();
      expect(find.text(_openFailed), findsOneWidget);
    });

    testWidgets('フォルダ: 引き直しの間の2回目のタップは無視する', (t) async {
      final gate = Completer<void>();
      final api = _GatedObjectApi(gate)
        ..tree['f/'] = (
          items: [
            MediaItem(key: 'f/1.jpg', type: 'image', url: 'https://w.example/m/f/1.jpg?e=1'),
          ],
          folders: <String>[],
        );
      final app = _app(api);
      await t.pumpWidget(
          _host(FolderBrowseScreen(app: app, lib: 'a', prefix: 'f/')));
      await t.pumpAndSettle();
      await t.tap(_tile('f/1.jpg'));
      await t.pump();
      await t.tap(_tile('f/1.jpg'));
      await t.pump();
      expect(api.objectAtCalls, 1);
      gate.complete();
      await t.pumpAndSettle();
    });

    testWidgets('写真タブ: 引き直しの間の2回目のタップは無視する', (t) async {
      final gate = Completer<void>();
      final api = _GatedObjectApi(gate)
        ..tree[''] = (
          items: [
            MediaItem(key: '1.jpg', type: 'image', url: 'https://w.example/m/1.jpg?e=1'),
          ],
          folders: <String>[],
        );
      final app = _app(api);
      await t.pumpWidget(_host(GalleryTab(app: app, lib: 'a')));
      await t.pumpAndSettle();
      await t.tap(_tile('1.jpg'));
      await t.pump();
      await t.tap(_tile('1.jpg'));
      await t.pump();
      expect(api.objectAtCalls, 1);
      gate.complete();
      await t.pumpAndSettle();
    });
  });

  group('開いたビューアへの URL 差し替えの口', () {
    testWidgets('アルバムの中から開いたビューアは、一覧の変化を受け取る', (t) async {
      final api = _FakeApi()
        ..albumList = [const Album(id: 'x', title: '旅', readOnly: false)]
        ..albumTitle['x'] = '旅'
        ..albumItems['x'] = [
          MediaItem(key: '1.jpg', type: 'image', url: 'https://w.example/m/1.jpg?e=9999999999'),
        ];
      final app = _app(api);
      await t.pumpWidget(MaterialApp(
          home: AlbumDetailScreen(
              app: app,
              lib: 'a',
              album: const Album(id: 'x', title: '旅', readOnly: false))));
      await t.pumpAndSettle();
      await t.tap(_tile('1.jpg'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      final v = t.widget<ViewerScreen>(find.byType(ViewerScreen));
      expect(v.source, isNotNull);
      expect(v.readItems!().map((i) => i.key), ['1.jpg']);
    });

    testWidgets('フォルダから開いたビューアは、一覧の変化を受け取る', (t) async {
      final api = _FakeApi()
        ..tree['f/'] = (
          items: [
            MediaItem(key: 'f/1.jpg', type: 'image', url: 'https://w.example/m/f/1.jpg?e=9999999999'),
          ],
          folders: <String>[],
        );
      final app = _app(api);
      await t.pumpWidget(
          _host(FolderBrowseScreen(app: app, lib: 'a', prefix: 'f/')));
      await t.pumpAndSettle();
      await t.tap(_tile('f/1.jpg'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      final v = t.widget<ViewerScreen>(find.byType(ViewerScreen));
      expect(v.source, isNotNull);
      expect(v.readItems!().map((i) => i.key), ['f/1.jpg']);
    });
  });

  testWidgets('アルバム一覧: 一覧が出ている時の取得の断りは、一覧の上に帯で知らせる', (t) async {
    final api = _RejectingAlbumsApi()
      ..albumList = [const Album(id: 'x', title: '旅', readOnly: false)];
    final app = _app(api);
    await t.pumpWidget(_host(AlbumsTab(app: app, lib: 'a')));
    await t.pumpAndSettle();
    expect(find.byType(ErrorBanner), findsNothing);
    api.reject = true;
    await t.fling(find.byType(CustomScrollView), const Offset(0, 400), 1000);
    await t.pumpAndSettle();
    expect(find.byType(ErrorBanner), findsOneWidget);
    expect(find.text('旅'), findsOneWidget);
  });

  test('作成の送信中に期限切れの取り直しが走っても、作成中の行を消さない', () async {
    final gate = Completer<String>();
    final api = _CreateGatedApi(gate);
    final s = AlbumsHomeState(api);
    await s.load('a');
    final creating = s.create('a', '新規');
    await Future<void>.delayed(Duration.zero);
    expect(s.albums.map((a) => a.title), contains('新規'));
    // 送信中の復帰では取り直さん（一覧にまだ無い作成中の行を巻き戻すため）
    await s.refreshIfExpired('a');
    expect(s.albums.map((a) => a.title), contains('新規'));
    gate.complete('new-id');
    expect(await creating, isNull);
    expect(s.albums.any((a) => a.id == 'new-id' && a.title == '新規'), isTrue);
    s.dispose();
  });

  test('期限切れの差し替えが成功したら、前の拒否の帯を消す', () async {
    final api = _ExpiredCoverApi();
    final s = AlbumsHomeState(api);
    await s.load('a');
    s.error = '401 unauthorized';
    await s.refreshIfExpired('a');
    expect(s.error, isNull);
    s.dispose();
  });
}

/// objectAt の返事を外から止めておける worker（引き直しの最中を作る）。
class _GatedObjectApi extends _FakeApi {
  _GatedObjectApi(this.gate);
  int objectAtCalls = 0;
  final Completer<void> gate;
  @override
  Future<MediaItem?> objectAt(String libId, String key) async {
    objectAtCalls++;
    await gate.future;
    return null;
  }
}

/// 作成の返事を外から止めておける worker。表紙のURLは期限切れ。
class _CreateGatedApi extends _ExpiredCoverApi {
  _CreateGatedApi(this.gate);
  final Completer<String> gate;
  @override
  Future<String> albumCreate(String lib, String title) => gate.future;
}

/// 一覧の取得は常に成功する（表紙のURLは期限切れ）。
class _ExpiredCoverApi extends _FakeApi {
  @override
  Future<List<Album>> albums(String libId) async => [
        Album(
            id: 'x',
            title: '旅',
            coverUrl: 'https://w.example/m/c.jpg?e=1',
            readOnly: false)
      ];
}

class _FailMoreApi extends ApiClient {
  final List<String> pages = [];
  // あと何回失敗するか。0 になったら続きも取れる
  int failuresLeft = 1 << 30;
  int _n = 1;
  @override
  Future<AlbumPage> album(String libId, String albumId,
      {String? cursor, int limit = 60}) async {
    pages.add('$cursor');
    if (cursor != null && failuresLeft > 0) {
      failuresLeft--;
      throw const ApiError(500, 'boom');
    }
    return AlbumPage(
        items: [cursor == null ? _img('0.jpg') : _img('${_n++}.jpg')],
        cursor: cursor == null ? '1' : null,
        title: 't',
        count: 2,
        readOnly: false);
  }
}

/// 取り直しだけが断られる worker（認証切れ）。一覧は最初の取得で出ている
class _RejectingAlbumsApi extends _FakeApi {
  bool reject = false;
  @override
  Future<List<Album>> albums(String libId) async {
    if (reject) throw const ApiError(403, 'forbidden');
    return super.albums(libId);
  }
}
