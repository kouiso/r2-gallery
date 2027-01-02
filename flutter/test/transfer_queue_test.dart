import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/transfer/net_policy.dart';
import 'package:r2_gallery/src/transfer/net_state.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/offline/offline_store.dart';
import 'package:r2_gallery/src/transfer/transfer_api.dart';
import 'package:r2_gallery/src/transfer/transfer_ledger.dart';
import 'package:r2_gallery/src/transfer/transfer_queue.dart';
import 'package:r2_gallery/src/transfer/transfer_rows.dart';

/// worker と署名URLの配信を1つのローカルサーバーで真似る。本物の Dio で往復させる。
class FakeWorker {
  late final HttpServer server;
  String get base => 'http://127.0.0.1:${server.port}';

  final Map<String, Uint8List> objects = {};
  final Map<String, Uint8List> media = {};
  // /v/ の JPEG の写し（key → 中身）。一覧の items の viewUrl にも載る
  final Map<String, Uint8List> views = {};
  final Set<String> expired = {};
  final Map<String, Map<int, Uint8List>> _parts = {};
  final List<String> partsSeen = [];
  final List<String> partsRequested = [];
  int creates = 0;
  final List<String> aborts = [];
  int failPutStatus = 0;
  // このパート番号の PUT を返さずに止めておく（落とされる前の通信中を作る）
  int? holdPart;
  final Completer<void> holdRelease = Completer<void>();
  // 受け取ったサムネ PUT のキー（送った筈のない物が送られていないか見る）
  final List<String?> thumbs = [];
  // /o/ の中身をこの大きさの塊で間隔を置いて送る（照合が早退するか見る）。0 なら一括
  int openChunkSize = 0;
  Duration openChunkDelay = Duration.zero;
  int openBytesSent = 0;
  // アルバムへの追加要求。albumId → 追加を求められたキー列
  final Map<String, List<String>> albumAdds = {};
  bool failAlbumAdd = false;
  // このキーの単発 PUT を受け取ったまま返さずに止めておく（完了が重なる瞬間を作る）
  String? holdPutKey;
  final Completer<void> holdPutSeen = Completer<void>();
  final Completer<void> holdPutRelease = Completer<void>();
  // multipart の完了要求を受け取ったまま返さずに止めておく
  // 保存済みの中身を返す口を 500 にする（照合の読み出しが失敗する場面）
  bool failOpen = false;
  bool holdComplete = false;
  int completesSeen = 0;
  final Completer<void> holdCompleteSeen = Completer<void>();
  final Completer<void> holdCompleteRelease = Completer<void>();
  int _upload = 0;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) => _handle(r).catchError((Object _) {}));
  }

  Future<void> stop() => server.close(force: true);

  Future<Uint8List> _body(HttpRequest r) async {
    final b = BytesBuilder(copy: false);
    await for (final c in r) {
      b.add(c);
    }
    return b.takeBytes();
  }

  Future<void> _json(HttpRequest r, Object o, [int code = 200]) async {
    r.response.statusCode = code;
    r.response.headers.contentType = ContentType.json;
    r.response.write(jsonEncode(o));
    await r.response.close();
  }

  Future<void> _handle(HttpRequest r) async {
    final p = r.uri.path;
    if (p.startsWith('/v/')) {
      final name = p.substring(3);
      final data = views[name];
      if (data == null) {
        r.response.statusCode = 404;
        await r.response.close();
        return;
      }
      r.response.contentLength = data.length;
      r.response.add(data);
      await r.response.close();
      return;
    }
    if (p.startsWith('/m/')) {
      final name = p.substring(3);
      if (expired.contains(name) && r.uri.queryParameters['sig'] != 'fresh') {
        r.response.statusCode = 403;
        await r.response.close();
        return;
      }
      final data = media[name];
      if (data == null) {
        r.response.statusCode = 404;
        await r.response.close();
        return;
      }
      r.response.contentLength = data.length;
      r.response.add(data);
      await r.response.close();
      return;
    }
    if (p.startsWith('/o/')) {
      // objects の中身を署名URL越しに返す（保存済みの照合用）
      final data = objects[Uri.decodeComponent(p.substring(3))];
      if (failOpen) {
        r.response.statusCode = 500;
        await r.response.close();
        return;
      }
      if (data == null) {
        r.response.statusCode = 404;
        await r.response.close();
        return;
      }
      if (openChunkSize > 0) {
        // 塊ごとに flush するので、先に読むのをやめた側が切ると途中で失敗して止まる
        r.response.bufferOutput = false;
        for (var i = 0; i < data.length; i += openChunkSize) {
          final end =
              i + openChunkSize > data.length ? data.length : i + openChunkSize;
          try {
            r.response.add(data.sublist(i, end));
            await r.response.flush();
            openBytesSent += end - i;
          } catch (_) {
            break;
          }
          if (openChunkDelay > Duration.zero) {
            await Future<void>.delayed(openChunkDelay);
          }
        }
        try {
          await r.response.close();
        } catch (_) {}
        return;
      }
      r.response.contentLength = data.length;
      r.response.add(data);
      await r.response.close();
      return;
    }
    if (r.headers.value('authorization') != 'Bearer tok') {
      r.response.statusCode = 401;
      await r.response.close();
      return;
    }
    final key = r.uri.queryParameters['key'];
    if (r.method == 'GET' && p == '/v1/libraries') {
      return _json(r, {
        'libraries': [
          {'id': 'lib', 'title': 'Lib'},
        ],
      });
    }
    if (r.method == 'GET' && p.endsWith('/folders')) {
      return _json(r, {
        'items': [
          for (final n in media.keys)
            {
              'key': n,
              'type': 'image',
              'url': '$base/m/$n?sig=fresh',
              if (views.containsKey(n)) 'viewUrl': '$base/v/$n?sig=fresh',
            },
          for (final e in objects.entries)
            {
              'key': e.key,
              'type': 'video',
              'size': e.value.length,
              'url': '$base/o/${Uri.encodeComponent(e.key)}',
            },
        ],
      });
    }
    if (r.method == 'PUT' && p.endsWith('/thumb')) {
      await _body(r);
      thumbs.add(key);
      return _json(r, {});
    }
    if (r.method == 'POST' && p.contains('/albums/') && p.endsWith('/items')) {
      final b = jsonDecode(utf8.decode(await _body(r))) as Map<String, dynamic>;
      if (failAlbumAdd) return _json(r, {'error': 'x'}, 500);
      final albumId =
          Uri.decodeComponent(p.split('/albums/')[1].split('/').first);
      albumAdds
          .putIfAbsent(albumId, () => [])
          .addAll([for (final k in b['keys'] as List) k as String]);
      return _json(r, {});
    }
    if (r.method == 'PUT' && p.endsWith('/objects')) {
      final body = await _body(r);
      if (failPutStatus != 0) return _json(r, {'error': 'x'}, failPutStatus);
      if (key == holdPutKey) {
        if (!holdPutSeen.isCompleted) holdPutSeen.complete();
        await holdPutRelease.future;
      }
      if (objects.containsKey(key)) return _json(r, {'error': 'exists'}, 409);
      objects[key!] = body;
      return _json(r, {});
    }
    if (p.endsWith('/objects/multipart') && r.method == 'POST') {
      creates++;
      final b = jsonDecode(utf8.decode(await _body(r))) as Map<String, dynamic>;
      if (objects.containsKey(b['key'])) return _json(r, {'error': 'exists'}, 409);
      final id = 'up${++_upload}';
      _parts[id] = {};
      return _json(r, {'uploadId': id});
    }
    if (p.endsWith('/objects/multipart/part') && r.method == 'PUT') {
      final body = await _body(r);
      final n = int.parse(r.uri.queryParameters['part']!);
      partsRequested.add('${r.uri.queryParameters['uploadId']}#$n');
      if (holdPart == n) {
        await holdRelease.future;
        return;
      }
      final parts = _parts[r.uri.queryParameters['uploadId']];
      if (parts == null) return _json(r, {'error': 'no such upload'}, 404);
      parts[n] = body;
      partsSeen.add('${r.uri.queryParameters['uploadId']}#$n');
      return _json(r, {'partNumber': n, 'etag': 'e$n'});
    }
    if (p.endsWith('/objects/multipart/complete')) {
      final b = jsonDecode(utf8.decode(await _body(r))) as Map<String, dynamic>;
      completesSeen++;
      if (holdComplete) {
        if (!holdCompleteSeen.isCompleted) holdCompleteSeen.complete();
        await holdCompleteRelease.future;
      }
      // 本物の completeCreateOnly と同じく、完了の直前に同名があれば 409
      if (objects.containsKey(b['key'])) return _json(r, {'error': 'exists'}, 409);
      final parts = _parts[b['uploadId']]!;
      final all = BytesBuilder();
      for (final e in (b['parts'] as List)) {
        all.add(parts[(e as Map)['partNumber']]!);
      }
      objects[b['key'] as String] = all.takeBytes();
      return _json(r, {});
    }
    if (p.endsWith('/objects/multipart/abort')) {
      final b = jsonDecode(utf8.decode(await _body(r))) as Map<String, dynamic>;
      aborts.add(b['uploadId'] as String);
      return _json(r, {});
    }
    r.response.statusCode = 404;
    await r.response.close();
  }
}

/// 行ごとの台帳をメモリで真似る。実装は TransferLedger と同じ3関数だけ。
class MemLedger implements TransferLedger {
  final Map<String, String> rows = {};
  // 規模テストで「書いた量が件数に比例する」ことを見る
  int bytesWritten = 0;
  @override
  Future<List<Map<String, Object?>>> readRows() async => [
        for (final j in rows.values)
          Map<String, Object?>.from(jsonDecode(j) as Map),
      ];
  @override
  Future<void> writeRow(String id, String json) async {
    rows[id] = json;
    bytesWritten += json.length;
  }

  @override
  Future<void> deleteRow(String id) async {
    rows.remove(id);
  }

  /// テストで行を1つ置く（旧 `value = jsonEncode([m])` と同じ意味）
  void put(Map<String, Object?> m) => rows[m['id'] as String] = jsonEncode(m);
}

/// 旧形式（1つの文字列に全行）の移し元をメモリで真似る
class MemLegacyLedger implements LedgerStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String json) async => value = json;
}

/// 書き込み失敗を起こせる台帳。失敗しても件数は数える
class FailingWriteLedger extends MemLedger {
  bool failWrites = false;
  int writeCount = 0;
  @override
  Future<void> writeRow(String id, String json) async {
    writeCount++;
    if (failWrites) throw StateError('write failed');
    await super.writeRow(id, json);
  }
}

/// 指定した条件の書き込みを 1 回だけ止めておける台帳（完了の書き込みが遅い端末を真似る）。
/// holdWhen には書き込み後の全行を旧形式と同じ配列JSONにした文字列を渡す
class GateLedger extends MemLedger {
  bool Function(String json)? holdWhen;
  final Completer<void> held = Completer<void>();
  final Completer<void> release = Completer<void>();

  String get _all =>
      jsonEncode([for (final j in rows.values) jsonDecode(j)]);

  Future<void> _maybeHold() async {
    final cond = holdWhen;
    if (cond != null && cond(_all)) {
      holdWhen = null;
      held.complete();
      await release.future;
    }
  }

  @override
  Future<void> writeRow(String id, String json) async {
    await super.writeRow(id, json);
    await _maybeHold();
  }

  @override
  Future<void> deleteRow(String id) async {
    super.deleteRow(id);
    await _maybeHold();
  }
}

class MemKv implements SecretKv {
  final Map<String, String> values = {};
  @override
  Future<String?> get(String key) async => values[key];
  @override
  Future<void> set(String key, String value) async => values[key] = value;
}

Uint8List bytesOf(int n, [int seed = 3]) =>
    Uint8List.fromList(List.generate(n, (i) => (i * 7 + seed) & 0xff));

Future<void> until(bool Function() cond, {String? what, int tries = 500}) async {
  for (var i = 0; i < tries; i++) {
    if (cond()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('timed out waiting for ${what ?? 'condition'}');
}

/// 退避ファイルの delete だけを遅らせる File。完了通知が掃除より先に出る順序を決定的に作る。
/// キューが使う操作だけ転送する（未対応の操作は noSuchMethod で落とし、黙って素通りさせない）。
class _SlowDeleteFile implements File {
  _SlowDeleteFile(this._inner, this.delay);
  final File _inner;
  final Duration delay;

  @override
  String get path => _inner.path;

  @override
  Future<bool> exists() => _inner.exists();

  @override
  Future<int> length() => _inner.length();

  @override
  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) =>
      _inner.openWrite(mode: mode, encoding: encoding);

  @override
  Future<Uint8List> readAsBytes() => _inner.readAsBytes();

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _inner.open(mode: mode);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    await Future<void>.delayed(delay);
    return _inner.delete(recursive: recursive);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _SlowDeleteOverrides extends IOOverrides {
  _SlowDeleteOverrides(this.delay);
  final Duration delay;

  @override
  File createFile(String path) => path.contains('/stage/')
      ? _SlowDeleteFile(super.createFile(path), delay)
      : super.createFile(path);
}

/// 退避ファイルの delete が永久に返らない File。掃除が止まった時も完了が報告されることを見る。
class _HangDeleteFile extends _SlowDeleteFile {
  _HangDeleteFile(File inner, this.never) : super(inner, Duration.zero);
  final Completer<void> never;

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    await never.future;
    return this;
  }
}

final class _HangDeleteOverrides extends IOOverrides {
  _HangDeleteOverrides(this.never);
  final Completer<void> never;

  @override
  File createFile(String path) => path.contains('/stage/')
      ? _HangDeleteFile(super.createFile(path), never)
      : super.createFile(path);
}

const _wifi =
    NetState(online: true, wifi: true, metered: false, dataSaver: false);
const _mobile =
    NetState(online: true, wifi: false, metered: true, dataSaver: false);
const _saverServed = NetState(
    online: true,
    wifi: false,
    metered: true,
    dataSaver: true,
    serviceRunning: true);
const _saver =
    NetState(online: true, wifi: false, metered: true, dataSaver: true);
const _upOnly = TransferNetPolicy(uploadWifiOnly: true);
const _downOnly = TransferNetPolicy(downloadWifiOnly: true);

void main() {
  late FakeWorker w;
  late ApiClient api;
  late Directory tmp;
  late MemLedger ledger;
  late MemLegacyLedger legacy;
  late MemKv secrets;
  late OfflineStore offline;
  final queues = <TransferQueue>[];

  TransferQueue make({
    int threshold = 1024,
    int part = 1024,
    Duration stagedDeleteTimeout = const Duration(seconds: 5),
    FileThumbMaker? makeThumb,
    int stageParallel = 2,
    Duration thumbTimeout = const Duration(seconds: 20),
    Duration ledgerRetryDelay = const Duration(milliseconds: 20),
    Future<bool> Function(Uint8List bytes)? canDecode,
    UriStager? uriStager,
    UriTaker? uriTaker,
    UriReleaser? uriReleaser,
  }) {
    final q = TransferQueue(
      api: ApiClientTransferApi(api),
      offline: offline,
      ledger: ledger,
      legacyLedger: legacy,
      secrets: secrets,
      stageDir: () async => Directory('${tmp.path}/stage'),
      persist: true,
      multipartThreshold: threshold,
      partSize: part,
      netRetryDelay: const Duration(milliseconds: 50),
      ledgerRetryDelay: ledgerRetryDelay,
      stagedDeleteTimeout: stagedDeleteTimeout,
      makeThumb: makeThumb,
      stageParallel: stageParallel,
      thumbTimeout: thumbTimeout,
      canDecode: canDecode,
      uriStager: uriStager ?? (uri, dest) => throw StateError('no stager'),
      uriTaker: uriTaker ?? (uri) async => false,
      uriReleaser: uriReleaser ?? (uri) async => false,
      configured: () => api.conn != null,
    );
    queues.add(q);
    return q;
  }

  Future<String> source(String name, Uint8List data) async {
    final f = File('${tmp.path}/picked-$name');
    await f.writeAsBytes(data);
    return f.path;
  }

  setUp(() async {
    w = FakeWorker();
    await w.start();
    api = ApiClient()..setConnection(Connection(w.base, 'tok'));
    tmp = await Directory.systemTemp.createTemp('r2g-queue-test-');
    ledger = MemLedger();
    legacy = MemLegacyLedger();
    secrets = MemKv();
    offline = OfflineStore(
        kv: MemKv(), dir: () async => Directory('${tmp.path}/offline'));
  });

  tearDown(() async {
    if (!w.holdPutRelease.isCompleted) w.holdPutRelease.complete();
    if (!w.holdCompleteRelease.isCompleted) w.holdCompleteRelease.complete();
    for (final q in queues) {
      q.dispose();
    }
    queues.clear();
    if (!w.holdRelease.isCompleted) w.holdRelease.complete();
    await w.stop();
    await tmp.delete(recursive: true);
  });

  group('アップロード', () {
    test('選んだファイルは退避してから上がり、終わったら退避ファイルと台帳から消える', () async {
      final q = make();
      await q.restore();
      final data = bytesOf(500);
      final path = await source('a.jpg', data);
      await q.enqueueUploads('lib', [
        UploadSource(name: 'a.jpg', size: 500, mime: 'image/jpeg', path: path),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.objects['a.jpg'], data);
      expect(Directory('${tmp.path}/stage').listSync(), isEmpty);
      expect(ledger.rows, isEmpty);
      // 元のファイルには触らない
      expect(File(path).existsSync(), isTrue);
    });

    test('名前に # と ? が在ってもそのままのキーで上がる（URL 用の切り取りはしない）',
        () async {
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: '夏 #1.jpg', size: 3, mime: 'image/jpeg', bytes: bytesOf(3)),
        UploadSource(
            name: '写真?.png', size: 3, mime: 'image/png', bytes: bytesOf(3)),
      ]);
      await until(() => q.tasks.every((t) => t.status == TransferStatus.done));
      expect(w.objects.keys, containsAll(['夏 #1.jpg', '写真?.png']));
    });

    test('content:// の元は退避の口から写して上がり、台帳に URI を残す', () async {
      final staged = <String>[];
      final q = make(uriStager: (uri, dest) async {
        expect(uri, 'content://media/1');
        staged.add(dest);
        await File(dest).writeAsBytes(bytesOf(500));
      });
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(staged, isNotEmpty);
      expect(w.objects['a.jpg'], bytesOf(500));
      expect(ledger.rows, isEmpty);
    });

    test('持続権利のある content:// は退避前でも台帳から復帰する', () async {
      final neverCopied = Completer<void>();
      final first = make(
        uriStager: (uri, dest) async {
          await neverCopied.future;
        },
        uriTaker: (uri) async => true,
      );
      await first.restore();
      await first.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => first.stagingCount == 1, what: 'staging');
      expect(ledger.rows['u1'], contains('"persistedUri":true'));
      first.dispose();
      queues.remove(first);

      final second = make(uriStager: (uri, dest) async {
        expect(uri, 'content://media/1');
        await File(dest).writeAsBytes(bytesOf(500));
      });
      await second.restore();
      expect(second.tasks.single.sourceUri, 'content://media/1');
      expect(second.tasks.single.persistedUri, isTrue);
      await until(() => second.tasks.single.status == TransferStatus.done);
      expect(w.objects['a.jpg'], bytesOf(500));
    });

    test('後続の権利取得を止めている間も、取得済みの行は台帳から復帰できる', () async {
      final secondTakeStarted = Completer<void>();
      final secondTake = Completer<void>();
      final neverCopied = Completer<void>();
      var takeCalls = 0;
      final first = make(
        uriStager: (uri, dest) async {
          await neverCopied.future;
        },
        uriTaker: (uri) async {
          takeCalls++;
          if (takeCalls == 2) {
            secondTakeStarted.complete();
            await secondTake.future;
          }
          return true;
        },
      );
      await first.restore();
      var notifications = 0;
      first.addListener(() {
        notifications++;
      });
      final enqueue = first.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
        UploadSource(
            name: 'b.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/2'),
      ]);
      await secondTakeStarted.future;
      expect(notifications, greaterThan(0));
      expect(first.hasActiveWork, isTrue);
      expect(ledger.rows['u1'], contains('"persistedUri":true'));

      final restarted = make(uriStager: (uri, dest) async {
        await neverCopied.future;
      });
      await restarted.restore();
      expect(restarted.tasks.single.id, 'u1');
      expect(restarted.tasks.single.sourceUri, 'content://media/1');
      expect(restarted.tasks.single.persistedUri, isTrue);

      secondTake.complete();
      await enqueue;
    });

    test('追加中に完了した URI の持続権利は、後続の取得を待たずに返す', () async {
      final secondTakeStarted = Completer<void>();
      final secondTake = Completer<void>();
      final secondCopy = Completer<void>();
      final released = <String>[];
      var takeCalls = 0;
      final q = make(
        uriStager: (uri, dest) async {
          if (uri == 'content://media/1') {
            await File(dest).writeAsBytes(bytesOf(500));
          } else {
            await secondCopy.future;
            await File(dest).writeAsBytes(bytesOf(500, 4));
          }
        },
        uriTaker: (uri) async {
          takeCalls++;
          if (takeCalls == 2) {
            secondTakeStarted.complete();
            await secondTake.future;
          }
          return true;
        },
        uriReleaser: (uri) async {
          released.add(uri);
          return true;
        },
      );
      await q.restore();
      final enqueue = q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
        UploadSource(
            name: 'b.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/2'),
      ]);
      await secondTakeStarted.future;
      await until(
          () => q.tasks.any((t) =>
              t.name == 'a.jpg' && t.status == TransferStatus.done),
          what: 'first upload done');
      await until(() => !ledger.rows.containsKey('u1'),
          what: 'first ledger delete');
      await until(() => released.contains('content://media/1'),
          what: 'first permission release');
      expect(released, isNot(contains('content://media/2')));
      expect(q.hasActiveWork, isTrue);

      secondTake.complete();
      await enqueue;

      secondCopy.complete();
      await until(
          () => q.tasks.any((t) =>
              t.name == 'b.jpg' && t.status == TransferStatus.done),
          what: 'second upload done');
    });

    test('同じ URI の取り直し中に終わった行の返却は、取り直し後に再判定する', () async {
      final firstCopy = Completer<void>();
      final secondTakeStarted = Completer<void>();
      final secondTake = Completer<void>();
      final released = <String>[];
      var takeCalls = 0;
      var stageCalls = 0;
      final q = make(
        uriStager: (uri, dest) async {
          stageCalls++;
          if (stageCalls == 1) await firstCopy.future;
          await File(dest).writeAsBytes(bytesOf(500, stageCalls));
        },
        uriTaker: (uri) async {
          takeCalls++;
          if (takeCalls == 2) {
            secondTakeStarted.complete();
            await secondTake.future;
            return false;
          }
          return true;
        },
        uriReleaser: (uri) async {
          released.add(uri);
          return true;
        },
      );
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      final second = q.enqueueUploads('lib', [
        UploadSource(
            name: 'b.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await secondTakeStarted.future;
      firstCopy.complete();
      await until(
          () => q.tasks.any((t) =>
              t.name == 'a.jpg' && t.status == TransferStatus.done),
          what: 'first upload done');
      await until(() => !ledger.rows.containsKey('u1'),
          what: 'first ledger delete');
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(released, isEmpty);

      secondTake.complete();
      await second;
      await until(() => released.contains('content://media/1'),
          what: 'deferred permission release');
      await until(
          () => q.tasks.any((t) =>
              t.name == 'b.jpg' && t.status == TransferStatus.done),
          what: 'second upload done');
    });

    test('持続権利は退避の台帳確定の後に返し、台帳から外す', () async {
      w.holdPutKey = 'a.jpg';
      var sawStagedLedgerBeforeRelease = false;
      final released = <String>[];
      final q = make(
        uriStager: (uri, dest) async {
          await File(dest).writeAsBytes(bytesOf(500));
        },
        uriTaker: (uri) async => true,
        uriReleaser: (uri) async {
          sawStagedLedgerBeforeRelease =
              ledger.rows['u1']?.contains('"stagedPath"') ?? false;
          released.add(uri);
          return true;
        },
      );
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => released.isNotEmpty, what: 'permission release');
      expect(sawStagedLedgerBeforeRelease, isTrue);
      await until(
          () => !(ledger.rows['u1']?.contains('"sourceUri"') ?? false),
          what: 'ledger without source uri');
      expect(released, ['content://media/1']);
      expect(q.tasks.single.persistedUri, isFalse);
      w.holdPutRelease.complete();
      await until(() => q.tasks.single.status == TransferStatus.done);
    });

    test('持続権利の返却前に落ちた行は、次の起動で返却を仕上げる', () async {
      w.holdPutKey = 'a.jpg';
      final releaseGate = Completer<void>();
      var firstReleaseCalls = 0;
      final first = make(
        uriStager: (uri, dest) async {
          await File(dest).writeAsBytes(bytesOf(500));
        },
        uriTaker: (uri) async => true,
        uriReleaser: (uri) async {
          firstReleaseCalls++;
          await releaseGate.future;
          return true;
        },
      );
      await first.restore();
      await first.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => firstReleaseCalls == 1, what: 'first release');
      expect(ledger.rows['u1'], contains('"stagedPath"'));
      first.dispose();
      queues.remove(first);

      final released = <String>[];
      final second = make(uriReleaser: (uri) async {
        released.add(uri);
        return true;
      });
      await second.restore();
      expect(released, ['content://media/1']);
      await until(
          () => !(ledger.rows['u1']?.contains('"sourceUri"') ?? false),
          what: 'ledger without source uri');
      expect(second.tasks.single.persistedUri, isFalse);
      w.holdPutRelease.complete();
      await until(() => second.tasks.single.status == TransferStatus.done);
    });

    test('同じ URI の再選択は返却の後に持続権利を取り直す', () async {
      w.holdPutKey = 'a.jpg';
      final events = <String>[];
      final releaseGate = Completer<void>();
      final neverCopied = Completer<void>();
      var takeCalls = 0;
      var stageCalls = 0;
      final q = make(
        uriStager: (uri, dest) async {
          stageCalls++;
          if (stageCalls == 1) {
            await File(dest).writeAsBytes(bytesOf(500));
          } else {
            await neverCopied.future;
          }
        },
        uriTaker: (uri) async {
          takeCalls++;
          events.add('take$takeCalls');
          return true;
        },
        uriReleaser: (uri) async {
          events.add('releaseStart');
          await releaseGate.future;
          events.add('releaseEnd');
          return true;
        },
      );
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => events.contains('releaseStart'), what: 'first release');

      final secondFuture = q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(events, isNot(contains('take2')));
      releaseGate.complete();
      await secondFuture;
      expect(events.indexOf('take2'), greaterThan(events.indexOf('releaseEnd')));
      expect(ledger.rows['u2'], contains('"persistedUri":true'));

      q.dispose();
      queues.remove(q);
      final restoreGate = Completer<void>();
      final restored = make(uriStager: (uri, dest) async {
        await restoreGate.future;
        await File(dest).writeAsBytes(bytesOf(500));
      });
      await restored.restore();
      final row = restored.tasks.firstWhere((t) => t.id == 'u2');
      expect(row.sourceUri, 'content://media/1');
      expect(row.persistedUri, isTrue);
      restoreGate.complete();
    });

    test('権利取得の途中でも、取得済みの行は台帳へ残る', () async {
      const firstUri = 'content://media/1';
      const secondUri = 'content://media/2';
      final secondTake = Completer<void>();
      final taken = <String>[];
      w.holdPutKey = 'a.jpg';
      final q = make(
        uriStager: (uri, dest) async {
          await File(dest).writeAsBytes(bytesOf(500));
        },
        uriTaker: (uri) async {
          taken.add(uri);
          if (uri == secondUri) await secondTake.future;
          return true;
        },
      );
      await q.restore();
      final enqueue = q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg', size: 500, mime: 'image/jpeg', uri: firstUri),
        UploadSource(
            name: 'b.jpg', size: 500, mime: 'image/jpeg', uri: secondUri),
      ]);
      await until(() => taken.length == 2, what: 'second permission take');

      expect(ledger.rows['u1'], contains('"persistedUri":true'));

      secondTake.complete();
      await enqueue;
      w.holdPutRelease.complete();
    });

    test('退避の台帳書き込みが失敗した間は持続権利を返さず、書き直し後に返す', () async {
      final failing = FailingWriteLedger();
      ledger = failing;
      w.holdPutKey = 'a.jpg';
      final stageGate = Completer<void>();
      final released = <String>[];
      var sawStagedLedgerBeforeRelease = false;
      final q = make(
        uriStager: (uri, dest) async {
          await stageGate.future;
          await File(dest).writeAsBytes(bytesOf(500));
        },
        uriTaker: (uri) async => true,
        uriReleaser: (uri) async {
          sawStagedLedgerBeforeRelease =
              ledger.rows['u1']?.contains('"stagedPath"') ?? false;
          released.add(uri);
          return true;
        },
      );
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      failing.failWrites = true;
      stageGate.complete();
      await until(() => failing.writeCount >= 2, what: 'failed staged write');
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(released, isEmpty);

      failing.failWrites = false;
      await until(() => released.isNotEmpty, what: 'release after ledger retry');
      expect(sawStagedLedgerBeforeRelease, isTrue);
      w.holdPutRelease.complete();
    });

    test('同じ URI の片方の台帳書き込み中は持続権利を返さない', () async {
      final gate = GateLedger();
      ledger = gate;
      w.holdPutKey = 'a.jpg';
      final released = <String>[];
      final q = make(
        stageParallel: 1,
        uriStager: (uri, dest) async {
          await File(dest).writeAsBytes(bytesOf(500));
        },
        uriTaker: (uri) async => true,
        uriReleaser: (uri) async {
          released.add(uri);
          return true;
        },
      );
      gate.holdWhen = (json) =>
          json.contains('"id":"u2"') && json.contains('"stagedPath"');
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await gate.held.future;
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(released, isEmpty);

      gate.release.complete();
      await until(() => released.isNotEmpty, what: 'permission release');
      expect(ledger.rows['u2'], contains('"stagedPath"'));
      w.holdPutRelease.complete();
    });

    test('content:// の行は退避が済むまで台帳へ確定しない', () async {
      final copyGate = Completer<void>();
      w.holdPutKey = 'a.jpg';
      final q = make(uriStager: (uri, dest) async {
        await copyGate.future;
        await File(dest).writeAsBytes(bytesOf(500));
      });
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => q.stagingCount == 1, what: 'staging');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ledger.rows, isEmpty);

      copyGate.complete();
      await w.holdPutSeen.future;
      expect(ledger.rows['u1'], contains('"stagedPath"'));
      w.holdPutRelease.complete();
      await until(() => q.tasks.single.status == TransferStatus.done);
    });

    test('content:// は退避後の台帳確定が終わるまで送信を始めない', () async {
      final gate = GateLedger();
      ledger = gate;
      gate.holdWhen = (all) =>
          all.contains('"id":"u2"') && all.contains('"stagedPath"');
      w.holdPutKey = 'a.jpg';
      final q = make(uriStager: (uri, dest) async {
        await File(dest).writeAsBytes(bytesOf(500));
      });
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg', size: 1, mime: 'image/jpeg', bytes: bytesOf(1)),
        UploadSource(
            name: 'b.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await w.holdPutSeen.future;
      await gate.held.future;

      w.holdPutRelease.complete();
      await until(() => q.tasks.first.status == TransferStatus.done,
          what: 'first upload');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(w.objects.containsKey('b.jpg'), isFalse);

      gate.release.complete();
      await until(() => q.tasks[1].status == TransferStatus.done,
          what: 'staged upload');
      expect(w.objects['b.jpg'], bytesOf(500));
    });

    test('content:// の退避途中で落ちた行は失敗として確定しない', () async {
      final copyGate = Completer<void>();
      final first = make(uriStager: (uri, dest) async {
        await copyGate.future;
        await File(dest).writeAsBytes(bytesOf(500));
      });
      await first.restore();
      await first.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => first.stagingCount == 1, what: 'staging');
      first.dispose();
      queues.remove(first);

      final second = make();
      await second.restore();
      expect(second.tasks, isEmpty);
      expect(ledger.rows, isEmpty);
    });

    test('content:// の退避中に一時停止しても、退避後は止めたまま台帳へ残る', () async {
      final copyGate = Completer<void>();
      final first = make(uriStager: (uri, dest) async {
        await copyGate.future;
        await File(dest).writeAsBytes(bytesOf(500));
      });
      await first.restore();
      await first.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => first.stagingCount == 1, what: 'staging');
      first.pause('u1');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ledger.rows, isEmpty);

      copyGate.complete();
      await until(() =>
          first.tasks.single.status == TransferStatus.paused &&
          (ledger.rows['u1']?.contains('"stagedPath"') ?? false));
      first.dispose();
      queues.remove(first);

      final second = make();
      await second.restore();
      expect(second.tasks.single.status, TransferStatus.paused);
      second.resume('u1');
      await until(() => second.tasks.single.status == TransferStatus.done);
      expect(w.objects['a.jpg'], bytesOf(500));
    });

    test('content:// は退避済みの行だけ再起動後も失われない', () async {
      final uris = [for (var i = 0; i < 50; i++) 'content://media/$i'];
      final first = make(uriStager: (uri, dest) async {
        final n = uris.indexOf(uri) + 1;
        await File(dest).writeAsBytes(bytesOf(500, n));
      });
      await first.restore();
      first.setOnline(false);
      await first.enqueueUploads('lib', [
        for (var i = 0; i < uris.length; i++)
          UploadSource(
              name: 'a$i.jpg',
              size: 500,
              mime: 'image/jpeg',
              uri: uris[i]),
      ]);
      await until(() =>
          first.tasks.every((t) => t.status == TransferStatus.queued) &&
          ledger.rows.length == uris.length);
      first.dispose();
      queues.remove(first);

      final second = make();
      await second.restore();
      await until(() => second.tasks.every((t) => t.status == TransferStatus.done),
          what: 'restored uploads');
      expect(second.tasks, hasLength(uris.length));
      expect(w.objects, hasLength(uris.length));
      for (var i = 0; i < uris.length; i++) {
        expect(w.objects['a$i.jpg'], bytesOf(500, i + 1));
      }
    });

    test('content:// の写しに失敗した行は失敗になり、次の起動で再選を促す', () async {
      final q = make(uriStager: (uri, dest) async {
        throw const FileSystemException('permission lost');
      });
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.error);
      // 再起動をまたぐと content:// の権利は消えているので、戻せない失敗の行になる
      final q2 = make();
      await q2.restore();
      await until(() => q2.tasks.isNotEmpty);
      expect(q2.tasks.single.status, TransferStatus.error);
      expect(q2.tasks.single.error, contains('もう一度ファイルを選んでください'));
    });

    test('退避失敗の content:// 行は接続切り替えの一時停止で消えない', () async {
      final q = make(uriStager: (uri, dest) async {
        throw const FileSystemException('permission lost');
      });
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            uri: 'content://media/1'),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.error);
      q.pauseUnsent();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(q.tasks.single.status, TransferStatus.error);
      expect(ledger.rows['u1'], contains('"status":"error"'));
      q.dispose();
      queues.remove(q);

      final q2 = make();
      await q2.restore();
      await until(() => q2.tasks.isNotEmpty);
      expect(q2.tasks.single.status, TransferStatus.error);
      expect(q2.tasks.single.error, contains('もう一度ファイルを選んでください'));
    });

    test('退避失敗の reader 行は接続切り替えの一時停止で消えない', () async {
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 500,
            mime: 'image/jpeg',
            reader: () => Stream<List<int>>.error(
                const FileSystemException('permission lost'))),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.error);
      q.pauseUnsent();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(q.tasks.single.status, TransferStatus.error);
      expect(ledger.rows['u1'], contains('"status":"error"'));
      q.dispose();
      queues.remove(q);

      final q2 = make();
      await q2.restore();
      await until(() => q2.tasks.isNotEmpty);
      expect(q2.tasks.single.status, TransferStatus.error);
      expect(q2.tasks.single.error, contains('もう一度ファイルを選んでください'));
    });

    test('アルバムを選んで上げると、確定したキーがそのアルバムに入る', () async {
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(name: 'a.jpg', size: 3, mime: 'image/jpeg', bytes: bytesOf(3)),
      ], albumId: 'al1');
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.albumAdds, {'al1': ['a.jpg']});
      expect(q.tasks.single.albumAdded, isTrue);
      expect(q.tasks.single.albumError, isNull);
    });

    test('同名で改名された時は、改名後のキーがアルバムに入る', () async {
      w.objects['a.jpg'] = bytesOf(9);
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(name: 'a.jpg', size: 3, mime: 'image/jpeg', bytes: bytesOf(3)),
      ], albumId: 'al1');
      await until(() => q.tasks.single.status == TransferStatus.done);
      // サーバーが確定した名前（name (2)）で入る。選んだ時の名前ではない
      expect(w.albumAdds, {'al1': ['a (2).jpg']});
      expect(w.objects['a (2).jpg'], isNotNull);
    });

    test('アルバムへの追加だけ失敗しても、物は完了のまま残り上げ直しにならない', () async {
      w.failAlbumAdd = true;
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(name: 'a.jpg', size: 3, mime: 'image/jpeg', bytes: bytesOf(3)),
      ], albumId: 'al1');
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.objects['a.jpg'], isNotNull);
      expect(q.tasks.single.albumError, isNotNull);
      expect(rowOfTask(q.tasks.single, q, online: true).label, contains('アルバム'));
    });

    test('アルバム追加の前に落とされても、次の起動で入れ直す', () async {
      // 送り済み（キー確定）だがアルバム未追加の行を台帳に残す
      ledger.put({
        'id': 'u1',
        'kind': 'up',
        'lib': 'lib',
        'name': 'a.jpg',
        'size': 3,
        'mime': 'image/jpeg',
        'status': 'queued',
        'key': 'a.jpg',
        'albumId': 'al9',
        'stagedPath': await source('rest.jpg', bytesOf(3)),
      });
      w.objects['a.jpg'] = bytesOf(3);
      final q = make();
      await q.restore();
      await q.idle();
      expect(w.albumAdds, {'al9': ['a.jpg']});
      expect(q.tasks.single.status, TransferStatus.done);
      expect(q.tasks.single.albumError, isNull);
    });

    test('完了を報告した時点で退避ファイルは消えている（掃除が遅くても）', () async {
      await IOOverrides.runWithIOOverrides(() async {
        final q = make();
        await q.restore();
        final path = await source('slow.jpg', bytesOf(500));
        await q.enqueueUploads('lib', [
          UploadSource(name: 'slow.jpg', size: 500, mime: 'image/jpeg', path: path),
        ]);
        await until(() => q.tasks.single.status == TransferStatus.done);
        expect(Directory('${tmp.path}/stage').listSync(), isEmpty);
      }, _SlowDeleteOverrides(const Duration(milliseconds: 300)));
    });

    test('退避ファイルの削除中に一時停止・再開しても、退避し直さずに完了する', () async {
      await IOOverrides.runWithIOOverrides(() async {
        final q = make();
        await q.restore();
        final path = await source('pr.jpg', bytesOf(500));
        await q.enqueueUploads('lib', [
          UploadSource(name: 'pr.jpg', size: 500, mime: 'image/jpeg', path: path),
        ]);
        final t = q.tasks.single;
        await until(() => t.status == TransferStatus.running && t.stagedPath == null,
            what: 'staged delete');
        q.pause(t.id);
        q.resume(t.id);
        await q.idle();
        expect(t.status, TransferStatus.done);
        expect(t.stagedPath, isNull);
        expect(Directory('${tmp.path}/stage').listSync(), isEmpty);
        expect(ledger.rows, isEmpty);
        expect(w.objects.keys.toList(), ['pr.jpg']);
      }, _SlowDeleteOverrides(const Duration(milliseconds: 300)));
    });

    test('退避ファイルの削除中に取り消し・やり直しをしても、退避し直さずに完了する', () async {
      await IOOverrides.runWithIOOverrides(() async {
        final q = make();
        await q.restore();
        final path = await source('cr.jpg', bytesOf(500));
        await q.enqueueUploads('lib', [
          UploadSource(name: 'cr.jpg', size: 500, mime: 'image/jpeg', path: path),
        ]);
        final t = q.tasks.single;
        await until(() => t.status == TransferStatus.running && t.stagedPath == null,
            what: 'staged delete');
        final cancelling = q.cancel(t.id);
        q.retry(t.id);
        await cancelling;
        await q.idle();
        expect(q.tasks.single, same(t));
        expect(t.status, TransferStatus.done);
        expect(t.stagedPath, isNull);
        expect(Directory('${tmp.path}/stage').listSync(), isEmpty);
        expect(ledger.rows, isEmpty);
        expect(w.objects.keys.toList(), ['cr.jpg']);
      }, _SlowDeleteOverrides(const Duration(milliseconds: 300)));
    });

    test('サムネ作成中に一時停止し、退避ファイルの削除中に再開しても、退避し直さずに完了する', () async {
      final gate = Completer<void>();
      var thumbStarted = false;
      await IOOverrides.runWithIOOverrides(() async {
        final q = make(makeThumb: (file, mime) async {
          thumbStarted = true;
          await gate.future;
          return null;
        });
        await q.restore();
        final path = await source('tp.jpg', bytesOf(500));
        await q.enqueueUploads('lib', [
          UploadSource(name: 'tp.jpg', size: 500, mime: 'image/jpeg', path: path),
        ]);
        final t = q.tasks.single;
        await until(() => thumbStarted, what: 'thumb');
        q.pause(t.id);
        expect(t.status, TransferStatus.paused);
        gate.complete();
        await until(() => q.isCompleting(t.id) && t.stagedPath == null,
            what: 'staged delete');
        final row = rowOfTask(t, q, online: true);
        expect(row.onResume, isNull);
        expect(row.onPause, isNull);
        expect(row.onCancel, isNull);
        q.resume(t.id);
        expect(t.status, TransferStatus.paused, reason: '完了待ちの行は退避し直さない');
        await q.idle();
        expect(t.status, TransferStatus.done);
        expect(t.stagedPath, isNull);
        expect(Directory('${tmp.path}/stage').listSync(), isEmpty);
        expect(ledger.rows, isEmpty);
        expect(w.objects.keys.toList(), ['tp.jpg']);
      }, _SlowDeleteOverrides(const Duration(milliseconds: 300)));
    });

    test('完了待ちの間は一時停止・取り消しのボタンを出さない', () async {
      await IOOverrides.runWithIOOverrides(() async {
        final q = make();
        await q.restore();
        final path = await source('bt.jpg', bytesOf(500));
        await q.enqueueUploads('lib', [
          UploadSource(name: 'bt.jpg', size: 500, mime: 'image/jpeg', path: path),
        ]);
        final t = q.tasks.single;
        final before = rowOfTask(t, q, online: true);
        expect(before.onPause, isNotNull);
        expect(before.onCancel, isNotNull);
        await until(() => q.isCompleting(t.id), what: 'completing');
        final during = rowOfTask(t, q, online: true);
        expect(during.status, TransferStatus.running);
        expect(during.onPause, isNull);
        expect(during.onCancel, isNull);
        await q.idle();
        expect(q.isCompleting(t.id), isFalse);
        expect(t.status, TransferStatus.done);
      }, _SlowDeleteOverrides(const Duration(milliseconds: 300)));
    });

    test('退避ファイルの削除が返らなくても完了を報告し、残りは起動時の掃除に任せる', () async {
      final never = Completer<void>();
      await IOOverrides.runWithIOOverrides(() async {
        final q = make(stagedDeleteTimeout: const Duration(milliseconds: 100));
        await q.restore();
        final path = await source('hang.jpg', bytesOf(500));
        await q.enqueueUploads('lib', [
          UploadSource(name: 'hang.jpg', size: 500, mime: 'image/jpeg', path: path),
        ]);
        await until(() => q.tasks.single.status == TransferStatus.done);
        await q.idle();
        expect(q.hasActiveWork, isFalse);
        expect(ledger.rows, isEmpty);
        // 消せなかったファイルは残る（起動時の掃除の対象）
        expect(Directory('${tmp.path}/stage').listSync(), isNotEmpty);
      }, _HangDeleteOverrides(never));
    });

    test('同名があれば「name (2)」で上げる', () async {
      w.objects['a.jpg'] = Uint8List(1);
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(name: 'a.jpg', size: 3, mime: 'image/jpeg', bytes: bytesOf(3)),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.objects['a (2).jpg'], bytesOf(3));
    });

    test('大きいファイルは multipart で分けて上がる', () async {
      final q = make();
      await q.restore();
      final data = bytesOf(2500);
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'v.mp4', size: 2500, mime: 'video/mp4', path: await source('v.mp4', data)),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.objects['v.mp4'], data);
      expect(w.partsSeen, ['up1#1', 'up1#2', 'up1#3']);
    });

    test('アプリが落とされても、次の起動で続きのパートから上げ直す', () async {
      w.holdPart = 2;
      final first = make();
      await first.restore();
      final data = bytesOf(2500);
      await first.enqueueUploads('lib', [
        UploadSource(
            name: 'v.mp4', size: 2500, mime: 'video/mp4', path: await source('v.mp4', data)),
      ]);
      await until(() => w.partsSeen.contains('up1#1'), what: 'part 1');
      await until(() => ledger.rows.values.any((j) => j.contains('"etag":"e1"')),
          what: 'part 1 in ledger');
      // プロセスごと消えた状態を作る（台帳と退避ファイルだけが残る）
      first.dispose();
      queues.remove(first);
      w.holdPart = null;

      final second = make();
      await second.restore();
      await until(() => second.tasks.single.status == TransferStatus.done,
          what: 'resumed upload');
      expect(w.objects['v.mp4'], data);
      // パート1は送り直さず、同じ uploadId の続きを送る
      expect(w.partsSeen.where((p) => p == 'up1#1'), hasLength(1));
      expect(w.partsSeen, containsAll(['up1#2', 'up1#3']));
      expect(w.creates, 1);
      expect(second.tasks.single.fromLedger, isTrue);
    });

    test('複数動画を連続して復元しても同じセッションで続きから送り、二重登録しない', () async {
      w.holdPart = 2;
      final first = make();
      await first.restore();
      final videos = {'a.mp4': bytesOf(2500), 'b.mp4': bytesOf(3100, 9)};
      await first.enqueueUploads('lib', [
        for (final entry in videos.entries)
          UploadSource(
            name: entry.key,
            size: entry.value.length,
            mime: 'video/mp4',
            path: await source(entry.key, entry.value),
          ),
      ]);
      await until(() =>
          w.partsRequested.contains('up1#2') &&
          w.partsRequested.contains('up2#2'));
      first.dispose();
      queues.remove(first);
      await first.idle();

      final second = make();
      await second.restore();
      await until(() =>
          w.partsRequested.where((p) => p == 'up1#2').length == 2 &&
          w.partsRequested.where((p) => p == 'up2#2').length == 2);
      second.dispose();
      queues.remove(second);
      await second.idle();

      w.holdPart = null;
      final third = make();
      final completed = <String>[];
      final sub = third.doneEvents.listen((t) => completed.add(t.name));
      await third.restore();
      await until(() => third.tasks.every((t) => t.status == TransferStatus.done));
      await third.idle();
      await until(() => completed.length == 2);
      await sub.cancel();

      expect(w.objects, videos);
      expect(w.creates, 2);
      expect(w.aborts, isEmpty);
      expect(w.partsSeen.where((p) => p == 'up1#1'), hasLength(1));
      expect(w.partsSeen.where((p) => p == 'up2#1'), hasLength(1));
      expect(completed, unorderedEquals(videos.keys));
      expect(ledger.rows, isEmpty);
      expect(Directory('${tmp.path}/stage').listSync(), isEmpty);
    });

    test('一時停止は退避と確定パートを残し、再開で続きから送る', () async {
      w.holdPart = 2;
      final q = make();
      await q.restore();
      final data = bytesOf(2500);
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'v.mp4', size: 2500, mime: 'video/mp4', path: await source('v.mp4', data)),
      ]);
      await until(() => q.tasks.single.parts.isNotEmpty);
      q.pause(q.tasks.single.id);
      expect(q.tasks.single.status, TransferStatus.paused);
      await q.idle();
      expect(q.tasks.single.status, TransferStatus.paused);
      expect(q.tasks.single.parts.map((p) => p.partNumber), [1]);
      expect(jsonDecode(ledger.rows.values.single)['status'], 'paused');

      w.holdPart = null;
      q.resume(q.tasks.single.id);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.objects['v.mp4'], data);
      expect(w.creates, 1);
    });

    test('サムネ生成中に止められたら、送り先へサムネは上げない', () async {
      final called = Completer<void>();
      final gate = Completer<void>();
      final q = make(makeThumb: (file, mime) async {
        if (!called.isCompleted) called.complete();
        await gate.future;
        return bytesOf(8);
      });
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 4,
            mime: 'image/jpeg',
            path: await source('a.jpg', bytesOf(4))),
      ]);
      await called.future;
      q.pause(q.tasks.single.id);
      gate.complete();
      await until(() => q.tasks.single.finished);
      // 本体は上がり切っているので完了になるが、サムネだけは送られていない
      expect(q.tasks.single.status, TransferStatus.done);
      expect(w.thumbs, isEmpty);
    });

    test('取り消すと multipart を片付け、退避ファイルと行を消す', () async {
      w.holdPart = 2;
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'v.mp4',
            size: 2500,
            mime: 'video/mp4',
            path: await source('v.mp4', bytesOf(2500))),
      ]);
      await until(() => w.partsSeen.contains('up1#1'));
      await q.cancel(q.tasks.single.id);
      expect(q.tasks, isEmpty);
      expect(w.aborts, ['up1']);
      expect(Directory('${tmp.path}/stage').listSync(), isEmpty);
      expect(w.objects, isEmpty);
    });

    test('2 件の完了が重なっても、先に終わった行を台帳へ書き戻さない', () async {
      final gate = GateLedger();
      ledger = gate;
      // b（multipart）は完了要求で、a（単発）は PUT で止めておき、終わる順番を作る
      w.holdComplete = true;
      w.holdPutKey = 'a.jpg';
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg', size: 4, mime: 'image/jpeg',
            path: await source('a.jpg', bytesOf(4))),
        UploadSource(
            name: 'b.mp4', size: 2000, mime: 'video/mp4',
            path: await source('b.mp4', bytesOf(2000, 5))),
      ]);
      await w.holdPutSeen.future;
      await w.holdCompleteSeen.future;
      // a の完了の書き込み（a が抜けて b だけ残る中身）を止める
      gate.holdWhen = (json) =>
          !json.contains('"name":"a.jpg"') && json.contains('"name":"b.mp4"');
      w.holdPutRelease.complete();
      await gate.held.future;
      // a の書き込みが終わる前に b を終わらせる
      w.holdCompleteRelease.complete();
      await until(() => w.objects.containsKey('b.mp4'), what: 'b uploaded');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.release.complete();
      final a = q.tasks.firstWhere((t) => t.name == 'a.jpg');
      final b = q.tasks.firstWhere((t) => t.name == 'b.mp4');
      await until(() =>
          a.status == TransferStatus.done && b.status == TransferStatus.done);
      await q.idle();
      expect(gate.rows, isEmpty);
    });

    test('退避ファイルの削除中に別の行が台帳を書いても、完了待ちの行を転送中で書き戻さない', () async {
      await IOOverrides.runWithIOOverrides(() async {
        w.holdComplete = true;
        w.holdPutKey = 'a.jpg';
        final q = make();
        await q.restore();
        await q.enqueueUploads('lib', [
          UploadSource(
              name: 'a.jpg', size: 4, mime: 'image/jpeg',
              path: await source('a.jpg', bytesOf(4))),
          UploadSource(
              name: 'b.mp4', size: 2000, mime: 'video/mp4',
              path: await source('b.mp4', bytesOf(2000, 5))),
        ]);
        await w.holdPutSeen.future;
        await w.holdCompleteSeen.future;
        final a = q.tasks.firstWhere((t) => t.name == 'a.jpg');
        final b = q.tasks.firstWhere((t) => t.name == 'b.mp4');
        w.holdPutRelease.complete();
        // a が削除待ちに入ってから b の完了の書き込みを走らせる
        await until(() => a.stagedPath == null, what: 'a in staged delete');
        w.holdCompleteRelease.complete();
        await until(() =>
            a.status == TransferStatus.done && b.status == TransferStatus.done);
        await q.idle();
        expect(ledger.rows, isEmpty);
        // 台帳から再起動しても送り直さない
        final r = make();
        await r.restore();
        await r.idle();
        expect(w.objects.keys.toSet(), {'a.jpg', 'b.mp4'});
      }, _SlowDeleteOverrides(const Duration(milliseconds: 500)));
    });

    test('同時に走るのは2件まで', () async {
      w.holdPart = 1;
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        for (final n in ['a', 'b', 'c'])
          UploadSource(
              name: '$n.mp4', size: 2000, mime: 'video/mp4', bytes: bytesOf(2000)),
      ]);
      await until(() => w.creates == 2);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(w.creates, 2);
      expect(q.tasks.where((t) => t.status == TransferStatus.running), hasLength(2));
      expect(q.tasks.last.status, TransferStatus.queued);
    });

    test('元ファイルを退避できないまま落とされた行は、理由つきの失敗として戻す', () async {
      ledger.put({
        'id': 'u7',
        'kind': 'up',
        'lib': 'lib',
        'name': 'gone.jpg',
        'size': 10,
        'loaded': 0,
        'mime': 'image/jpeg',
        'status': 'running',
        'sourcePath': '${tmp.path}/does-not-exist.jpg',
      });
      final q = make();
      await q.restore();
      expect(q.tasks.single.status, TransferStatus.error);
      expect(q.tasks.single.error, TransferQueue.lostSourceMessage);
      // 続けて積んでも id がぶつからない
      final added = await q.enqueueUploads('lib', [
        UploadSource(name: 'n.jpg', size: 1, mime: 'image/jpeg', bytes: bytesOf(1)),
      ]);
      expect(added.single.id, 'u8');
    });
  });

  group('接続の復旧', () {
    test('圏外では待機のまま始めず、回線が戻ると自動で上げる', () async {
      final q = make();
      await q.restore();
      q.setOnline(false);
      await q.enqueueUploads('lib', [
        UploadSource(name: 'a.jpg', size: 3, mime: 'image/jpeg', bytes: bytesOf(3)),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(q.tasks.single.status, TransferStatus.queued);
      expect(w.objects, isEmpty);
      q.setOnline(true);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.objects['a.jpg'], bytesOf(3));
    });

    test('通信が切れたら失敗にせず待機に戻し、繋がれば続きをやる', () async {
      // 繋がらない先を向けておく
      final dead = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = dead.port;
      await dead.close();
      api.setConnection(Connection('http://127.0.0.1:$deadPort', 'tok'));
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(name: 'a.jpg', size: 3, mime: 'image/jpeg', bytes: bytesOf(3)),
      ]);
      await until(() =>
          q.tasks.single.status == TransferStatus.queued &&
          w.objects.isEmpty &&
          q.tasks.single.error == null);
      api.setConnection(Connection(w.base, 'tok'));
      q.wake();
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.objects['a.jpg'], bytesOf(3));
    });

    test('同名の大きいファイルを同時に上げても、2つとも保存される', () async {
      // 両方とも分割の開始は通り、完了の時に先着だけが残る（完了時の 409）
      w.holdComplete = true;
      final q = make();
      await q.restore();
      final a = bytesOf(2000, 1), b = bytesOf(2000, 9);
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'v.mp4', size: 2000, mime: 'video/mp4',
            path: await source('a-v.mp4', a)),
        UploadSource(
            name: 'v.mp4', size: 2000, mime: 'video/mp4',
            path: await source('b-v.mp4', b)),
      ]);
      await until(() => w.completesSeen >= 2, what: 'both complete requests');
      w.holdCompleteRelease.complete();
      await until(() => q.tasks.every((t) => t.status == TransferStatus.done),
          what: 'all done');
      await q.idle();
      expect(w.objects.keys.toSet(), {'v.mp4', 'v (2).mp4'});
      expect(w.objects.values.map((v) => v[0]).toSet(),
          {a[0], b[0]});
    });

    test('再開で、同名の別の中身がサーバーにあれば名前を変えて上げる', () async {
      w.objects['v.mp4'] = bytesOf(2000, 9);
      // 台帳には前回決めたキーと uploadId がある行（アプリが落ちた後を真似る）
      ledger.put({
        'id': 't1', 'kind': 'up', 'lib': 'lib', 'name': 'v.mp4',
        'size': 2000, 'mime': 'video/mp4', 'status': 'running',
        'key': 'v.mp4', 'uploadId': 'gone',
        'stagedPath': await source('stage-v.mp4', bytesOf(2000, 1)),
      });
      final q2 = make();
      await q2.restore();
      await until(
          () => q2.tasks.isNotEmpty &&
              q2.tasks.single.status == TransferStatus.done,
          what: 'done');
      await q2.idle();
      expect(w.objects['v.mp4'], bytesOf(2000, 9));
      expect(w.objects['v (2).mp4'], bytesOf(2000, 1));
    });

    test('再開で、サーバーにある物が手元と同じ中身なら重ねて上げずに完了にする', () async {
      w.objects['v.mp4'] = bytesOf(2000, 1);
      ledger.put({
        'id': 't1', 'kind': 'up', 'lib': 'lib', 'name': 'v.mp4',
        'size': 2000, 'mime': 'video/mp4', 'status': 'running',
        'key': 'v.mp4',
        'stagedPath': await source('stage-v.mp4', bytesOf(2000, 1)),
      });
      final q = make();
      await q.restore();
      await until(
          () => q.tasks.isNotEmpty && q.tasks.single.status == TransferStatus.done,
          what: 'done');
      await q.idle();
      expect(w.objects.keys.toList(), ['v.mp4']);
    });

    /// 台帳に残った1行（アプリが落とされた後）を作る。
    Future<void> ledgerRow({
      required String name,
      required int size,
      required String mime,
      required String staged,
      String? uploadId,
      int partCount = 0,
    }) =>
        Future.sync(() => ledger.put({
              'id': 't1', 'kind': 'up', 'lib': 'lib', 'name': name,
              'size': size, 'mime': mime, 'status': 'running',
              'key': name,
              'uploadId': ?uploadId,
              if (partCount > 0)
                'parts': [
                  for (var n = 1; n <= partCount; n++)
                    {'partNumber': n, 'etag': 'e$n'}
                ],
              'stagedPath': staged,
            }));

    Future<TransferQueue> restored() async {
      final q = make();
      await q.restore();
      return q;
    }

    test('完了は通っていたが応答が落ちた行は、完了の 409 を中身の照合で完了にする', () async {
      // 前回の complete は R2 に届いて保存済み。全パート確定の台帳が残っている
      w.objects['v.mp4'] = bytesOf(2000, 1);
      await ledgerRow(
          name: 'v.mp4', size: 2000, mime: 'video/mp4', uploadId: 'up1',
          partCount: 2, staged: await source('stage-v.mp4', bytesOf(2000, 1)));
      final q = await restored();
      await until(() => q.tasks.single.status == TransferStatus.done, what: 'done');
      await q.idle();
      expect(w.objects.keys.toList(), ['v.mp4']);
      expect(w.creates, 0);
      expect(w.partsRequested, isEmpty);
    });

    test('完了の 409 で、サーバーの中身が別物なら名前を変えて最初から上げる', () async {
      w.objects['v.mp4'] = bytesOf(2000, 9);
      await ledgerRow(
          name: 'v.mp4', size: 2000, mime: 'video/mp4', uploadId: 'up1',
          partCount: 2, staged: await source('stage-v.mp4', bytesOf(2000, 1)));
      final q = await restored();
      await until(() => q.tasks.single.status == TransferStatus.done, what: 'done');
      await q.idle();
      expect(w.objects['v.mp4'], bytesOf(2000, 9));
      expect(w.objects['v (2).mp4'], bytesOf(2000, 1));
      expect(w.aborts, contains('up1'));
    });

    test('小さいファイルの再開で PUT が 409、同じ中身なら重ねずに完了にする', () async {
      w.objects['a.jpg'] = bytesOf(500, 1);
      await ledgerRow(
          name: 'a.jpg', size: 500, mime: 'image/jpeg',
          staged: await source('stage-a.jpg', bytesOf(500, 1)));
      final q = await restored();
      await until(() => q.tasks.single.status == TransferStatus.done, what: 'done');
      await q.idle();
      expect(w.objects.keys.toList(), ['a.jpg']);
    });

    test('小さいファイルの再開で PUT が 409、別の中身なら名前を変えて保存する', () async {
      w.objects['a.jpg'] = bytesOf(500, 9);
      await ledgerRow(
          name: 'a.jpg', size: 500, mime: 'image/jpeg',
          staged: await source('stage-a.jpg', bytesOf(500, 1)));
      final q = await restored();
      await until(() => q.tasks.single.status == TransferStatus.done, what: 'done');
      await q.idle();
      expect(w.objects['a.jpg'], bytesOf(500, 9));
      expect(w.objects['a (2).jpg'], bytesOf(500, 1));
    });

    test('照合の読み出しが失敗したら、完了にせず失敗の行として残す', () async {
      w.objects['v.mp4'] = bytesOf(2000, 1);
      w.failOpen = true;
      await ledgerRow(
          name: 'v.mp4', size: 2000, mime: 'video/mp4', uploadId: 'up1',
          partCount: 2, staged: await source('stage-v.mp4', bytesOf(2000, 1)));
      final q = await restored();
      await until(() => q.tasks.single.status == TransferStatus.error, what: 'error');
      expect(q.tasks.single.status, isNot(TransferStatus.done));
      expect(w.objects.keys.toList(), ['v.mp4']);
      // 退避ファイルは残り、読み出しが直れば再試行で完了にできる
      w.failOpen = false;
      q.retryAllFailed();
      await until(() => q.tasks.single.status == TransferStatus.done, what: 'retry done');
      expect(w.objects.keys.toList(), ['v.mp4']);
    });

    // #144: 照合は逐次比較。違うバイトで打ち切るので残りを読まない
    test('照合は違うバイトで打ち切り、残りを読まない', () async {
      final remote = bytesOf(20000, 1);
      w.objects['big.bin'] = remote;
      w.openChunkSize = 1000;
      w.openChunkDelay = const Duration(milliseconds: 20);
      final ta = ApiClientTransferApi(api);
      final local = Uint8List.fromList(remote)..[7] ^= 0xff;
      final same = await ta.storedMatches('lib', 'big.bin', remote.length,
          () => Stream<List<int>>.value(local));
      expect(same, isFalse);
      expect(w.openBytesSent, lessThan(remote.length));
    });

    test('照合中は読んだバイト数の進捗が出る', () async {
      w.objects['a.bin'] = bytesOf(5000, 2);
      w.openChunkSize = 1000;
      final ta = ApiClientTransferApi(api);
      final got = <int>[];
      final same = await ta.storedMatches('lib', 'a.bin', 5000,
          () => Stream<List<int>>.value(bytesOf(5000, 2).toList()),
          onProgress: got.add);
      expect(same, isTrue);
      expect(got, isNotEmpty);
      expect(got.last, 5000);
    });

    test('照合は送り側と受け側で塊の切れ目が違っても正しく比べる', () async {
      final b = bytesOf(5000, 2);
      w.objects['a.bin'] = b;
      w.openChunkSize = 1000;
      final ta = ApiClientTransferApi(api);
      final same = await ta.storedMatches('lib', 'a.bin', 5000, () async* {
        // ローカル側は333バイトずつ — 切れ目が合わなくても同じ中身と分かる
        for (var i = 0; i < b.length; i += 333) {
          yield b.sublist(i, i + 333 > b.length ? b.length : i + 333);
        }
      });
      expect(same, isTrue);
    });

    test('失敗した行は復帰時の再試行でまとめて積み直す', () async {
      w.failPutStatus = 500;
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(name: 'a.jpg', size: 3, mime: 'image/jpeg', bytes: bytesOf(3)),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.error);
      expect(q.tasks.single.error, contains('500'));
      w.failPutStatus = 0;
      q.retryAllFailed();
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.objects['a.jpg'], bytesOf(3));
    });
  });

  group('オフライン保存', () {
    test('取った中身を暗号化して端末に置き、復号すると元に戻る', () async {
      w.media['p.jpg'] = bytesOf(4000);
      final q = make();
      await q.restore();
      await q.enqueueDownloads('lib', [
        MediaItem(key: 'p.jpg', type: 'image', url: '${w.base}/m/p.jpg'),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(await offline.readBytes('lib', 'p.jpg'), bytesOf(4000));
      final blob = Directory('${tmp.path}/offline').listSync().single as File;
      expect(blob.readAsBytesSync().length, 12 + 4000 + 16);
      // 保存済みは積み直さない
      expect(
          await q.enqueueDownloads('lib', [
            MediaItem(key: 'p.jpg', type: 'image', url: '${w.base}/m/p.jpg'),
          ]),
          isEmpty);
    });

    test('署名URLが切れていたら一覧から取り直す', () async {
      w.media['p.jpg'] = bytesOf(100);
      w.expired.add('p.jpg');
      final q = make();
      await q.restore();
      await q.enqueueDownloads('lib', [
        MediaItem(key: 'p.jpg', type: 'image', url: '${w.base}/m/p.jpg?sig=old'),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(await offline.readBytes('lib', 'p.jpg'), bytesOf(100));
    });

    // #117: 数百件まとめて保存しても途中の1件の失敗が残りを止めない回帰テスト
    test('300件まとめて積んでも全部終わる', () async {
      for (var i = 0; i < 300; i++) {
        w.media['img$i.jpg'] = bytesOf(64, i & 0xff);
      }
      final q = make();
      await q.restore();
      final added = await q.enqueueDownloads('lib', [
        for (var i = 0; i < 300; i++)
          MediaItem(
              key: 'img$i.jpg',
              type: 'image',
              url: '${w.base}/m/img$i.jpg?sig=fresh'),
      ]);
      expect(added, hasLength(300));
      await until(() => q.tasks.every((t) => t.finished),
          what: '300 downloads finished', tries: 1500);
      expect(q.tasks.where((t) => t.status == TransferStatus.error), isEmpty);
      expect(await offline.count(), 300);
      expect(await offline.readBytes('lib', 'img42.jpg'), bytesOf(64, 42));
      expect(await offline.readBytes('lib', 'img299.jpg'), bytesOf(64, 299));
    });

    test('300件の途中で取れない物があっても残りは終わり、件数と理由が行に出る',
        () async {
      for (var i = 0; i < 300; i++) {
        if (i != 150) w.media['img$i.jpg'] = bytesOf(64, i & 0xff);
      }
      final q = make();
      await q.restore();
      await q.enqueueDownloads('lib', [
        for (var i = 0; i < 300; i++)
          MediaItem(
              key: 'img$i.jpg',
              type: 'image',
              url: '${w.base}/m/img$i.jpg?sig=fresh'),
      ]);
      await until(() => q.tasks.every((t) => t.finished),
          what: '300 downloads finished', tries: 1500);
      expect(q.tasks.where((t) => t.status == TransferStatus.done),
          hasLength(299));
      final err = q.tasks.singleWhere((t) => t.status == TransferStatus.error);
      // 落ちたのが 404 にした1件だけか（'key' の隣のリテラルは gitleaks が拾うので変数名に逃がす）
      final gone = 'img150.jpg';
      expect(err.itemKey, gone);
      expect(err.error, isNotEmpty);
      expect(await offline.count(), 299);
    });
  });

  group('台帳の移行', () {
    test('旧形式（1つの文字列）の行は行ごとの記録へ移り、元は空にする', () async {
      legacy.value = jsonEncode([
        {
          'id': 'u1', 'kind': 'up', 'lib': 'lib', 'name': 'a.jpg',
          'size': 3, 'mime': 'image/jpeg', 'status': 'paused',
          'stagedPath': await source('rest.jpg', bytesOf(3)),
        },
      ]);
      final q = make();
      await q.restore();
      expect(q.tasks.single.name, 'a.jpg');
      // 同じ行が行ごとの記録に置き換わり、旧置き場は空
      expect(ledger.rows.keys, ['u1']);
      expect(legacy.value, '[]');
      // 記録からの復帰でも動く（paused のまま戻る）
      expect(q.tasks.single.status, TransferStatus.paused);
    });

    test('旧行のトークンは行の記録に残らず、接続の表へ移して書き直す', () async {
      legacy.value = jsonEncode([
        {
          'id': 'u1', 'kind': 'up', 'lib': 'lib', 'name': 'a.jpg',
          'size': 3, 'mime': 'image/jpeg', 'status': 'paused',
          'stagedPath': await source('rest.jpg', bytesOf(3)),
          'connEndpoint': 'http://old.example', 'connToken': 'secret-tok',
        },
      ]);
      final q = make();
      await q.restore();
      await q.idle();
      // 行の記録にトークンは書かれない
      expect(ledger.rows['u1'], isNot(contains('secret-tok')));
      expect(ledger.rows['u1'], isNot(contains('connToken')));
      // 接続の表には入っていて、行はそのトークンを引き継ぐ
      expect(jsonDecode(secrets.values[TransferQueue.connsKey]!),
          {'http://old.example': 'secret-tok'});
      expect(q.tasks.single.connToken, 'secret-tok');
    });

    test('行ごとの記録が既にあれば、旧形式の同じ id は移さない', () async {
      ledger.put({
        'id': 'u1', 'kind': 'up', 'lib': 'lib', 'name': 'new.jpg',
        'size': 3, 'mime': 'image/jpeg', 'status': 'paused',
        'stagedPath': await source('n.jpg', bytesOf(3)),
      });
      legacy.value = jsonEncode([
        {
          'id': 'u1', 'kind': 'up', 'lib': 'lib', 'name': 'old.jpg',
          'size': 3, 'mime': 'image/jpeg', 'status': 'paused',
          'stagedPath': await source('o.jpg', bytesOf(3)),
        },
      ]);
      final q = make();
      await q.restore();
      expect(q.tasks.single.name, 'new.jpg');
    });
  });

  group('退避の同時数と失敗の行（#182 作業2）', () {
    test('退避は同時に2件までしか走らない', () async {
      final gates = List.generate(6, (_) => Completer<void>());
      var live = 0;
      var maxLive = 0;
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        for (var i = 0; i < 6; i++)
          UploadSource(
            name: 'g$i.jpg',
            size: 1,
            mime: 'image/jpeg',
            reader: () async* {
              live++;
              if (live > maxLive) maxLive = live;
              await gates[i].future;
              yield [i];
              live--;
            },
          ),
      ]);
      await until(() => q.stagingCount == 2, what: '2 staging');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(q.stagingCount, 2);
      for (final g in gates) {
        g.complete();
      }
      await until(() => q.tasks.every((t) => t.status == TransferStatus.done),
          what: 'all done');
      expect(maxLive, 2);
    });

    test('終わった行を消しても、失敗の行と退避ファイルは残る', () async {
      final q = make();
      await q.restore();
      final good = await source('ok.jpg', bytesOf(300));
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'ok.jpg', size: 300, mime: 'image/jpeg', path: good),
      ]);
      await until(() => q.tasks.last.status == TransferStatus.done,
          what: 'done');
      w.failPutStatus = 500;
      final bad = await source('bad.jpg', bytesOf(400));
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'bad.jpg', size: 400, mime: 'image/jpeg', path: bad),
      ]);
      await until(() => q.tasks.last.status == TransferStatus.error,
          what: 'error');
      final staged = q.tasks.last.stagedPath!;
      expect(File(staged).existsSync(), isTrue);
      await q.clearFinished();
      // 終わった行だけ消えて、失敗の行と退避ファイルは残る
      expect(q.tasks.single.status, TransferStatus.error);
      expect(File(staged).existsSync(), isTrue);
      w.failPutStatus = 0;
      q.retryAllFailed();
      await until(() => q.tasks.single.status == TransferStatus.done,
          what: 'retry done');
      expect(w.objects['bad.jpg'], bytesOf(400));
    });

    test('サムネ作りが返らなくても完了して次の行へ進む', () async {
      final q = make(
        makeThumb: (file, mime) => Completer<Uint8List?>().future,
        thumbTimeout: const Duration(milliseconds: 200),
      );
      await q.restore();
      for (var i = 0; i < 3; i++) {
        final path = await source('t$i.jpg', bytesOf(300));
        await q.enqueueUploads('lib', [
          UploadSource(
              name: 't$i.jpg', size: 300, mime: 'image/jpeg', path: path),
        ]);
      }
      await until(() => q.tasks.every((t) => t.status == TransferStatus.done),
          what: 'all done');
      expect(q.tasks, hasLength(3));
    });

    test('サムネ作りが Error を投げても完了になる', () async {
      final q = make(makeThumb: (file, mime) => throw StateError('boom'));
      await q.restore();
      final path = await source('e.jpg', bytesOf(300));
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'e.jpg', size: 300, mime: 'image/jpeg', path: path),
      ]);
      await until(() => q.tasks.single.status == TransferStatus.done,
          what: 'done');
    });
  });
  group('オフライン保存の JPEG の写し (#180 SBI-2)', () {

    MediaItem heic() => MediaItem(
          key: 'a.heic',
          type: 'image',
          url: '${w.base}/m/a.heic',
          viewUrl: '${w.base}/v/a.heic',
          lib: 'lib',
        );

    test('原本を読めず写しが在る時は JPEG の写しを置く', () async {
      w.media['a.heic'] = bytesOf(4000);
      w.views['a.heic'] = bytesOf(900);
      final q = make(canDecode: (b) async => b.length == 900);
      await q.restore();
      await q.enqueueDownloads('lib', [heic()]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(await offline.readBytes('lib', 'a.heic'), bytesOf(900));
    });

    test('原本を読める時は原本を置き、写しは取りに行かない', () async {
      w.media['a.heic'] = bytesOf(4000);
      w.views['a.heic'] = bytesOf(900);
      var vCalls = 0;
      final q = make(canDecode: (b) async {
        if (b.length == 900) vCalls++;
        return true;
      });
      await q.restore();
      await q.enqueueDownloads('lib', [heic()]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(await offline.readBytes('lib', 'a.heic'), bytesOf(4000));
      expect(vCalls, 0);
    });

    test('写しも読めない時は原本を置く', () async {
      w.media['a.heic'] = bytesOf(4000);
      w.views['a.heic'] = bytesOf(900);
      final q = make(canDecode: (_) async => false);
      await q.restore();
      await q.enqueueDownloads('lib', [heic()]);
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(await offline.readBytes('lib', 'a.heic'), bytesOf(4000));
    });

    test('転送の記録（ledger）から戻した行は、写しの URL を一覧から取り直す', () async {
      w.media['a.heic'] = bytesOf(4000);
      w.views['a.heic'] = bytesOf(900);
      // 台帳に残った1行（viewCopy=true・写しの URL は記録しない）を作る
      ledger.put({
        'id': 'd1', 'kind': 'down', 'lib': 'lib', 'name': 'a.heic',
        'status': 'queued', 'viewCopy': true,
        'itemKey': 'a.heic', 'itemType': 'image',
      });
      final q = make(canDecode: (b) async => b.length == 900);
      await q.restore();
      await until(
          () => q.tasks.isNotEmpty &&
              q.tasks.single.status == TransferStatus.done,
          what: 'done');
      expect(await offline.readBytes('lib', 'a.heic'), bytesOf(900));
    });
  });

  group('回線の条件（#27）', () {
    UploadSource mem(String name, int n, {String mime = 'video/mp4'}) =>
        UploadSource(name: name, size: n, mime: mime, bytes: bytesOf(n));

    /// 3 パートの行を、パート 2 の返事が来ない所まで送る。
    Future<TransferQueue> stallAtPart2() async {
      w.holdPart = 2;
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.mp4',
            size: 3000,
            mime: 'video/mp4',
            path: await source('a.mp4', bytesOf(3000))),
      ]);
      await until(() => w.partsRequested.length == 2 &&
          q.tasks.single.parts.length == 1);
      return q;
    }

    Future<void> finish(TransferQueue q) async {
      await until(() => q.tasks.single.status == TransferStatus.done);
      await q.idle();
      expect(w.objects['a.mp4'], bytesOf(3000));
      expect(w.creates, 1);
      expect(w.aborts, isEmpty);
    }

    test('Wi‑Fi 限定のアップロードは Wi‑Fi に戻るまで始めない', () async {
      final q = make();
      await q.restore();
      q.setPolicy(_upOnly);
      q.setNetwork(_mobile);
      await q.enqueueUploads('lib', [mem('a.jpg', 3, mime: 'image/jpeg')]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final t = q.tasks.single;
      expect(t.status, TransferStatus.queued);
      expect(w.objects, isEmpty);
      expect(q.waitOf(t.id), NetWait.wifi);
      expect(q.waitingCount, 1);
      q.setNetwork(_wifi);
      await until(() => t.status == TransferStatus.done);
      expect(q.waitingCount, 0);
      expect(w.objects['a.jpg'], bytesOf(3));
    });

    test('端末内への退避は回線の条件で止めない', () async {
      final q = make();
      await q.restore();
      q.setPolicy(_upOnly);
      q.setNetwork(_mobile);
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 3,
            mime: 'image/jpeg',
            path: await source('a.jpg', bytesOf(3))),
      ]);
      final t = q.tasks.single;
      await until(() => t.status == TransferStatus.queued);
      expect(t.stagedPath, isNotNull);
      expect(File(t.stagedPath!).existsSync(), isTrue);
      expect(q.waitOf(t.id), NetWait.wifi);
      expect(w.objects, isEmpty);
    });

    test('設定をオフにすると、モバイル回線のまますぐ始まる', () async {
      final q = make();
      await q.restore();
      q.setPolicy(_upOnly);
      q.setNetwork(_mobile);
      await q.enqueueUploads('lib', [mem('a.jpg', 3, mime: 'image/jpeg')]);
      q.setPolicy(const TransferNetPolicy());
      await until(() => q.tasks.single.status == TransferStatus.done);
    });

    test('送信中にモバイル回線へ替わったら待機に戻り、確定したパートは残る', () async {
      final q = await stallAtPart2();
      q.setPolicy(_upOnly);
      q.setNetwork(_mobile);
      final t = q.tasks.single;
      expect(t.status, TransferStatus.queued);
      await q.idle();
      expect(t.status, TransferStatus.queued);
      expect(t.parts, hasLength(1));
      expect(t.uploadId, isNotNull);
      expect(File(t.stagedPath!).existsSync(), isTrue);
      expect((jsonDecode(ledger.rows[t.id]!) as Map)['status'], 'queued');
      w.holdPart = null;
      q.setNetwork(_wifi);
      await finish(q);
      expect(w.partsRequested, ['up1#1', 'up1#2', 'up1#2', 'up1#3']);
    });

    test('止まり切る前に Wi‑Fi が戻っても、1回だけ再開する', () async {
      final q = await stallAtPart2();
      q.setPolicy(_upOnly);
      w.holdPart = null;
      q.setNetwork(_mobile);
      q.setNetwork(_wifi);
      await finish(q);
      expect(w.partsRequested, ['up1#1', 'up1#2', 'up1#2', 'up1#3']);
    });

    for (final netFirst in [true, false]) {
      final order = netFirst ? '回線で止めた直後' : '回線で止める直前';
      test('$orderの一時停止は、Wi‑Fi が戻っても止まったまま', () async {
        final q = await stallAtPart2();
        q.setPolicy(_upOnly);
        final id = q.tasks.single.id;
        if (netFirst) q.setNetwork(_mobile);
        q.pause(id);
        if (!netFirst) q.setNetwork(_mobile);
        w.holdPart = null;
        q.setNetwork(_wifi);
        await q.idle();
        expect(q.tasks.single.status, TransferStatus.paused);
        q.resume(id);
        await finish(q);
      });

      test('$orderの取り消しは、行も送りかけも片付ける', () async {
        final q = await stallAtPart2();
        q.setPolicy(_upOnly);
        final id = q.tasks.single.id;
        if (netFirst) q.setNetwork(_mobile);
        final done = q.cancel(id);
        if (!netFirst) q.setNetwork(_mobile);
        w.holdPart = null;
        q.setNetwork(_wifi);
        await done;
        await q.idle();
        expect(q.tasks, isEmpty);
        expect(ledger.rows, isEmpty);
        expect(w.objects, isEmpty);
        expect(w.aborts, hasLength(1));
      });
    }

    test('オフラインの知らせでは止めず、モバイル回線になった時点で止める', () async {
      final q = await stallAtPart2();
      q.setPolicy(_upOnly);
      q.setNetwork(NetState.offline);
      expect(q.tasks.single.status, TransferStatus.running);
      q.setNetwork(_mobile);
      expect(q.tasks.single.status, TransferStatus.queued);
      w.holdPart = null;
      q.setNetwork(_wifi);
      await finish(q);
    });

    test('省データで裏に回ると止め、前面に戻ると再開する', () async {
      final q = await stallAtPart2();
      q.setNetwork(_saver);
      expect(q.tasks.single.status, TransferStatus.running);
      q.setForeground(false);
      final t = q.tasks.single;
      expect(t.status, TransferStatus.queued);
      expect(q.waitOf(t.id), NetWait.dataSaver);
      // Wi‑Fi を待つ件数には数えない
      expect(q.waitingCount, 0);
      w.holdPart = null;
      q.setForeground(true);
      await finish(q);
    });

    test('省データでもサービスを張っている間は裏でも続け、サービスが止まると待つ', () async {
      final q = await stallAtPart2();
      q.setNetwork(_saverServed);
      q.setForeground(false);
      expect(q.tasks.single.status, TransferStatus.running);
      q.setNetwork(_saver);
      final t = q.tasks.single;
      expect(t.status, TransferStatus.queued);
      expect(q.waitOf(t.id), NetWait.dataSaver);
      w.holdPart = null;
      q.setNetwork(_saverServed);
      await finish(q);
    });

    test('通信の失敗の後の取り直しは、モバイル回線では始めない', () async {
      w.failPutStatus = 0;
      final dead = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = dead.port;
      await dead.close();
      api.setConnection(Connection('http://127.0.0.1:$deadPort', 'tok'));
      final q = make();
      await q.restore();
      await q.enqueueUploads('lib', [mem('a.jpg', 3, mime: 'image/jpeg')]);
      await until(() => q.tasks.single.status == TransferStatus.queued);
      q.setPolicy(_upOnly);
      q.setNetwork(_mobile);
      api.setConnection(Connection(w.base, 'tok'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(w.objects, isEmpty);
      q.setNetwork(_wifi);
      await until(() => q.tasks.single.status == TransferStatus.done);
    });

    test('サムネを作る間にモバイル回線へ替わったら、サムネは送らない', () async {
      final made = Completer<void>();
      final release = Completer<Uint8List?>();
      final q = make(makeThumb: (file, mime) {
        made.complete();
        return release.future;
      });
      await q.restore();
      q.setPolicy(_upOnly);
      await q.enqueueUploads('lib', [
        UploadSource(
            name: 'a.jpg',
            size: 3,
            mime: 'image/jpeg',
            path: await source('a.jpg', bytesOf(3))),
      ]);
      await made.future;
      q.setNetwork(_mobile);
      release.complete(bytesOf(2));
      await until(() => q.tasks.single.status == TransferStatus.done);
      expect(w.thumbs, isEmpty);
    });

    test('完了待ちの行は止めない', () async {
      await IOOverrides.runWithIOOverrides(() async {
        final q = make();
        await q.restore();
        q.setPolicy(_upOnly);
        await q.enqueueUploads('lib', [
          UploadSource(
              name: 'a.jpg',
              size: 3,
              mime: 'image/jpeg',
              path: await source('a.jpg', bytesOf(3))),
        ]);
        final t = q.tasks.single;
        await until(() => q.isCompleting(t.id));
        q.setNetwork(_mobile);
        expect(t.status, TransferStatus.running);
        await until(() => t.status == TransferStatus.done);
      }, _SlowDeleteOverrides(const Duration(milliseconds: 500)));
    });

    test('オフライン保存はダウンロードの設定で待つ', () async {
      w.media['x.jpg'] = bytesOf(100);
      final q = make();
      await q.restore();
      q.setPolicy(_downOnly);
      q.setNetwork(_mobile);
      await q.enqueueDownloads('lib', [
        MediaItem(key: 'x.jpg', type: 'image', url: '${w.base}/m/x.jpg'),
      ]);
      await q.enqueueUploads('lib', [mem('a.jpg', 3, mime: 'image/jpeg')]);
      final down = q.tasks.firstWhere((t) => !t.isUpload);
      final up = q.tasks.firstWhere((t) => t.isUpload);
      await until(() => up.status == TransferStatus.done);
      expect(down.status, TransferStatus.queued);
      expect(q.waitOf(down.id), NetWait.wifi);
      q.setNetwork(_wifi);
      await until(() => down.status == TransferStatus.done);
      expect(await offline.readBytes('lib', 'x.jpg'), bytesOf(100));
    });
  });
}
