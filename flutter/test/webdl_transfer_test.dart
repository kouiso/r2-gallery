import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/transfer/net_policy.dart';
import 'package:r2_gallery/src/transfer/net_state.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/state/app_state.dart';
import 'package:r2_gallery/src/transfer/transfer_api.dart';
import 'package:r2_gallery/src/transfer/transfer_queue.dart' show LedgerStore;
import 'package:r2_gallery/src/webdl/detected.dart';
import 'package:r2_gallery/src/webdl/web_fetcher.dart';
import 'package:r2_gallery/src/webdl/web_history.dart';
import 'package:r2_gallery/src/webdl/web_transfer.dart';

/// 取得元サイト + worker を1つのローカルサーバーで真似る。
/// 本物の Dio / HttpClient で往復させるので、Range・ストリーム・multipart の実際の動きを見られる。
class FakeServer {
  late final HttpServer server;
  String get base => 'http://127.0.0.1:${server.port}';

  // 取得元
  final Map<String, Uint8List> media = {};
  final Map<String, String> text = {};
  final Set<String> ignoreRange = {};
  // 末尾より先の Range に、仕様どおり 416 を返す取得元
  final Set<String> strictRange = {};
  final Map<String, int> failStatus = {};
  // 最初のリクエストだけ途中で切る位置
  final Map<String, int> dropAfter = {};
  final Map<String, int> shortBodies = {};
  final Set<String> slow = {};
  final List<HttpHeaders> mediaRequests = [];
  final Map<String, List<String?>> rangesSeen = {};
  // 名前 → 302 で飛ばす先
  final Map<String, String> redirects = {};

  // worker
  final Map<String, Uint8List> objects = {};
  final Map<String, Uint8List> thumbs = {};
  final Set<String> existingKeys = {};
  final List<int> partSizes = [];
  final Map<String, List<Uint8List>> _parts = {};
  int multipartCreates = 0;
  int multipartAborts = 0;
  int objectPuts = 0;
  bool wrongReceipt = false;
  int folderListings = 0;
  bool failFolders = false;
  int? failPart;
  Completer<void>? holdPut;
  final List<int> partNumbers = [];
  // このパートは本文を受けたまま返事をしない（送信中にアプリを消す場面を作る）
  int? stallPart;
  int stalls = 0;
  // 1回だけ、完了の時点で別の送信が同じ名前を取っていたことにする
  final Set<String> takenAtComplete = {};
  bool failAbort = false;
  // このパートは本文を受けた後で接続を切る（送信中に回線が切れた場面を作る）
  int? cutPart;
  // 切る回数。回線が落ちたままの場面は切り続け、一瞬の切断は 1 にする
  int cutTimes = 1000;
  int cuts = 0;
  // 一括 PUT を保存してから、返事をせずに切る
  bool cutPutResponse = false;
  // 毎回、本文の途中で切る
  final Map<String, int> dropAlways = {};
  // このパートは etag の無い返事をする（通信断ではない失敗）
  int? noEtagPart;
  // このパートは JSON と名乗る壊れた本文を返す（Dio では unknown の失敗になる）
  int? brokenPart;
  // 接続を切る・壊れた返事をする直前に呼ぶ（回線の知らせを先に届ける）
  void Function()? onCut;
  final List<String> abortedKeys = [];
  // 1回だけ、R2 には保存できたのに応答はこの状態コードにする
  int? storedThenFail;
  // 完了の時点で、別の送信がこの中身で同じ名前を取っていたことにする
  Uint8List? otherAtComplete;
  // 1回だけ、このパートを 500 で返す
  int? failPartOnce;
  int _uploads = 0;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) => _handle(r).catchError((_) {}));
  }

  Future<void> stop() => server.close(force: true);

  Future<Uint8List> _body(HttpRequest r) async {
    final b = BytesBuilder(copy: false);
    await for (final c in r) {
      b.add(c);
    }
    return b.takeBytes();
  }

  Future<void> _handle(HttpRequest r) async {
    final path = r.uri.path;
    if (path.startsWith('/m/')) return _media(r, path.substring(3));
    if (path.startsWith('/v1/')) return _worker(r);
    r.response.statusCode = 404;
    await r.response.close();
  }

  Future<void> _media(HttpRequest r, String name) async {
    mediaRequests.add(r.headers);
    final to = redirects[name];
    if (to != null) {
      r.response.statusCode = 302;
      r.response.headers.set('location', to);
      await r.response.close();
      return;
    }
    final range = r.headers.value('range');
    (rangesSeen[name] ??= []).add(range);
    final res = r.response;
    final fail = failStatus[name];
    if (fail != null) {
      res.statusCode = fail;
      await res.close();
      return;
    }
    final t = text[name];
    if (t != null) {
      res.write(t);
      await res.close();
      return;
    }
    final data = media[name] ?? objects[name];
    if (data == null) {
      res.statusCode = 404;
      await res.close();
      return;
    }
    var start = 0;
    if (range != null && !ignoreRange.contains(name)) {
      start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
      if (strictRange.contains(name) && start >= data.length) {
        res.statusCode = 416;
        res.headers.set('Content-Range', 'bytes */${data.length}');
        await res.close();
        return;
      }
      res.statusCode = 206;
      res.headers.set('Content-Range', 'bytes $start-${data.length - 1}/${data.length}');
    }
    final body = Uint8List.sublistView(data, start, shortBodies[name]);
    final drop = dropAlways[name] ?? dropAfter.remove(name);
    if (drop != null) {
      onCut?.call();
      // ヘッダだけ正しく出して、本文の途中で接続を切る
      final sock = await res.detachSocket(writeHeaders: false);
      final status = start > 0 ? '206 Partial Content' : '200 OK';
      final extra = start > 0
          ? 'Content-Range: bytes $start-${data.length - 1}/${data.length}\r\n'
          : '';
      sock.write('HTTP/1.1 $status\r\n${extra}Content-Length: ${body.length}\r\n\r\n');
      sock.add(body.sublist(0, drop));
      await sock.flush();
      sock.destroy();
      return;
    }
    res.contentLength = body.length;
    if (slow.contains(name)) {
      for (var i = 0; i < body.length; i += 1024) {
        res.add(body.sublist(i, i + 1024 > body.length ? body.length : i + 1024));
        await res.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    } else {
      res.add(body);
    }
    await res.close();
  }

  Future<void> _worker(HttpRequest r) async {
    final res = r.response;
    final p = r.uri.path;
    final key = r.uri.queryParameters['key'];
    if (r.headers.value('authorization') != 'Bearer tok') {
      res.statusCode = 401;
      await res.close();
      return;
    }
    Future<void> json(Object o, [int code = 200]) async {
      res.statusCode = code;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(o));
      await res.close();
    }

    if (r.method == 'GET' && p.endsWith('/folders')) {
      folderListings++;
      if (failFolders) {
        res.statusCode = 500;
        await res.close();
        return;
      }
      // worker と同じく、接頭辞に当たるキーを大きさ付きで返す（ゴミ箱に移したものは含めない）
      final prefix = r.uri.queryParameters['prefix'] ?? '';
      return json({
        'prefix': prefix,
        'folders': <String>[],
        'items': [
          for (final e in objects.entries)
            if (e.key.startsWith(prefix))
              {'key': e.key, 'type': 'video', 'url': '$base/m/${e.key}', 'size': e.value.length},
        ],
        'cursor': null,
      });
    }
    if (r.method == 'PUT' && p.endsWith('/thumb')) {
      thumbs[key!] = await _body(r);
      return json({});
    }
    if (r.method == 'PUT' && p.endsWith('/objects')) {
      objectPuts++;
      final body = await _body(r);
      if (holdPut != null) await holdPut!.future;
      if (existingKeys.contains(key)) return json({'error': 'exists'}, 409);
      objects[key!] = body;
      existingKeys.add(key);
      if (cutPutResponse) {
        cutPutResponse = false;
        (await res.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      return json({'key': key, 'size': wrongReceipt ? body.length + 1 : body.length}, 201);
    }
    if (p.endsWith('/objects/multipart') && r.method == 'POST') {
      multipartCreates++;
      final b = jsonDecode(utf8.decode(await _body(r))) as Map<String, dynamic>;
      if (existingKeys.contains(b['key'])) return json({'error': 'exists'}, 409);
      final id = 'u${++_uploads}';
      _parts[id] = [];
      return json({'uploadId': id});
    }
    if (p.endsWith('/objects/multipart/part') && r.method == 'PUT') {
      final body = await _body(r);
      if (r.uri.queryParameters['part'] == '$failPart') {
        res.statusCode = 500;
        await res.close();
        return;
      }
      final n = int.parse(r.uri.queryParameters['part']!);
      if (n == stallPart) {
        stalls++;
        return;
      }
      if (n == failPartOnce) {
        failPartOnce = null;
        return json({'error': 'boom'}, 500);
      }
      if (n == cutPart && cuts < cutTimes) {
        cuts++;
        onCut?.call();
        (await res.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      if (n == brokenPart) {
        onCut?.call();
        res.headers.contentType = ContentType.json;
        res.write('{broken');
        await res.close();
        return;
      }
      if (n == noEtagPart) {
        onCut?.call();
        return json({'partNumber': n});
      }
      final session = _parts[r.uri.queryParameters['uploadId']];
      // 失効した（このサーバーが知らない）uploadId
      if (session == null) return json({'error': 'NoSuchUpload'}, 400);
      partSizes.add(body.length);
      partNumbers.add(n);
      session.add(body);
      return json({'partNumber': n, 'etag': 'e$n'});
    }
    if (p.endsWith('/objects/multipart/complete')) {
      final b = jsonDecode(utf8.decode(await _body(r))) as Map<String, dynamic>;
      final session = _parts[b['uploadId']];
      if (session == null) return json({'error': 'NoSuchUpload'}, 400);
      if (takenAtComplete.remove(b['key'])) {
        objects[b['key'] as String] = Uint8List(10);
        existingKeys.add(b['key'] as String);
        return json({'error': 'exists'}, 409);
      }
      final other = otherAtComplete;
      if (other != null) {
        otherAtComplete = null;
        objects[b['key'] as String] = other;
        existingKeys.add(b['key'] as String);
        return json({'error': 'exists'}, 409);
      }
      final all = BytesBuilder();
      for (final part in session) {
        all.add(part);
      }
      objects[b['key'] as String] = all.takeBytes();
      existingKeys.add(b['key'] as String);
      final size = objects[b['key']]!.length;
      final lost = storedThenFail;
      if (lost != null) {
        storedThenFail = null;
        _parts.remove(b['uploadId']);
        return json({'error': 'lost'}, lost);
      }
      return json({'key': b['key'], 'size': wrongReceipt ? size + 1 : size}, 201);
    }
    if (p.endsWith('/objects/multipart/abort')) {
      multipartAborts++;
      final b = jsonDecode(utf8.decode(await _body(r))) as Map<String, dynamic>;
      abortedKeys.add(b['key'] as String);
      if (failAbort) return json({'error': 'boom'}, 500);
      _parts.remove(b['uploadId']);
      return json({});
    }
    res.statusCode = 404;
    await res.close();
  }
}

/// 区間を取りに行く直前に割り込む取得元。
class HookFetcher extends WebFetcher {
  void Function(String url)? beforeBytes;

  @override
  Future<Uint8List> fetchBytes(String url, Map<String, String> headers,
      {String? origin, CancelToken? cancelToken}) {
    beforeBytes?.call(url);
    return super.fetchBytes(url, headers,
        origin: origin, cancelToken: cancelToken);
  }
}

/// 回線が切れた取得元。[dead] の間は、頭の 1000 バイトだけ渡して接続が落ちる。
class DroppingFetcher extends WebFetcher {
  bool dead = true;
  int calls = 0;
  // HLS のセグメントのうち、この名前で終わる物も落とす
  String? deadSegment;
  int segmentCalls = 0;

  @override
  Future<Uint8List> fetchBytes(String url, Map<String, String> headers,
      {String? origin, CancelToken? cancelToken}) async {
    final seg = deadSegment;
    if (seg != null && url.endsWith(seg)) {
      segmentCalls++;
      beforeDrop?.call();
      throw const SocketException('network is unreachable');
    }
    return super.fetchBytes(url, headers, origin: origin, cancelToken: cancelToken);
  }
  void Function()? beforeDrop;

  @override
  Future<int> download(
    String url,
    Map<String, String> headers, {
    required int resumeAt,
    required FutureOr<void> Function(Uint8List chunk) onChunk,
    required void Function(int written) onProgress,
    void Function(int total)? onTotal,
    String? origin,
    CancelToken? cancelToken,
  }) async {
    calls++;
    if (!dead) {
      return super.download(url, headers,
          resumeAt: resumeAt,
          onChunk: onChunk,
          onProgress: onProgress,
          onTotal: onTotal,
          origin: origin,
          cancelToken: cancelToken);
    }
    beforeDrop?.call();
    if (resumeAt == 0) await onChunk(_bytes(1000));
    throw const SocketException('network is unreachable');
  }
}

/// 端末の保存値の代わり。アプリを消して開き直したことを、同じ置き場を読む別のキューで真似る。
class MemLedger implements LedgerStore {
  String? value;
  bool failRead = false;
  bool failWrites = false;
  bool failEmptyWrites = false;
  // multipart の印が入る書き込みだけを失敗させる
  bool failSessionWrites = false;
  int writes = 0;
  @override
  Future<String?> read() async {
    if (failRead) throw Exception('secure storage busy');
    return value;
  }

  @override
  Future<void> write(String json) async {
    writes++;
    if (failWrites ||
        (failSessionWrites && json.contains('"uploadId"')) ||
        (failEmptyWrites && (jsonDecode(json) as List).isEmpty)) {
      throw Exception('secure storage write failed');
    }
    value = json;
  }

  List<dynamic> get rows => value == null ? const [] : jsonDecode(value!) as List;
}

Uint8List _bytes(int n, [int seed = 7]) =>
    Uint8List.fromList(List.generate(n, (i) => (i * 31 + seed) & 0xff));

/// 指定した中身の書き込みを1回だけ止める台帳。書き込み中の操作を作る。
class GatedLedger extends MemLedger {
  GatedLedger(this.holdWhen);
  final bool Function(String value) holdWhen;
  final Completer<void> held = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<void> write(String v) async {
    if (!held.isCompleted && holdWhen(v)) {
      held.complete();
      await release.future;
    }
    await super.write(v);
  }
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
  late FakeServer s;
  late ApiClient api;
  late Directory tmp;
  late WebTransferQueue queue;
  late List<String> thumbMimes;
  String? historyJson;

  setUp(() async {
    s = FakeServer();
    await s.start();
    api = ApiClient()..setConnection(Connection(s.base, 'tok'));
    // 「r2g-web-」で始まる一時フォルダはアプリが前の版の置き場として消すので、並んで走る別のテストに消されない名前にする
    tmp = await Directory.systemTemp.createTemp('r2g-webq-test-');
    thumbMimes = [];
    historyJson = null;
    queue = WebTransferQueue(
      api: api,
      stageDir: tmp,
      retryDelay: Duration.zero,
      history: WebHistoryStore(
          read: () async => historyJson, write: (v) async => historyJson = v),
      makeThumb: (file, mime) async {
        thumbMimes.add(mime);
        return Uint8List.fromList([1, 2, 3]);
      },
    );
  });

  tearDown(() async {
    queue.dispose();
    await s.stop();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  DetectedItem video(String name, {Map<String, String> headers = const {}}) =>
      DetectedItem('${s.base}/m/$name', DetectedKind.video, headers);

  Future<void> run() => queue.idle().timeout(const Duration(seconds: 20));

  List<FileSystemEntity> staged() => tmp.listSync();

  group('ApiClient.putFile', () {
    test('小さいファイルは一括 PUT', () async {
      final f = File('${tmp.path}/small.mp4')..writeAsBytesSync(_bytes(1000));
      await api.putFile('lib', 'a/small.mp4', f, 'video/mp4');
      expect(s.objects['a/small.mp4'], _bytes(1000));
      expect(s.multipartCreates, 0);
    });

    test('大きいファイルは8MBずつ読んで multipart に流す（全体をメモリに載せない）', () async {
      const size = 20 * 1024 * 1024 + 123;
      final data = _bytes(size);
      final f = File('${tmp.path}/big.mp4')..writeAsBytesSync(data);
      final seen = <int>[];
      await api.putFile('lib', 'big.mp4', f, 'video/mp4',
          onProgress: (sent, total) => seen.add(sent));
      expect(s.multipartCreates, 1);
      expect(s.partSizes, [8 * 1024 * 1024, 8 * 1024 * 1024, 4 * 1024 * 1024 + 123]);
      expect(s.objects['big.mp4'], data);
      expect(seen.last, size);
    });

    test('パートの途中で失敗したら multipart を中止して例外を返す', () async {
      final f = File('${tmp.path}/big.mp4')
        ..writeAsBytesSync(_bytes(17 * 1024 * 1024));
      s.failPart = 2;
      await expectLater(
          api.putFile('lib', 'big.mp4', f, 'video/mp4'), throwsA(isA<ApiError>()));
      expect(s.multipartAborts, 1);
      expect(s.objects, isEmpty);
    });
  });

  group('WebTransferQueue', () {
    test('取得→アップロード→サムネ→履歴まで通り、一時ファイルは消える', () async {
      final data = _bytes(300 * 1024);
      s.media['clip.mp4'] = data;
      final added = queue.enqueue('lib', [video('clip.mp4')]);
      expect(added.single.name, 'clip.mp4');
      await run();
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(t.key, 'downloads/clip.mp4');
      expect(s.objects['downloads/clip.mp4'], data);
      expect(s.thumbs['downloads/clip.mp4'], [1, 2, 3]);
      expect(thumbMimes, ['video/mp4']);
      expect(staged(), isEmpty);
      final h = await queue.history.list();
      expect(h.single.name, 'clip.mp4');
      expect(h.single.key, 'downloads/clip.mp4');
      expect(h.single.size, data.length);
    });

    group('取り込み済みの見分け（#162）', () {
      test('同じ保存先へ同じ URL から取り込み済みで、R2 に残っていれば記録を返す', () async {
        s.media['clip.mp4'] = _bytes(4000);
        queue.enqueue('lib', [video('clip.mp4')]);
        await run();
        final dup = await queue.findDuplicate('lib', video('clip.mp4').url);
        expect(dup?.key, 'downloads/clip.mp4');
        expect(dup?.lib, 'lib');
      });

      test('URL が違えば、名前と大きさが同じ別の動画でも止めない', () async {
        s.media['clip.mp4'] = _bytes(4000);
        s.media['other/clip.mp4'] = _bytes(4000, 9);
        queue.enqueue('lib', [video('clip.mp4')]);
        await run();
        expect(await queue.findDuplicate('lib', video('other/clip.mp4').url), isNull);
      });

      test('R2 から消した（ゴミ箱へ移した）動画は「既にあります」にしない', () async {
        s.media['clip.mp4'] = _bytes(4000);
        queue.enqueue('lib', [video('clip.mp4')]);
        await run();
        s.objects.remove('downloads/clip.mp4');
        s.existingKeys.remove('downloads/clip.mp4');
        expect(await queue.findDuplicate('lib', video('clip.mp4').url), isNull);
      });

      test('消した後に同じ名前の別ファイルが置かれていたら止めない', () async {
        s.media['clip.mp4'] = _bytes(4000);
        queue.enqueue('lib', [video('clip.mp4')]);
        await run();
        s.objects['downloads/clip.mp4'] = _bytes(1234);
        expect(await queue.findDuplicate('lib', video('clip.mp4').url), isNull);
      });

      test('別のライブラリへの取り込みは、この保存先の重複にしない', () async {
        s.media['clip.mp4'] = _bytes(4000);
        queue.enqueue('libA', [video('clip.mp4')]);
        await run();
        expect(await queue.findDuplicate('libB', video('clip.mp4').url), isNull);
      });

      test('確かめられない時（一覧の取得に失敗）は止めず、今まで通り取り込ませる', () async {
        s.media['clip.mp4'] = _bytes(4000);
        queue.enqueue('lib', [video('clip.mp4')]);
        await run();
        s.failFolders = true;
        expect(await queue.findDuplicate('lib', video('clip.mp4').url), isNull);
      });

      test('保存先を持たない古い履歴は、キーと大きさが両方合う時だけ重複とみなす', () async {
        s.objects['downloads/old.mp4'] = _bytes(500);
        final url = video('old.mp4').url;
        historyJson = jsonEncode([
          {'name': 'old.mp4', 'key': 'downloads/old.mp4', 'url': url, 'mime': 'video/mp4', 'size': 500, 'at': 1},
        ]);
        expect((await queue.findDuplicate('lib', url))?.key, 'downloads/old.mp4');
        historyJson = jsonEncode([
          {'name': 'old.mp4', 'key': 'downloads/old.mp4', 'url': url, 'mime': 'video/mp4', 'size': 999, 'at': 1},
        ]);
        expect(await queue.findDuplicate('lib', url), isNull);
      });

      test('履歴に無い URL は R2 に問い合わせもしない', () async {
        expect(await queue.findDuplicate('lib', video('new.mp4').url), isNull);
        expect(s.folderListings, 0);
      });
    });

    test('ページのヘッダ（UA / Referer / Cookie）を載せて取り、Range は引き継がない', () async {
      s.media['hot.mp4'] = _bytes(5000);
      queue.enqueue('lib', [
        video('hot.mp4', headers: {
          'User-Agent': 'PageUA/1',
          'Referer': 'https://example.com/page',
          'Cookie': 'sess=abc',
          'Range': 'bytes=0-1',
          'Host': 'evil.example',
        })
      ]);
      await run();
      expect(queue.tasks.single.status, WebTaskStatus.done);
      final h = s.mediaRequests.single;
      expect(h.value('user-agent'), 'PageUA/1');
      expect(h.value('referer'), 'https://example.com/page');
      expect(h.value('cookie'), 'sess=abc');
      expect(h.value('range'), isNull);
      expect(h.value('host'), isNot('evil.example'));
      expect(s.objects['downloads/hot.mp4'], hasLength(5000));
    });

    test('同名キーが既にあれば (2)(3) と進めて上書きしない', () async {
      s.media['clip.mp4'] = _bytes(100);
      s.existingKeys.addAll(['downloads/clip.mp4', 'downloads/clip (2).mp4']);
      queue.enqueue('lib', [video('clip.mp4')]);
      await run();
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(t.key, 'downloads/clip (3).mp4');
      expect(s.objects.keys, ['downloads/clip (3).mp4']);
    });

    test('一覧に出ない形式（音声）は取りに行かず理由を出す', () async {
      s.media['song.mp3'] = _bytes(100);
      queue.enqueue('lib', [
        DetectedItem('${s.base}/m/song.mp3', DetectedKind.audio),
      ]);
      await run();
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.error);
      expect(t.error, contains('ギャラリーに表示できない'));
      expect(s.mediaRequests, isEmpty);
      expect(s.objects, isEmpty);
    });

    test('処理中の同じ URL は積み直さない', () async {
      s.media['clip.mp4'] = _bytes(100);
      s.holdPut = Completer<void>();
      expect(queue.enqueue('lib', [video('clip.mp4')]), hasLength(1));
      expect(queue.enqueue('lib', [video('clip.mp4')]), isEmpty);
      s.holdPut!.complete();
      await run();
      // 終わった後なら積める
      expect(queue.enqueue('lib', [video('clip.mp4')]), hasLength(1));
      await run();
    });

    test('通信が途中で切れたら Range で続きから取る', () async {
      final data = _bytes(200 * 1024);
      s.media['drop.mp4'] = data;
      s.dropAfter['drop.mp4'] = 50 * 1024;
      queue.enqueue('lib', [video('drop.mp4')]);
      await run();
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.objects['downloads/drop.mp4'], data);
      final ranges = s.rangesSeen['drop.mp4']!;
      expect(ranges.first, isNull);
      expect(ranges.last, startsWith('bytes='));
      expect(ranges.last, isNot('bytes=0-'));
    });

    test('Range を無視するサーバーでは、部分ファイルに追記せず最初から取り直す', () async {
      final data = _bytes(200 * 1024);
      s.media['norange.mp4'] = data;
      s.ignoreRange.add('norange.mp4');
      s.dropAfter['norange.mp4'] = 50 * 1024;
      queue.enqueue('lib', [video('norange.mp4')]);
      await run();
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      // 追記して重複していれば長さが合わない
      expect(s.objects['downloads/norange.mp4'], data);
    });

    test('HTTP エラーは失敗として残り、直ってからのやり直しで完了する', () async {
      s.media['gone.mp4'] = _bytes(1000);
      s.failStatus['gone.mp4'] = 403;
      queue.enqueue('lib', [video('gone.mp4')]);
      await run();
      var t = queue.tasks.single;
      expect(t.status, WebTaskStatus.error);
      expect(t.error, contains('403'));
      expect(s.objects, isEmpty);
      s.failStatus.remove('gone.mp4');
      queue.retry(t.id);
      await run();
      t = queue.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.objects['downloads/gone.mp4'], _bytes(1000));
    });

    test('0バイトの応答は取れたことにしない', () async {
      s.media['empty.mp4'] = Uint8List(0);
      queue.enqueue('lib', [video('empty.mp4')]);
      await run();
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.error);
      expect(t.error, 'empty download');
      expect(s.objects, isEmpty);
    });

    test('アップロードが失敗しても落とした分は残り、やり直しは上げ直すだけ', () async {
      s.media['clip.mp4'] = _bytes(1000);
      api.setConnection(Connection(s.base, 'wrong'));
      queue.enqueue('lib', [video('clip.mp4')]);
      await run();
      var t = queue.tasks.single;
      expect(t.status, WebTaskStatus.error);
      expect(t.staged, isNotNull);
      final fetches = s.mediaRequests.length;
      api.setConnection(Connection(s.base, 'tok'));
      queue.retry(t.id);
      await run();
      t = queue.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.mediaRequests.length, fetches, reason: '取り直していない');
    });

    test('取得中に取り消すと、何も上げず一時ファイルも消える', () async {
      s.media['slow.mp4'] = _bytes(400 * 1024);
      s.slow.add('slow.mp4');
      final t = queue.enqueue('lib', [video('slow.mp4')]).single;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(t.status, WebTaskStatus.fetching);
      queue.cancel(t.id);
      await run();
      expect(t.status, WebTaskStatus.cancelled);
      expect(s.objects, isEmpty);
      expect(staged(), isEmpty);
    });

    test('取得中に一時停止すると落とした分を残し、再開は続きから取る', () async {
      final data = _bytes(400 * 1024);
      s.media['slow.mp4'] = data;
      s.slow.add('slow.mp4');
      final t = queue.enqueue('lib', [video('slow.mp4')]).single;
      for (var i = 0; i < 300 && t.loaded < 4096; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      queue.pause(t.id);
      await run();
      expect(t.status, WebTaskStatus.paused);
      expect(t.finished, isFalse);
      expect(staged(), isNotEmpty);
      // 終わった行の整理で一時停止の行は消さない
      queue.clearFinished();
      expect(queue.tasks, contains(t));

      s.slow.remove('slow.mp4');
      queue.resume(t.id);
      await run();
      expect(t.status, WebTaskStatus.done);
      expect(s.objects.values.single, data);
      expect(s.rangesSeen['slow.mp4'], [null, startsWith('bytes=')]);
    });

    test('同時に走るのは2件まで', () async {
      for (var i = 0; i < 4; i++) {
        s.media['v$i.mp4'] = _bytes(100 * 1024, i);
        s.slow.add('v$i.mp4');
      }
      queue.enqueue('lib', [for (var i = 0; i < 4; i++) video('v$i.mp4')]);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(queue.tasks.where((t) => t.status == WebTaskStatus.fetching),
          hasLength(2));
      expect(queue.tasks.where((t) => t.status == WebTaskStatus.queued),
          hasLength(2));
      await run();
      expect(queue.tasks.every((t) => t.status == WebTaskStatus.done), isTrue);
      expect(s.objects, hasLength(4));
    });

    test('大きい動画は8MBずつの multipart で上がる', () async {
      final data = _bytes(17 * 1024 * 1024);
      s.media['big.mp4'] = data;
      queue.enqueue('lib', [video('big.mp4')]);
      await Future<void>.delayed(Duration.zero);
      await queue.idle().timeout(const Duration(seconds: 60));
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.multipartCreates, 1);
      expect(s.partSizes.every((n) => n <= 8 * 1024 * 1024), isTrue);
      expect(s.objects['downloads/big.mp4'], data);
    }, timeout: const Timeout(Duration(seconds: 90)));

    group('HLS', () {
      void seed() {
        s.text['master.m3u8'] = '#EXTM3U\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=1000\nlow.m3u8\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=9000\nhigh.m3u8\n';
        s.text['high.m3u8'] = '#EXTM3U\n#EXTINF:4,\nh0.ts\n#EXTINF:4,\nh1.ts\n#EXTINF:4,\nh2.ts\n#EXT-X-ENDLIST\n';
        s.text['low.m3u8'] = '#EXTM3U\n#EXTINF:4,\nl0.ts\n#EXT-X-ENDLIST\n';
        for (var i = 0; i < 3; i++) {
          s.media['h$i.ts'] = _bytes(5000, 10 + i);
        }
        s.media['l0.ts'] = _bytes(10, 99);
      }

      DetectedItem hls(String name) =>
          DetectedItem('${s.base}/m/$name', DetectedKind.hls);

      test('最良の画質を選び、全セグメントを順に繋いだ ts を上げる', () async {
        seed();
        queue.enqueue('lib', [hls('master.m3u8')]);
        await run();
        final t = queue.tasks.single;
        expect(t.status, WebTaskStatus.done, reason: t.error);
        expect(t.key, 'downloads/master.ts');
        final expected = BytesBuilder()
          ..add(_bytes(5000, 10))
          ..add(_bytes(5000, 11))
          ..add(_bytes(5000, 12));
        expect(s.objects['downloads/master.ts'], expected.takeBytes());
        expect(s.rangesSeen.containsKey('l0.ts'), isFalse);
        expect(thumbMimes, ['video/mp2t']);
      });

      test('暗号化された HLS は壊れた動画を作らず失敗にする', () async {
        s.text['enc.m3u8'] =
            '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k"\n#EXTINF:4,\ne0.ts\n';
        s.media['e0.ts'] = _bytes(10);
        queue.enqueue('lib', [hls('enc.m3u8')]);
        await run();
        final t = queue.tasks.single;
        expect(t.status, WebTaskStatus.error);
        expect(t.error, contains('暗号化'));
        expect(s.objects, isEmpty);
      });

      test('途中のセグメントで失敗しても、やり直しは続きのセグメントから取る', () async {
        seed();
        s.failStatus['h1.ts'] = 500;
        queue.enqueue('lib', [hls('master.m3u8')]);
        await run();
        var t = queue.tasks.single;
        expect(t.status, WebTaskStatus.error);
        expect(t.hlsSeg, 1);
        s.failStatus.remove('h1.ts');
        queue.retry(t.id);
        await run();
        t = queue.tasks.single;
        expect(t.status, WebTaskStatus.done, reason: t.error);
        // 先頭セグメントは取り直していない
        expect(s.rangesSeen['h0.ts'], hasLength(1));
        final expected = BytesBuilder()
          ..add(_bytes(5000, 10))
          ..add(_bytes(5000, 11))
          ..add(_bytes(5000, 12));
        expect(s.objects['downloads/master.ts'], expected.takeBytes());
      });
    });
  });

  // 閲覧ページは信用できん。取得で Cookie を第三者へ漏らさず、端末内へ向く URL は取らない
  group('取得の安全策', () {
    // 同じ待ち受けを別のホスト名で指す（Cookie はポートでなくホスト名で分かれる）
    String other(String name) => 'http://localhost:${s.server.port}/m/$name';

    test('別ホストへのリダイレクトには、検出元の Cookie を持ち越さない', () async {
      s.media['clip.mp4'] = _bytes(2000);
      s.redirects['go.mp4'] = other('clip.mp4');
      queue.enqueue('lib', [
        video('go.mp4', headers: {'Cookie': 'sess=abc', 'Referer': 'https://p.example/'}),
      ]);
      await run();
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.mediaRequests, hasLength(2));
      expect(s.mediaRequests[0].value('cookie'), 'sess=abc');
      expect(s.mediaRequests[1].host, 'localhost');
      expect(s.mediaRequests[1].value('cookie'), isNull);
      expect(s.objects['downloads/go.mp4'], hasLength(2000));
    });

    test('Cookie は送り先ごとにブラウザから引き直す', () async {
      final looked = <String>[];
      final q = WebTransferQueue(
        api: api,
        stageDir: await tmp.createTemp('q2-'),
        retryDelay: Duration.zero,
        history: WebHistoryStore(read: () async => null, write: (_) async {}),
        fetcher: WebFetcher(cookieFor: (u) async {
          looked.add(Uri.parse(u).host);
          return Uri.parse(u).host == 'localhost' ? 'cdn=1' : null;
        }),
      );
      addTearDown(q.dispose);
      s.media['clip.mp4'] = _bytes(1000);
      s.redirects['go.mp4'] = other('clip.mp4');
      q.enqueue('lib', [video('go.mp4', headers: {'Cookie': 'sess=abc'})]);
      await q.idle().timeout(const Duration(seconds: 20));
      expect(q.tasks.single.status, WebTaskStatus.done, reason: q.tasks.single.error);
      expect(looked, ['127.0.0.1', 'localhost']);
      expect(s.mediaRequests[0].value('cookie'), 'sess=abc');
      expect(s.mediaRequests[1].value('cookie'), 'cdn=1');
    });

    test('http/https 以外へのリダイレクトはたどらず失敗にする', () async {
      s.redirects['bad.mp4'] = 'file:///data/data/com.r2gallery.app/shared_prefs/x.mp4';
      queue.enqueue('lib', [video('bad.mp4')]);
      await run();
      final t = queue.tasks.single;
      expect(t.status, WebTaskStatus.error);
      expect(t.error, contains('http/https'));
      expect(s.objects, isEmpty);
    });

    test('積んだ時と違う接続先へは送らず、元の接続に戻ると動く', () async {
      var conn = Connection(s.base, 'tok');
      final q = WebTransferQueue(
        api: api,
        stageDir: await tmp.createTemp('q-conn-'),
        retryDelay: Duration.zero,
        connOf: () => conn,
      );
      addTearDown(q.dispose);
      s.media['clip.mp4'] = _bytes(1000);

      // A で積んだ行は、取り込みの途中で別の接続先へ替わっても送らない
      final t = q.enqueue('lib', [video('clip.mp4')]).single;
      conn = Connection('http://127.0.0.1:9', 'tok');
      await q.idle().timeout(const Duration(seconds: 20));
      expect(t.status, WebTaskStatus.queued);
      expect(s.objectPuts, 0);

      // 元の接続へ戻れば動く
      conn = Connection(s.base, 'tok');
      q.wake();
      await q.idle().timeout(const Duration(seconds: 20));
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.objectPuts, 1);
    });

    test('取り込みの途中で接続先が替わったら、送らずに待機へ戻す', () async {
      var conn = Connection(s.base, 'tok');
      final q = WebTransferQueue(
        api: api,
        stageDir: await tmp.createTemp('q-conn2-'),
        retryDelay: Duration.zero,
        connOf: () => conn,
      );
      addTearDown(q.dispose);
      // ゆっくり流れる大きめの物にして、取り込み中に接続を替える
      s.media['clip.mp4'] = _bytes(400 * 1024);
      s.slow.add('clip.mp4');
      final t = q.enqueue('lib', [video('clip.mp4')]).single;
      // 取り込みが走り出すまで待つ
      for (var i = 0; i < 200 && t.status != WebTaskStatus.fetching; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      conn = Connection('http://127.0.0.1:9', 'tok');
      await q.idle().timeout(const Duration(seconds: 30));
      expect(t.status, WebTaskStatus.queued);
      expect(s.objectPuts, 0);

      conn = Connection(s.base, 'tok');
      q.wake();
      await q.idle().timeout(const Duration(seconds: 20));
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.objectPuts, 1);
    });

    for (final op in ['取り消し', '一時停止']) {
      test('接続が替わって待機に戻った行は$opできる', () async {
        var conn = Connection(s.base, 'tok');
        final q = WebTransferQueue(
          api: api,
          stageDir: await tmp.createTemp('q-conn3-'),
          retryDelay: Duration.zero,
          connOf: () => conn,
        );
        addTearDown(q.dispose);
        s.media['clip.mp4'] = _bytes(400 * 1024);
        s.slow.add('clip.mp4');
        final t = q.enqueue('lib', [video('clip.mp4')]).single;
        for (var i = 0; i < 200 && t.status != WebTaskStatus.fetching; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        conn = Connection('http://127.0.0.1:9', 'tok');
        await q.idle().timeout(const Duration(seconds: 30));
        expect(t.status, WebTaskStatus.queued);
        if (op == '取り消し') {
          q.cancel(t.id);
          expect(t.status, WebTaskStatus.cancelled);
        } else {
          q.pause(t.id);
          expect(t.status, WebTaskStatus.paused);
        }
      });
    }

    test('http/https 以外の URL は積んでも取りに行かない', () async {
      queue.enqueue('lib', const [
        DetectedItem('file:///sdcard/DCIM/a.mp4', DetectedKind.video),
        DetectedItem('content://media/external/video/1.mp4', DetectedKind.video),
      ]);
      await run();
      expect(queue.tasks.map((t) => t.status),
          everyElement(WebTaskStatus.error));
      expect(queue.tasks.first.error, contains('http/https'));
      queue.retry(queue.tasks.first.id);
      await run();
      expect(queue.tasks.first.status, WebTaskStatus.error);
      expect(s.mediaRequests, isEmpty);
    });
  });

  group('アプリを消しても取り込みを失わない（#163）', () {
    late MemLedger ledger;
    late Directory stage;
    final opened = <WebTransferQueue>[];

    late Directory root;

    setUp(() async {
      ledger = MemLedger();
      // 「r2g-web-」で始まる一時フォルダは前の版の置き場として起動時に消されるので、別の名前に置く
      root = await Directory.systemTemp.createTemp('r2g-ledger-test-');
      stage = Directory('${root.path}/stage');
      historyJson = null;
    });

    tearDown(() async {
      for (final q in opened) {
        q.dispose();
      }
      opened.clear();
      if (await root.exists()) await root.delete(recursive: true);
    });

    // 開き直すたびに同じ台帳と置き場を読む新しいキューを作る（前のキューは消されたものとして捨てる）
    WebTransferQueue open() {
      final q = WebTransferQueue(
        api: api,
        retryDelay: Duration.zero,
        ledger: ledger,
        persistentStageDir: () async => stage,
        history: WebHistoryStore(
            read: () async => historyJson, write: (v) async => historyJson = v),
      );
      opened.add(q);
      return q;
    }

    Future<void> settle(WebTransferQueue q) async {
      await q.idle().timeout(const Duration(seconds: 20));
      await q.ledgerWritten().timeout(const Duration(seconds: 20));
    }

    Map<String, dynamic> row({
      required String url,
      String name = 'clip.mp4',
      String id = 'wold_1',
      bool hls = false,
      String status = 'uploading',
      bool fetched = true,
      String? pendingKey,
      int keyAttempt = 0,
      int hlsSeg = 0,
      int hlsBytes = 0,
      String? hlsVariant,
      String? error,
    }) =>
        {
          'id': id,
          'lib': 'lib',
          'url': url,
          'headers': <String, String>{},
          'hls': hls,
          'name': name,
          'mime': hls ? 'video/mp2t' : 'video/mp4',
          'status': status,
          'error': ?error,
          'size': 0,
          'hlsSeg': hlsSeg,
          'hlsBytes': hlsBytes,
          'hlsTotal': 0,
          'hlsVariant': ?hlsVariant,
          'pendingKey': ?pendingKey,
          'keyAttempt': keyAttempt,
          'fetched': fetched,
        };

    test('HLS の取得中に一時ファイルが消えたら、欠けた物を完了にせず、やり直しで全部を上げる', () async {
      s.text['v.m3u8'] = '#EXTM3U\n#EXTINF:4,\nh0.ts\n#EXTINF:4,\nh1.ts\n#EXTINF:4,\nh2.ts\n#EXT-X-ENDLIST\n';
      for (var i = 0; i < 3; i++) {
        s.media['h$i.ts'] = _bytes(5000, 10 + i);
      }
      final fetcher = HookFetcher();
      final q = WebTransferQueue(
        api: api,
        fetcher: fetcher,
        retryDelay: Duration.zero,
        ledger: ledger,
        persistentStageDir: () async => stage,
        history: WebHistoryStore(
            read: () async => historyJson, write: (v) async => historyJson = v),
      );
      opened.add(q);
      fetcher.beforeBytes = (url) {
        if (!url.endsWith('h1.ts')) return;
        fetcher.beforeBytes = null;
        stage.listSync().whereType<File>().single.deleteSync();
      };
      final t = q.enqueue(
          'lib', [DetectedItem('${s.base}/m/v.m3u8', DetectedKind.hls)]).single;
      await settle(q);
      expect(t.status, WebTaskStatus.error);
      expect(t.error, contains('一時ファイル'));
      expect(s.objects, isEmpty);

      q.retry(t.id);
      await settle(q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.objects[t.key], [
        ..._bytes(5000, 10),
        ..._bytes(5000, 11),
        ..._bytes(5000, 12),
      ]);
    });

    test('送る前の一時ファイルが消えていたら、やり直しは取り直して上げる', () async {
      final data = _bytes(4000);
      s.media['gone.mp4'] = data;
      await stage.create(recursive: true);
      final file = File('${stage.path}/wold_1.mp4')..writeAsBytesSync(data);
      ledger.value = jsonEncode([
        row(url: '${s.base}/m/gone.mp4', status: 'error', error: '前の失敗'),
      ]);
      final q = open();
      await q.restore();
      final t = q.tasks.single;
      file.deleteSync();

      q.retry(t.id);
      await settle(q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.objects[t.key], data);
    });

    test('取得の途中で消されても、次の起動で続きから取って1つだけ上げる', () async {
      final data = _bytes(400 * 1024);
      s.media['slow.mp4'] = data;
      s.slow.add('slow.mp4');
      final first = open();
      final t = first.enqueue('lib', [video('slow.mp4')]).single;
      for (var i = 0; i < 300 && t.loaded < 8192; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(ledger.rows.single['status'], 'fetching');
      // アプリが消えた（キューごと捨てられた）
      first.dispose();
      opened.remove(first);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final partial = stage.listSync().whereType<File>().single.lengthSync();
      expect(partial, greaterThan(0));

      s.slow.remove('slow.mp4');
      final again = open();
      await again.restore();
      await settle(again);
      final r = again.tasks.single;
      expect(r.status, WebTaskStatus.done, reason: r.error);
      expect(s.objects.keys, ['downloads/slow.mp4']);
      expect(s.objects['downloads/slow.mp4'], data);
      // 2回目は落とせた所から Range で取っている
      expect(s.rangesSeen['slow.mp4']!.last, 'bytes=$partial-');
      expect(ledger.rows, isEmpty);
      expect(stage.listSync(), isEmpty);
    });

    test('取り終えた印を書く前に消されていたら、416 で止まらず取り直して1つだけ上げる', () async {
      final data = _bytes(3000);
      s.media['done.mp4'] = data;
      s.strictRange.add('done.mp4');
      await stage.create(recursive: true);
      // 全部落とし終えたが、台帳の fetched はまだ false のまま消された
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      ledger.value = jsonEncode([
        row(url: video('done.mp4').url, name: 'done.mp4', status: 'fetching', fetched: false)
      ]);
      final q = open();
      await q.restore();
      await settle(q);
      final r = q.tasks.single;
      expect(r.status, WebTaskStatus.done, reason: r.error);
      expect(s.objects.keys, ['downloads/done.mp4']);
      expect(s.objects['downloads/done.mp4'], data);
      expect(s.rangesSeen['done.mp4'], ['bytes=3000-', null]);
    });

    test('送り終えた直後に消されていたら、送り直さず完了にする（name (2) を作らない）', () async {
      final data = _bytes(3000);
      final url = video('clip.mp4').url;
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      s.objects['downloads/clip.mp4'] = data;
      s.existingKeys.add('downloads/clip.mp4');
      ledger.value = jsonEncode(
          [row(url: url, pendingKey: 'downloads/clip.mp4', keyAttempt: 1)]);
      final q = open();
      await q.restore();
      await settle(q);
      final t = q.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(t.key, 'downloads/clip.mp4');
      expect(s.objects.keys, ['downloads/clip.mp4']);
      expect((await q.history.list()).single.key, 'downloads/clip.mp4');
      expect(s.rangesSeen['downloads/clip.mp4'], [null]);
    });

    test('送りかけで消され、送り先にまだ無ければ同じ名前で送る', () async {
      final data = _bytes(3000);
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      ledger.value = jsonEncode([
        row(url: video('clip.mp4').url, pendingKey: 'downloads/clip.mp4', keyAttempt: 1)
      ]);
      final q = open();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.done, reason: q.tasks.single.error);
      expect(s.objects.keys, ['downloads/clip.mp4']);
      expect(s.objects['downloads/clip.mp4'], data);
    });

    test('送り先に大きさの違う別ファイルがあれば、自分のものとみなさず次の名前で送る', () async {
      final data = _bytes(3000);
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      s.objects['downloads/clip.mp4'] = _bytes(10);
      s.existingKeys.add('downloads/clip.mp4');
      ledger.value = jsonEncode([
        row(url: video('clip.mp4').url, pendingKey: 'downloads/clip.mp4', keyAttempt: 1)
      ]);
      final q = open();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.key, 'downloads/clip (2).mp4');
      expect(s.objects['downloads/clip (2).mp4'], data);
      expect(s.objects['downloads/clip.mp4'], _bytes(10));
    });

    test('同じサイズの別ファイルを復旧済みと誤認せず、自分のデータを保存する', () async {
      final data = _bytes(3000, 7);
      final other = _bytes(3000, 11);
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      // 送信前の台帳保存後に停止し、別の端末が同名・同サイズの別ファイルを置いた。
      s.objects['downloads/clip.mp4'] = other;
      s.existingKeys.add('downloads/clip.mp4');
      ledger.value = jsonEncode([
        row(url: video('clip.mp4').url, pendingKey: 'downloads/clip.mp4', keyAttempt: 1)
      ]);
      final q = open();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.key, 'downloads/clip (2).mp4');
      expect(s.objects['downloads/clip (2).mp4'], data);
      expect(s.objects['downloads/clip.mp4'], other);
    });

    for (final failure in ['503', '途中切断', '短い応答']) {
      test('復旧の安全性: 内容照合が$failureなら原本と台帳を残し再試行できる', () async {
        final data = _bytes(3000);
        await stage.create(recursive: true);
        final source = File('${stage.path}/wold_1.mp4')..writeAsBytesSync(data);
        s.objects['downloads/clip.mp4'] = data;
        s.existingKeys.add('downloads/clip.mp4');
        if (failure == '途中切断') {
          s.dropAlways['downloads/clip.mp4'] = 1500;
        } else if (failure == '短い応答') {
          s.shortBodies['downloads/clip.mp4'] = 1500;
        } else {
          s.failStatus['downloads/clip.mp4'] = 503;
        }
        ledger.value = jsonEncode([
          row(url: video('clip.mp4').url, pendingKey: 'downloads/clip.mp4', keyAttempt: 1)
        ]);
        final q = open();
        await q.restore();
        await settle(q);
        expect(q.tasks.single.status, WebTaskStatus.error);
        expect(q.tasks.single.error, isNotEmpty);
        expect(source.readAsBytesSync(), data);
        expect(ledger.rows.single['id'], 'wold_1');
        expect(await q.history.list(), isEmpty);
        expect(s.objectPuts, 0);

        s.failStatus.clear();
        s.shortBodies.clear();
        s.dropAlways.clear();
        q.retry(q.tasks.single.id);
        await settle(q);
        expect(q.tasks.single.status, WebTaskStatus.done);
        expect(s.objectPuts, 0);
        expect(ledger.rows, isEmpty);
        expect(source.existsSync(), isFalse);
        expect(s.objects.keys, ['downloads/clip.mp4']);
      });
    }

    test('復旧の安全性: 大容量の送信済み動画も内容を照合し二重に送らない', () async {
      final data = _bytes(9 * 1024 * 1024);
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      s.objects['downloads/clip.mp4'] = data;
      s.existingKeys.add('downloads/clip.mp4');
      ledger.value = jsonEncode([
        row(url: video('clip.mp4').url, pendingKey: 'downloads/clip.mp4', keyAttempt: 1)
      ]);
      final q = open();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.done);
      expect(s.objects.keys, ['downloads/clip.mp4']);
      expect(s.multipartCreates, 0);
      expect(s.objectPuts, 0);
      expect(s.rangesSeen['downloads/clip.mp4'], [null]);
      expect(ledger.rows, isEmpty);
      expect(stage.listSync(), isEmpty);
    });

    for (final size in [3000, 9 * 1024 * 1024]) {
      test('復旧の安全性: ${size > ApiClient.multipartThreshold ? 'multipart' : '単発PUT'}の保存結果が不正なら完了にせず原本と台帳を残す', () async {
        final data = _bytes(size);
        await stage.create(recursive: true);
        final source = File('${stage.path}/wold_1.mp4')..writeAsBytesSync(data);
        ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
        s.wrongReceipt = true;
        final q = open();
        await q.restore();
        await settle(q);
        expect(q.tasks.single.status, WebTaskStatus.error);
        expect(q.tasks.single.error, contains('アップロード結果を確認できません'));
        expect(source.readAsBytesSync(), data);
        expect(ledger.rows.single['id'], 'wold_1');
        expect(await q.history.list(), isEmpty);

        final uploads = s.objectPuts + s.multipartCreates;
        s.wrongReceipt = false;
        q.retry(q.tasks.single.id);
        await settle(q);
        expect(q.tasks.single.status, WebTaskStatus.done);
        expect(s.objectPuts + s.multipartCreates, uploads);
        expect(ledger.rows, isEmpty);
        expect(source.existsSync(), isFalse);
      });
    }

    for (final completion in [false, true]) {
      test('復旧の安全性: ${completion ? '完了' : '送信前'}の台帳書込み失敗では原本と台帳を残し再試行できる', () async {
        final data = _bytes(3000);
        await stage.create(recursive: true);
        final source = File('${stage.path}/wold_1.mp4')..writeAsBytesSync(data);
        ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
        ledger.failWrites = !completion;
        ledger.failEmptyWrites = completion;
        final q = open();
        await q.restore();
        await settle(q);
        expect(q.tasks.single.status, WebTaskStatus.error);
        expect(q.tasks.single.error, contains('転送状態を保存できません'));
        expect(source.readAsBytesSync(), data);
        expect(ledger.rows.single['id'], 'wold_1');
        expect(await q.history.list(), isEmpty);
        expect(s.objectPuts, completion ? 1 : 0);

        ledger.failWrites = false;
        ledger.failEmptyWrites = false;
        q.retry(q.tasks.single.id);
        await settle(q);
        expect(q.tasks.single.status, WebTaskStatus.done);
        expect(s.objectPuts, 1);
        expect(s.objects['downloads/clip.mp4'], data);
        expect(ledger.rows, isEmpty);
        expect(source.existsSync(), isFalse);
      });
    }

    test('取り終えたはずの一時ファイルが消えていたら、最初から取り直す', () async {
      final data = _bytes(5000);
      s.media['clip.mp4'] = data;
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      final q = open();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.done, reason: q.tasks.single.error);
      expect(s.objects['downloads/clip.mp4'], data);
      expect(s.rangesSeen['clip.mp4'], [null]);
    });

    test('URL の期限が切れて取り直せない時は、理由を出してやり直せる行にする', () async {
      s.media['gone.mp4'] = _bytes(5000);
      s.failStatus['gone.mp4'] = 403;
      ledger.value = jsonEncode(
          [row(url: video('gone.mp4').url, name: 'gone.mp4', status: 'fetching', fetched: false)]);
      final q = open();
      await q.restore();
      await settle(q);
      final t = q.tasks.single;
      expect(t.status, WebTaskStatus.error);
      expect(t.error, contains('403'));
      // 失敗の行は台帳に残り、もう一度開いてもやり直しの手段が残る
      expect(ledger.rows.single['status'], 'error');
      s.failStatus.remove('gone.mp4');
      q.retry(t.id);
      await settle(q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
    });

    test('HLS は記録した所まで切り詰めて、続きのセグメントから取る', () async {
      s.text['v.m3u8'] = '#EXTM3U\n#EXTINF:4,\na0.ts\n#EXTINF:4,\na1.ts\n#EXTINF:4,\na2.ts\n#EXT-X-ENDLIST\n';
      for (var i = 0; i < 3; i++) {
        s.media['a$i.ts'] = _bytes(4000, 20 + i);
      }
      await stage.create(recursive: true);
      // 1つ目は記録済み。2つ目は途中まで書いた所で消された（台帳には入っていない）
      File('${stage.path}/wold_1.ts')
          .writeAsBytesSync([..._bytes(4000, 20), ..._bytes(1500, 21)]);
      final url = '${s.base}/m/v.m3u8';
      ledger.value = jsonEncode([
        row(url: url, name: 'v.ts', hls: true, status: 'fetching', fetched: false,
            hlsSeg: 1, hlsBytes: 4000, hlsVariant: url)
      ]);
      final q = open();
      await q.restore();
      await settle(q);
      final t = q.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      final expected = BytesBuilder()
        ..add(_bytes(4000, 20))
        ..add(_bytes(4000, 21))
        ..add(_bytes(4000, 22));
      expect(s.objects['downloads/v.ts'], expected.takeBytes());
      expect(s.rangesSeen.containsKey('a0.ts'), isFalse);
    });

    test('一時停止の行は止めたまま、失敗の行は理由付きで戻す', () async {
      ledger.value = jsonEncode([
        row(url: video('p.mp4').url, name: 'p.mp4', id: 'wold_1', status: 'paused', fetched: false),
        row(url: video('e.mp4').url, name: 'e.mp4', id: 'wold_2', status: 'error', fetched: false, error: 'HTTP 500'),
      ]);
      final q = open();
      await q.restore();
      await settle(q);
      expect(q.tasks.map((t) => t.status), [WebTaskStatus.paused, WebTaskStatus.error]);
      expect(q.tasks.last.error, 'HTTP 500');
      expect(s.mediaRequests, isEmpty);
    });

    test('台帳に入った http/https 以外の URL や壊れた行は戻さず、型の違う項目は無視する', () async {
      ledger.value = jsonEncode([
        row(url: 'file:///sdcard/a.mp4'),
        {'id': 3},
        'oops',
        // 型の違う項目が混じっても落ちない
        {...row(url: 'https://cdn.example.com/x.mp4', status: 'paused', fetched: false), 'hlsVariant': 5, 'size': 'big', 'headers': 'x'},
      ]);
      final q = open();
      await q.restore();
      expect(q.tasks.map((t) => t.url), ['https://cdn.example.com/x.mp4']);
      expect(q.tasks.single.hlsVariant, isNull);
      expect(q.tasks.single.headers, isEmpty);
      expect(s.mediaRequests, isEmpty);
    });

    test('壊れた台帳でも起動は止まらず、空から始める', () async {
      ledger.value = '{not json';
      final q = open();
      await q.restore();
      expect(q.tasks, isEmpty);
    });

    test('台帳に無い一時ファイルは片付ける', () async {
      await stage.create(recursive: true);
      File('${stage.path}/stray.mp4').writeAsBytesSync([1, 2, 3]);
      final q = open();
      await q.restore();
      expect(stage.listSync(), isEmpty);
    });

    test('台帳を読めなかった時は、前回の台帳も一時ファイルも消さない', () async {
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(_bytes(100));
      final before = jsonEncode([row(url: video('clip.mp4').url, status: 'paused', fetched: false)]);
      ledger.value = before;
      ledger.failRead = true;
      final q = open();
      await q.restore();
      s.media['new.mp4'] = _bytes(10);
      q.enqueue('lib', [video('new.mp4')]);
      await settle(q);
      expect(ledger.value, before);
      expect(ledger.writes, 0);
      expect(File('${stage.path}/wold_1.mp4').existsSync(), isTrue);
      // 台帳に書けんでも、新しい取り込みは止めずに送り終える
      expect(q.tasks.where((t) => t.name == 'new.mp4').single.status, WebTaskStatus.done);
    });

    test('読み戻す前に積んだ取り込みでも、前回の台帳を上書きせず両方戻す', () async {
      s.media['new.mp4'] = _bytes(10);
      ledger.value = jsonEncode([
        row(url: video('old.mp4').url, name: 'old.mp4', status: 'paused', fetched: false),
      ]);
      final q = open();
      // 起動直後、台帳を読み終える前に積まれた
      q.enqueue('lib', [video('new.mp4')]);
      await q.restore();
      await settle(q);
      expect(q.tasks.map((t) => t.name), containsAll(['old.mp4', 'new.mp4']));
      expect(q.tasks.where((t) => t.name == 'old.mp4').single.status, WebTaskStatus.paused);
      expect(ledger.rows.map((r) => r['name']), ['old.mp4']);
    });

    test('完了にする時には、台帳からもう外れている（完了直後に畳まれても取り直さない）', () async {
      s.media['clip.mp4'] = _bytes(3000);
      final q = open();
      final seen = <bool>[];
      WebTransferTask? watched;
      q.addListener(() {
        final w = watched;
        if (w != null && w.status == WebTaskStatus.done) {
          seen.add(ledger.rows.any((r) => r['id'] == w.id));
        }
      });
      final t = q.enqueue('lib', [video('clip.mp4')]).single;
      watched = t;
      await settle(q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(seen, isNotEmpty);
      expect(seen, everyElement(isFalse));
      expect((await q.history.list()).single.key, 'downloads/clip.mp4');
    });

    test('同じ名前・同じ大きさの別ファイルが先にあれば、自分の物とみなさず次の名前で送る', () async {
      final data = _bytes(3000);
      s.media['clip.mp4'] = data;
      s.objects['downloads/clip.mp4'] = _bytes(3000, 99);
      s.existingKeys.add('downloads/clip.mp4');
      final q = open();
      final t = q.enqueue('lib', [video('clip.mp4')]).single;
      await settle(q);
      expect(t.key, 'downloads/clip (2).mp4');
      expect(s.objects['downloads/clip (2).mp4'], data);
      expect(s.objects['downloads/clip.mp4'], _bytes(3000, 99));
    });

    // 8MB のパート3つ分。送信を途中で止められる大きさにする
    const big = 24 * 1024 * 1024;

    WebTransferQueue openResumable(
        {Connection? Function()? connOf,
        Duration retryDelay = Duration.zero,
        ThumbMaker? makeThumb,
        WebHistoryStore? history}) {
      final q = WebTransferQueue(
        api: api,
        makeThumb: makeThumb,
        transferApi: ApiClientTransferApi(api),
        retryDelay: retryDelay,
        ledger: ledger,
        persistentStageDir: () async => stage,
        connOf: connOf,
        history: history ??
            WebHistoryStore(
                read: () async => historyJson,
                write: (v) async => historyJson = v),
      );
      opened.add(q);
      return q;
    }

    Future<void> waitUntil(bool Function() cond) async {
      for (var i = 0; i < 1000 && !cond(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(cond(), isTrue);
    }

    int checkpointed() {
      final rows = ledger.rows;
      if (rows.isEmpty) return 0;
      return ((rows.first as Map)['parts'] as List?)?.length ?? 0;
    }

    /// 取得済みの 24MB を積み、パート [confirmed]+1 の返事が来ない所まで送る。
    Future<({WebTransferQueue q, Uint8List data})> sendUntilStalled(
        {int confirmed = 2, Connection? Function()? connOf}) async {
      final data = _bytes(big);
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      s.stallPart = confirmed + 1;
      final q = openResumable(connOf: connOf);
      await q.restore();
      // 止めるパートが届く前に先へ進むと、消した後に届いて次の起動の送信に混ざる
      await waitUntil(() => checkpointed() == confirmed && s.stalls == 1);
      return (q: q, data: data);
    }

    /// 送りかけの行（uploadId は u9、サーバーは知らない）を台帳に直接作る。
    Map<String, dynamic> sending(
            {Object? uploadId = 'u9', Object? parts, String status = 'uploading'}) =>
        {
          ...row(
              url: video('clip.mp4').url,
              status: status,
              pendingKey: 'downloads/clip.mp4',
              keyAttempt: 1),
          'uploadId': uploadId,
          'parts': parts ??
              [
                {'partNumber': 1, 'etag': 'e1'},
              ],
        };

    Future<void> stageBytes(int n) async {
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(_bytes(n));
    }

    test('大きい取り込みの送信中に消されても、次の起動で続きのパートから送る', () async {
      final first = await sendUntilStalled();
      first.q.dispose();
      opened.remove(first.q);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(s.multipartAborts, 0);
      expect(s.partNumbers, [1, 2]);

      s.stallPart = null;
      s.partNumbers.clear();
      final again = openResumable();
      final seen = <int>[];
      again.addListener(() {
        if (again.tasks.isNotEmpty) seen.add(again.tasks.single.loaded);
      });
      await again.restore();
      await settle(again);
      final t = again.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.partNumbers, [3]);
      expect(s.multipartCreates, 1);
      expect(s.objects['downloads/clip.mp4'], first.data);
      // 進捗は確定済みの分から始まり、戻らない
      expect(seen.first, 16 * 1024 * 1024);
      expect(seen, [...seen]..sort());
      expect(t.uploadId, isNull);
      expect(t.parts, isEmpty);
      expect(ledger.rows, isEmpty);
    });

    test('送信の続きで同じ名前を別の物が取っていたら、開いていた multipart を閉じて次の名前へ', () async {
      final first = await sendUntilStalled();
      first.q.dispose();
      opened.remove(first.q);
      s.stallPart = null;
      s.takenAtComplete.add('downloads/clip.mp4');
      final again = openResumable();
      await again.restore();
      await settle(again);
      final t = again.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(t.key, 'downloads/clip (2).mp4');
      expect(s.multipartAborts, 1);
      expect(s.abortedKeys, ['downloads/clip.mp4']);
      expect(s.objects['downloads/clip (2).mp4'], first.data);
    });

    test('uploadId の無い古い台帳も読める', () async {
      await stageBytes(9 * 1024 * 1024);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      final q = openResumable();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.done, reason: q.tasks.single.error);
      expect(s.partNumbers, [1, 2]);
      expect(s.multipartCreates, 1);
    });

    test('台帳の uploadId と parts の型が違えば、始めていない扱いで最初から送る', () async {
      await stageBytes(9 * 1024 * 1024);
      ledger.value = jsonEncode([sending(uploadId: 5, parts: 'x')]);
      final q = openResumable();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.done, reason: q.tasks.single.error);
      expect(s.partNumbers, [1, 2]);
    });

    test('台帳の uploadId がサーバーで失効していたら、作り直して最初から送る', () async {
      await stageBytes(9 * 1024 * 1024);
      ledger.value = jsonEncode([sending()]);
      final q = openResumable();
      await q.restore();
      await settle(q);
      final t = q.tasks.single;
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(t.key, 'downloads/clip.mp4');
      expect(s.multipartCreates, 1);
      expect(s.partNumbers, [1, 2]);
    });

    for (final state in ['送信中', '一時停止中']) {
      test('$stateの取り消しは、開いていた multipart を閉じる', () async {
        final first = await sendUntilStalled(confirmed: 1);
        final t = first.q.tasks.single;
        if (state == '一時停止中') {
          first.q.pause(t.id);
          await waitUntil(() => t.status == WebTaskStatus.paused);
          expect(s.multipartAborts, 0);
          expect(t.uploadId, isNotNull);
        }
        first.q.cancel(t.id);
        await waitUntil(() => s.multipartAborts == 1);
        expect(t.status, WebTaskStatus.cancelled);
        expect(t.uploadId, isNull);
        expect(t.parts, isEmpty);
      });
    }

    test('一時停止して再開すると、同じ multipart の続きから送る', () async {
      final first = await sendUntilStalled(confirmed: 1);
      final t = first.q.tasks.single;
      first.q.pause(t.id);
      await waitUntil(() => t.status == WebTaskStatus.paused);
      s.stallPart = null;
      first.q.resume(t.id);
      await settle(first.q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.multipartCreates, 1);
      expect(s.multipartAborts, 0);
      expect(s.partNumbers, [1, 2, 3]);
    });

    test('失敗した行は multipart を残し、一覧から消す時に閉じる', () async {
      await stageBytes(17 * 1024 * 1024);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      // 通信ではない失敗で止まった行を作る
      s.failPart = 2;
      final q = openResumable();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.error);
      expect(q.tasks.single.uploadId, isNotNull);
      expect(checkpointed(), 1);
      expect(s.multipartAborts, 0);
      q.clearFinished();
      await waitUntil(() => s.multipartAborts == 1);
      expect(s.abortedKeys, ['downloads/clip.mp4']);
    });

    test('一時ファイルが消えていたら、古い multipart を閉じてから取り直して送る', () async {
      final first = await sendUntilStalled(confirmed: 1);
      first.q.dispose();
      opened.remove(first.q);
      File('${stage.path}/wold_1.mp4').deleteSync();
      // 取り直すと前と違う中身が返る。古いパート1が混ざれば一致しない
      final fresh = _bytes(big, 3);
      s.media['clip.mp4'] = fresh;
      s.stallPart = null;
      s.partNumbers.clear();
      final again = openResumable();
      await again.restore();
      await settle(again);
      expect(again.tasks.single.status, WebTaskStatus.done,
          reason: again.tasks.single.error);
      expect(s.multipartAborts, 1);
      expect(s.partNumbers, [1, 2, 3]);
      expect(s.objects['downloads/clip.mp4'], fresh);
    });

    for (final same in [true, false]) {
      test('送りかけの名前に${same ? '自分の物' : '別の物'}があれば、開いていた multipart を閉じる', () async {
        await stageBytes(9 * 1024 * 1024);
        s.objects['downloads/clip.mp4'] = same ? _bytes(9 * 1024 * 1024) : _bytes(10);
        s.existingKeys.add('downloads/clip.mp4');
        ledger.value = jsonEncode([sending()]);
        // abort が失敗しても行は止めない
        s.failAbort = true;
        final q = openResumable();
        await q.restore();
        await settle(q);
        final t = q.tasks.single;
        expect(t.status, WebTaskStatus.done, reason: t.error);
        expect(t.key, same ? 'downloads/clip.mp4' : 'downloads/clip (2).mp4');
        expect(t.uploadId, isNull);
        await waitUntil(() => s.multipartAborts == 1);
        expect(s.abortedKeys, ['downloads/clip.mp4']);
        expect(s.multipartCreates, same ? 0 : 1);
      });
    }

    test('接続が替わった後の abort は、積んだ時の接続へ送る', () async {
      var conn = Connection(s.base, 'tok');
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(_bytes(9 * 1024 * 1024));
      ledger.value = jsonEncode([
        {...sending(status: 'paused'), 'connEndpoint': s.base, 'connToken': 'tok'}
      ]);
      final q = openResumable(connOf: () => conn);
      await q.restore();
      conn = Connection('http://127.0.0.1:9', 'other');
      api.setConnection(conn);
      q.cancel(q.tasks.single.id);
      await waitUntil(() => s.multipartAborts == 1);
    });

    test('大きい取り込みの保存結果が不正なら、完了にせず原本と台帳を残し、送り直さない', () async {
      await stageBytes(9 * 1024 * 1024);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      s.wrongReceipt = true;
      final q = openResumable();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.error);
      expect(q.tasks.single.error, contains('アップロード結果を確認できません'));
      expect(ledger.rows.single['id'], 'wold_1');
      s.wrongReceipt = false;
      q.retry(q.tasks.single.id);
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.done, reason: q.tasks.single.error);
      expect(s.multipartCreates, 1);
    });

    test('続きから送った物の保存結果が不正でも、作り直して送り直さない', () async {
      final first = await sendUntilStalled(confirmed: 1);
      first.q.dispose();
      opened.remove(first.q);
      s.stallPart = null;
      s.wrongReceipt = true;
      final again = openResumable();
      await again.restore();
      await settle(again);
      final t = again.tasks.single;
      expect(t.status, WebTaskStatus.error);
      expect(t.error, contains('アップロード結果を確認できません'));
      expect(s.multipartCreates, 1);
      expect(s.multipartAborts, 0);
    });

    WebTransferQueue openDropping(DroppingFetcher fetcher) {
      final q = WebTransferQueue(
        api: api,
        fetcher: fetcher,
        retryDelay: Duration.zero,
        ledger: ledger,
        persistentStageDir: () async => stage,
        history: WebHistoryStore(
            read: () async => historyJson, write: (v) async => historyJson = v),
      );
      opened.add(q);
      return q;
    }

    test('オフラインの間は始めず、戻ったら続きから取る', () async {
      s.media['clip.mp4'] = _bytes(5000);
      final q = open();
      q.setOnline(false);
      final t = q.enqueue('lib', [video('clip.mp4')]).single;
      // 回線待ちの行だけなら、片付いたとみなして固まらない
      await settle(q);
      expect(t.status, WebTaskStatus.queued);
      expect(s.mediaRequests, isEmpty);
      q.setOnline(true);
      await settle(q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.objects['downloads/clip.mp4'], _bytes(5000));
    });

    test('取得中に回線が切れたら失敗にせず待機に戻る', () async {
      s.media['clip.mp4'] = _bytes(5000);
      final fetcher = DroppingFetcher();
      final q = openDropping(fetcher);
      fetcher.beforeDrop = () => q.setOnline(false);
      final t = q.enqueue('lib', [video('clip.mp4')]).single;
      await settle(q);
      expect(t.status, WebTaskStatus.queued, reason: t.error);
      expect(t.error, isNull);
      // 取り直しの回数は今まで通り
      expect(fetcher.calls, 1 + q.maxNetRetries);
      expect(File('${stage.path}/${t.id}.mp4').lengthSync(), 1000);
      expect((ledger.rows.single as Map)['status'], 'queued');

      fetcher.dead = false;
      q.setOnline(true);
      await settle(q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.rangesSeen['clip.mp4'], ['bytes=1000-']);
      expect(s.objects['downloads/clip.mp4'], _bytes(5000));
    });

    test('オンラインのまま通信の失敗が尽きたら今通り失敗', () async {
      final q = openDropping(DroppingFetcher());
      final t = q.enqueue('lib', [video('clip.mp4')]).single;
      await settle(q);
      expect(t.status, WebTaskStatus.error);
    });

    /// パート 3 の途中で回線が切れた 24MB の行を作る。
    Future<({WebTransferQueue q, WebTransferTask t, Uint8List data})>
        cutWhileSending() async {
      final data = _bytes(big);
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      final q = openResumable();
      s.cutPart = 3;
      s.onCut = () => q.setOnline(false);
      await q.restore();
      await settle(q);
      return (q: q, t: q.tasks.single, data: data);
    }

    test('送信中に回線が切れたら待機に戻り、戻ると続きのパートから送る', () async {
      final r = await cutWhileSending();
      expect(r.t.status, WebTaskStatus.queued, reason: r.t.error);
      expect(r.t.uploadId, isNotNull);
      expect(r.t.pendingKey, 'downloads/clip.mp4');
      expect(checkpointed(), 2);
      expect(s.partNumbers, [1, 2]);
      expect(File('${stage.path}/wold_1.mp4').existsSync(), isTrue);

      s.cutPart = null;
      r.q.setOnline(true);
      await settle(r.q);
      expect(r.t.status, WebTaskStatus.done, reason: r.t.error);
      expect(s.partNumbers, [1, 2, 3]);
      expect(s.multipartCreates, 1);
      expect(s.multipartAborts, 0);
      expect(s.objects['downloads/clip.mp4'], r.data);
    });

    test('オフライン待機中の行を取り消せる', () async {
      final r = await cutWhileSending();
      r.q.cancel(r.t.id);
      expect(r.t.status, WebTaskStatus.cancelled);
      await waitUntil(() => s.multipartAborts == 1);
      await waitUntil(() => !File('${stage.path}/wold_1.mp4').existsSync());
    });

    test('オフライン待機中の行を一時停止でき、回線が戻っても止まったまま', () async {
      final r = await cutWhileSending();
      r.q.pause(r.t.id);
      expect(r.t.status, WebTaskStatus.paused);
      s.cutPart = null;
      r.q.setOnline(true);
      await settle(r.q);
      expect(r.t.status, WebTaskStatus.paused);
      r.q.resume(r.t.id);
      await settle(r.q);
      expect(r.t.status, WebTaskStatus.done, reason: r.t.error);
      expect(s.partNumbers, [1, 2, 3]);
    });

    test('送信済みかの照合中に回線が切れても待機に戻る', () async {
      await stageBytes(5000);
      s.objects['downloads/clip.mp4'] = _bytes(5000);
      s.existingKeys.add('downloads/clip.mp4');
      s.dropAlways['downloads/clip.mp4'] = 100;
      ledger.value = jsonEncode([
        row(url: video('clip.mp4').url, pendingKey: 'downloads/clip.mp4', keyAttempt: 1)
      ]);
      final q = openResumable();
      s.onCut = () => q.setOnline(false);
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.queued, reason: q.tasks.single.error);
      s.dropAlways.clear();
      q.setOnline(true);
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.done, reason: q.tasks.single.error);
      expect(s.objectPuts, 0);
    });

    test('通信断ではない失敗は、オフラインでも待機に戻さない', () async {
      await stageBytes(9 * 1024 * 1024);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      final q = openResumable();
      s.noEtagPart = 1;
      s.onCut = () => q.setOnline(false);
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.error);
    });

    test('壊れた応答は通信断ではないので、オフラインでも待機に戻さない', () async {
      await stageBytes(9 * 1024 * 1024);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      final q = openResumable();
      s.brokenPart = 1;
      s.onCut = () => q.setOnline(false);
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.error);
    });

    test('取り直しを待つ間に回線が戻ったら、同じ実行が二重に取らず完了する', () async {
      s.media['clip.mp4'] = _bytes(5000);
      final fetcher = DroppingFetcher();
      final q = openDropping(fetcher);
      fetcher.beforeDrop = () {
        q.setOnline(false);
        // 落ちた後の取り直しより先に回線を戻す
        scheduleMicrotask(() {
          fetcher.dead = false;
          q.setOnline(true);
        });
      };
      final t = q.enqueue('lib', [video('clip.mp4')]).single;
      await settle(q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(fetcher.calls, 2);
      expect(s.rangesSeen['clip.mp4'], ['bytes=1000-']);
      expect(s.objects['downloads/clip.mp4'], _bytes(5000));
    });

    test('HLS の取得中に回線が切れたら待機に戻り、戻ると続きのセグメントから取る', () async {
      s.text['v.m3u8'] =
          '#EXTM3U\n#EXTINF:1,\na.ts\n#EXTINF:1,\nb.ts\n#EXT-X-ENDLIST\n';
      s.media['a.ts'] = _bytes(100, 1);
      s.media['b.ts'] = _bytes(100, 2);
      final fetcher = DroppingFetcher()..deadSegment = 'b.ts';
      final q = openDropping(fetcher);
      fetcher.beforeDrop = () => q.setOnline(false);
      final t = q.enqueue('lib',
          [DetectedItem('${s.base}/m/v.m3u8', DetectedKind.hls, const {})]).single;
      await settle(q);
      expect(t.status, WebTaskStatus.queued, reason: t.error);
      expect(t.hlsSeg, 1);
      expect(fetcher.segmentCalls, 1 + q.maxNetRetries);

      fetcher.deadSegment = null;
      q.setOnline(true);
      await settle(q);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.rangesSeen['a.ts'], hasLength(1));
      expect(s.objects[t.key], [..._bytes(100, 1), ..._bytes(100, 2)]);
    });

    /// 24MB の取得済みの行を、パート 3 が [times] 回切れる送り先へ送り始める。
    Future<({WebTransferQueue q, WebTransferTask t, Uint8List data, List<WebTaskStatus> seen})>
        sendWithDrops(int times,
            {Duration retryDelay = Duration.zero,
            Connection? Function()? connOf}) async {
      final data = _bytes(big);
      await stage.create(recursive: true);
      File('${stage.path}/wold_1.mp4').writeAsBytesSync(data);
      ledger.value = jsonEncode([
        {
          ...row(url: video('clip.mp4').url),
          if (connOf != null) 'connEndpoint': s.base,
        }
      ]);
      s.cutPart = 3;
      s.cutTimes = times;
      final q = openResumable(retryDelay: retryDelay, connOf: connOf);
      final seen = <WebTaskStatus>[];
      q.addListener(() {
        if (q.tasks.isNotEmpty) seen.add(q.tasks.single.status);
      });
      await q.restore();
      return (q: q, t: q.tasks.single, data: data, seen: seen);
    }

    test('送信中に一度切れても、失敗にせず次のパートから送る', () async {
      final r = await sendWithDrops(1);
      await settle(r.q);
      expect(r.t.status, WebTaskStatus.done, reason: r.t.error);
      expect(r.seen, isNot(contains(WebTaskStatus.error)));
      expect(s.partNumbers, [1, 2, 3]);
      expect(s.multipartCreates, 1);
      expect(s.objects.keys, ['downloads/clip.mp4']);
      expect(s.objects['downloads/clip.mp4'], r.data);
    });

    test('一括送信の応答だけ落ちた時は、照合して送信済みにする', () async {
      await stageBytes(5000);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      s.cutPutResponse = true;
      final q = openResumable();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.done, reason: q.tasks.single.error);
      expect(q.tasks.single.key, 'downloads/clip.mp4');
      expect(s.objectPuts, 1);
      expect(s.objects.keys, ['downloads/clip.mp4']);
    });

    const wait = Duration(milliseconds: 200);

    test('切断が回線の知らせより先に来ても、待つ間にオフラインと分かれば待機に戻る', () async {
      final r = await sendWithDrops(1000, retryDelay: wait);
      await waitUntil(() => s.cuts == 1);
      r.q.setOnline(false);
      await settle(r.q);
      expect(r.t.status, WebTaskStatus.queued, reason: r.t.error);
      expect(s.cuts, 1 + r.q.maxNetRetries);
      expect(r.t.uploadId, isNotNull);
      expect(checkpointed(), 2);
    });

    test('オンラインのまま送信の切断が尽きたら今通り失敗', () async {
      final r = await sendWithDrops(1000);
      await settle(r.q);
      expect(r.t.status, WebTaskStatus.error);
      expect(s.cuts, 1 + r.q.maxNetRetries);
    });

    for (final op in ['取り消し', '一時停止']) {
      test('送信の取り直しを待つ間の$opは、送り直さずに効く', () async {
        final r = await sendWithDrops(1, retryDelay: wait);
        await waitUntil(() => s.cuts == 1);
        // 切れた通知が届いて待ちに入ってから頼む
        await Future<void>.delayed(const Duration(milliseconds: 50));
        op == '取り消し' ? r.q.cancel(r.t.id) : r.q.pause(r.t.id);
        await settle(r.q);
        expect(r.t.status,
            op == '取り消し' ? WebTaskStatus.cancelled : WebTaskStatus.paused);
        expect(s.partNumbers, [1, 2]);
        expect(s.objects, isEmpty);
      });
    }

    test('送信の取り直しを待つ間に接続先が替わったら、送らずに待機へ戻す', () async {
      var conn = Connection(s.base, 'tok');
      final r = await sendWithDrops(1, retryDelay: wait, connOf: () => conn);
      await waitUntil(() => s.cuts == 1);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // 同じサーバーを別名で指し、送ってしまえば届く状態にする
      conn = Connection(s.base.replaceFirst('127.0.0.1', 'localhost'), 'tok');
      api.setConnection(conn);
      await settle(r.q);
      expect(r.t.status, WebTaskStatus.queued, reason: r.t.error);
      expect(s.partNumbers, [1, 2]);
      expect(s.objects, isEmpty);
    });


    /// パート1まで確定した所で消し、次の起動用に偽サーバーを戻す。
    Future<Uint8List> stalledThenKilled() async {
      final first = await sendUntilStalled(confirmed: 1);
      first.q.dispose();
      opened.remove(first.q);
      s.stallPart = null;
      return first.data;
    }

    for (final status in [502, 409]) {
      test('続きの完了が保存後に $status でも、中身が自分の物なら送信済みにする', () async {
        final data = await stalledThenKilled();
        s.storedThenFail = status;
        final again = openResumable();
        await again.restore();
        await settle(again);
        final t = again.tasks.single;
        expect(t.status, WebTaskStatus.done, reason: t.error);
        expect(t.key, 'downloads/clip.mp4');
        expect(s.objects.keys, ['downloads/clip.mp4']);
        expect(s.objects['downloads/clip.mp4'], data);
        expect(t.uploadId, isNull);
        expect(t.loaded, big);
        expect((await again.history.list()).single.key, 'downloads/clip.mp4');
      });
    }

    test('完了が 409 で大きさが同じでも中身が違えば、次の名前へ送る', () async {
      final data = await stalledThenKilled();
      final other = _bytes(big, 11);
      s.otherAtComplete = other;
      final again = openResumable();
      await again.restore();
      await settle(again);
      expect(again.tasks.single.key, 'downloads/clip (2).mp4');
      expect(s.objects['downloads/clip.mp4'], other);
      expect(s.objects['downloads/clip (2).mp4'], data);
    });

    test('409 の後の中身の照合が通信で失敗したら、名前を変えずに失敗にする', () async {
      final data = await stalledThenKilled();
      s.storedThenFail = 409;
      s.failStatus['downloads/clip.mp4'] = 503;
      final again = openResumable();
      await again.restore();
      await settle(again);
      final t = again.tasks.single;
      expect(t.status, WebTaskStatus.error);
      expect(s.objects.keys, ['downloads/clip.mp4']);
      expect((ledger.rows.single as Map)['pendingKey'], 'downloads/clip.mp4');

      s.failStatus.clear();
      again.retry(t.id);
      await settle(again);
      expect(t.status, WebTaskStatus.done, reason: t.error);
      expect(s.objects.keys, ['downloads/clip.mp4']);
      expect(s.objects['downloads/clip.mp4'], data);
    });

    test('uploadId を台帳に書けない時は、パートを送り始めない', () async {
      await stageBytes(9 * 1024 * 1024);
      ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
      ledger.failSessionWrites = true;
      final q = openResumable();
      await q.restore();
      await settle(q);
      expect(q.tasks.single.status, WebTaskStatus.error);
      expect(q.tasks.single.error, contains('転送状態を保存できません'));
      expect(s.partNumbers, isEmpty);
      expect(s.objects, isEmpty);
    });

    test('続きが一時的な 5xx で作り直す時は、古い multipart を閉じる', () async {
      final data = await stalledThenKilled();
      s.failPartOnce = 2;
      final again = openResumable();
      await again.restore();
      await settle(again);
      expect(again.tasks.single.status, WebTaskStatus.done,
          reason: again.tasks.single.error);
      expect(s.multipartCreates, 2);
      expect(s.multipartAborts, 1);
      expect(s.objects['downloads/clip.mp4'], data);
    });

    test('アプリの取り込みキューは、続きから送る口を持つ', () {
      // binding は HTTP を常に 400 を返す偽物へ差し替える。戻さないと後ろの試しが偽サーバーに届かない
      final overrides = HttpOverrides.current;
      addTearDown(() => HttpOverrides.global = overrides);
      TestWidgetsFlutterBinding.ensureInitialized();
      final app = AppState(api: api, bakedEndpoint: '', bakedToken: '');
      addTearDown(app.dispose);
      expect(app.webQueue.transferApi, isA<ApiClientTransferApi>());
    });

    test('何度呼んでも戻すのは1回だけ', () async {
      s.media['p.mp4'] = _bytes(10);
      ledger.value = jsonEncode([
        row(url: video('p.mp4').url, name: 'p.mp4', status: 'paused', fetched: false),
      ]);
      final q = open();
      await Future.wait([q.restore(), q.restore()]);
      await q.restore();
      expect(q.tasks, hasLength(1));
    });

    group('回線の条件（#27）', () {
      /// 24MB の取得済みの行を、パート 2 の返事が来ない所まで送る。
      Future<({WebTransferQueue q, WebTransferTask t, Uint8List data})>
          stallSending() async {
        final r = await sendUntilStalled(confirmed: 1);
        // 台帳の確定の後、次のパートが通信中になるまで待つ
        await Future<void>.delayed(const Duration(milliseconds: 100));
        r.q.setPolicy(_upOnly);
        return (q: r.q, t: r.q.tasks.single, data: r.data);
      }

      Future<void> finish(
          ({WebTransferQueue q, WebTransferTask t, Uint8List data}) r) async {
        await settle(r.q);
        expect(r.t.status, WebTaskStatus.done, reason: r.t.error);
        expect(s.partNumbers, [1, 2, 3]);
        expect(s.multipartCreates, 1);
        expect(s.multipartAborts, 0);
        expect(s.objects['downloads/clip.mp4'], r.data);
      }

      test('消えた一時ファイルの取り直しも、ダウンロードの Wi‑Fi 限定を守る', () async {
        s.media['gone.mp4'] = _bytes(4000);
        await stage.create(recursive: true);
        final file = File('${stage.path}/wold_1.mp4')
          ..writeAsBytesSync(_bytes(4000));
        ledger.value = jsonEncode([
          row(url: '${s.base}/m/gone.mp4', status: 'error', error: '前の失敗'),
        ]);
        final q = openResumable();
        q.setPolicy(_downOnly);
        q.setNetwork(_mobile);
        await q.restore();
        final t = q.tasks.single;
        file.deleteSync();
        q.retry(t.id);
        await settle(q);
        expect(t.status, WebTaskStatus.queued, reason: t.error);
        expect(q.waitOf(t.id), NetWait.wifi);
        expect(s.mediaRequests, isEmpty);

        q.setNetwork(_wifi);
        await settle(q);
        expect(t.status, WebTaskStatus.done, reason: t.error);
        expect(s.objects[t.key], _bytes(4000));
      });

      for (final (name, stop, want) in [
        ('一時停止', (WebTransferQueue q, String id) => q.pause(id), WebTaskStatus.paused),
        ('取り消し', (WebTransferQueue q, String id) => q.cancel(id), WebTaskStatus.cancelled),
      ]) {
        test('消えた一時ファイルを確かめる間の$nameは、回線待ちに戻さない', () async {
          s.media['gone.mp4'] = _bytes(4000);
          await stage.create(recursive: true);
          final file = File('${stage.path}/wold_1.mp4')
            ..writeAsBytesSync(_bytes(4000));
          ledger.value = jsonEncode([
            row(url: '${s.base}/m/gone.mp4', status: 'error', error: '前の失敗'),
          ]);
          final q = openResumable();
          q.setPolicy(_downOnly);
          q.setNetwork(_mobile);
          await q.restore();
          final t = q.tasks.single;
          file.deleteSync();
          q.retry(t.id);
          // retry は確かめの途中で戻るので、ここで止めると確かめの間の操作になる
          stop(q, t.id);
          await settle(q);
          expect(t.status, want, reason: t.error);

          q.setNetwork(_wifi);
          await settle(q);
          expect(t.status, want);
          expect(s.mediaRequests, isEmpty);
        });
      }

      test('取り込みの取得はダウンロード、送信はアップロードの設定で待つ', () async {
        s.media['clip.mp4'] = _bytes(5000);
        await stageBytes(5000);
        ledger.value = jsonEncode([
          row(url: video('old.mp4').url, name: 'old.mp4'),
        ]);
        final q = openResumable();
        q.setPolicy(_downOnly);
        q.setNetwork(_mobile);
        await q.restore();
        final t = q.enqueue('lib', [video('clip.mp4')]).single;
        await settle(q);
        final staged = q.tasks.firstWhere((e) => e.id == 'wold_1');
        expect(staged.status, WebTaskStatus.done, reason: staged.error);
        expect(t.status, WebTaskStatus.queued);
        expect(q.waitOf(t.id), NetWait.wifi);
        expect(q.waitingCount, 1);
        expect(s.mediaRequests, isEmpty);
        q.setNetwork(_wifi);
        await settle(q);
        expect(t.status, WebTaskStatus.done, reason: t.error);
      });

      test('取得できて送信できない時は、取り終えてから待つ', () async {
        s.media['clip.mp4'] = _bytes(5000);
        final q = openResumable();
        q.setPolicy(_upOnly);
        q.setNetwork(_mobile);
        final seen = <WebTaskStatus>{};
        q.addListener(() => seen.add(q.tasks.single.status));
        final t = q.enqueue('lib', [video('clip.mp4')]).single;
        await settle(q);
        // 送れない回線なのに「アップロード中」を挟まない
        expect(seen, isNot(contains(WebTaskStatus.uploading)));
        expect(t.status, WebTaskStatus.queued, reason: t.error);
        expect(t.staged, isNotNull);
        expect(s.objects, isEmpty);
        expect(s.thumbs, isEmpty);
        expect(q.waitOf(t.id), NetWait.wifi);
        expect((ledger.rows.single as Map)['fetched'], isTrue);
        q.setNetwork(_wifi);
        await settle(q);
        expect(t.status, WebTaskStatus.done, reason: t.error);
        expect(s.rangesSeen['clip.mp4'], hasLength(1));
      });

      test('取り終えた記録を書く間の取り消しは、送信待ちに化けない', () async {
        s.media['clip.mp4'] = _bytes(5000);
        final gated = GatedLedger((v) => v.contains('"fetched":true'));
        final q = WebTransferQueue(
          api: api,
          ledger: gated,
          persistentStageDir: () async => stage,
          history: WebHistoryStore(
              read: () async => historyJson, write: (v) async => historyJson = v),
        );
        opened.add(q);
        q.setPolicy(_upOnly);
        q.setNetwork(_mobile);
        final t = q.enqueue('lib', [video('clip.mp4')]).single;
        await gated.held.future;
        q.cancel(t.id);
        gated.release.complete();
        await settle(q);
        expect(t.status, WebTaskStatus.cancelled);
      });

      test('取得中にモバイル回線へ替わったら待機に戻り、続きから取る', () async {
        final data = _bytes(100 * 1024);
        s.media['slow.mp4'] = data;
        s.slow.add('slow.mp4');
        final q = openResumable();
        q.setPolicy(_downOnly);
        final t = q.enqueue('lib', [video('slow.mp4')]).single;
        await waitUntil(() => t.loaded >= 8192);
        q.setNetwork(_mobile);
        await settle(q);
        expect(t.status, WebTaskStatus.queued, reason: t.error);
        expect(t.error, isNull);
        final partial = File('${stage.path}/${t.id}.mp4').lengthSync();
        expect(partial, greaterThan(0));
        s.slow.clear();
        q.setNetwork(_wifi);
        await settle(q);
        expect(t.status, WebTaskStatus.done, reason: t.error);
        expect(s.rangesSeen['slow.mp4']!.last, 'bytes=$partial-');
        expect(s.objects[t.key], data);
      });

      test('送信中にモバイル回線へ替わったら待機に戻り、確定したパートから送る', () async {
        final r = await stallSending();
        r.q.setNetwork(_mobile);
        await settle(r.q);
        expect(r.t.status, WebTaskStatus.queued, reason: r.t.error);
        expect(r.t.uploadId, isNotNull);
        expect(r.t.parts, hasLength(1));
        expect(r.t.pendingKey, 'downloads/clip.mp4');
        expect(File('${stage.path}/wold_1.mp4').existsSync(), isTrue);
        s.stallPart = null;
        r.q.setNetwork(_wifi);
        await finish(r);
      });

      test('止まり切る前に Wi‑Fi が戻っても、1回だけ再開する', () async {
        final r = await stallSending();
        s.stallPart = null;
        r.q.setNetwork(_mobile);
        r.q.setNetwork(_wifi);
        await finish(r);
      });

      for (final netFirst in [true, false]) {
        final order = netFirst ? '回線で止めた直後' : '回線で止める直前';
        test('$orderの一時停止は、Wi‑Fi が戻っても止まったまま', () async {
          final r = await stallSending();
          if (netFirst) r.q.setNetwork(_mobile);
          r.q.pause(r.t.id);
          if (!netFirst) r.q.setNetwork(_mobile);
          s.stallPart = null;
          r.q.setNetwork(_wifi);
          await settle(r.q);
          expect(r.t.status, WebTaskStatus.paused);
          r.q.resume(r.t.id);
          await finish(r);
        });

        test('$orderの取り消しは、取り消しになる', () async {
          final r = await stallSending();
          if (netFirst) r.q.setNetwork(_mobile);
          r.q.cancel(r.t.id);
          if (!netFirst) r.q.setNetwork(_mobile);
          s.stallPart = null;
          r.q.setNetwork(_wifi);
          await settle(r.q);
          expect(r.t.status, WebTaskStatus.cancelled);
          await waitUntil(() => s.multipartAborts == 1);
          expect(s.objects, isEmpty);
        });
      }

      test('オフラインの知らせでは止めず、モバイル回線になった時点で止める', () async {
        final r = await stallSending();
        r.q.setNetwork(NetState.offline);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(r.t.status, WebTaskStatus.uploading);
        r.q.setNetwork(_mobile);
        await settle(r.q);
        expect(r.t.status, WebTaskStatus.queued, reason: r.t.error);
        s.stallPart = null;
        r.q.setNetwork(_wifi);
        await finish(r);
      });

      test('取得の取り直しを待つ間に合わなくなったら、次の取得を出さない', () async {
        final fetcher = DroppingFetcher();
        final q = WebTransferQueue(
          api: api,
          fetcher: fetcher,
          retryDelay: const Duration(milliseconds: 200),
          ledger: ledger,
          persistentStageDir: () async => stage,
          history: WebHistoryStore(
              read: () async => historyJson, write: (v) async => historyJson = v),
        );
        opened.add(q);
        q.setPolicy(_downOnly);
        final t = q.enqueue('lib', [video('clip.mp4')]).single;
        await waitUntil(() => fetcher.calls == 1);
        q.setNetwork(_mobile);
        await settle(q);
        expect(t.status, WebTaskStatus.queued, reason: t.error);
        expect(fetcher.calls, 1);
      });

      test('HLS の区間の取り直しを待つ間に合わなくなったら、次の取得を出さない', () async {
        s.text['v.m3u8'] =
            '#EXTM3U\n#EXTINF:1,\na.ts\n#EXTINF:1,\nb.ts\n#EXT-X-ENDLIST\n';
        s.media['a.ts'] = _bytes(100, 1);
        final fetcher = DroppingFetcher()..deadSegment = 'b.ts';
        final q = WebTransferQueue(
          api: api,
          fetcher: fetcher,
          retryDelay: const Duration(milliseconds: 200),
          ledger: ledger,
          persistentStageDir: () async => stage,
          history: WebHistoryStore(
              read: () async => historyJson, write: (v) async => historyJson = v),
        );
        opened.add(q);
        q.setPolicy(_downOnly);
        final t = q.enqueue('lib', [
          DetectedItem('${s.base}/m/v.m3u8', DetectedKind.hls, const {})
        ]).single;
        await waitUntil(() => fetcher.segmentCalls == 1);
        q.setNetwork(_mobile);
        await settle(q);
        expect(t.status, WebTaskStatus.queued, reason: t.error);
        expect(t.hlsSeg, 1);
        expect(fetcher.segmentCalls, 1);
      });

      test('送信の取り直しを待つ間に合わなくなったら、次のパートを出さない', () async {
        final r = await sendWithDrops(1, retryDelay: wait);
        await waitUntil(() => s.cuts == 1);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        r.q.setPolicy(_upOnly);
        r.q.setNetwork(_mobile);
        await settle(r.q);
        expect(r.t.status, WebTaskStatus.queued, reason: r.t.error);
        expect(s.partNumbers, [1, 2]);
        expect(s.cuts, 1);
        r.q.setNetwork(_wifi);
        await settle(r.q);
        expect(r.t.status, WebTaskStatus.done, reason: r.t.error);
        expect(s.partNumbers, [1, 2, 3]);
      });

      test('サムネを作る間にモバイル回線へ替わったら、サムネを送らず完了にする', () async {
        await stageBytes(5000);
        ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
        final made = Completer<void>();
        final release = Completer<Uint8List?>();
        final q = openResumable(makeThumb: (file, mime) {
          made.complete();
          return release.future;
        });
        q.setPolicy(_upOnly);
        await q.restore();
        await made.future;
        q.setNetwork(_mobile);
        release.complete(_bytes(3));
        await settle(q);
        expect(q.tasks.single.status, WebTaskStatus.done,
            reason: q.tasks.single.error);
        expect(s.thumbs, isEmpty);
        expect(s.objectPuts, 1);
      });

      test('完了の記録を書いている行は止めない', () async {
        await stageBytes(5000);
        ledger.value = jsonEncode([row(url: video('clip.mp4').url)]);
        final writing = Completer<void>();
        final release = Completer<void>();
        final q = openResumable(
            history: WebHistoryStore(
                read: () async => historyJson,
                write: (v) async {
                  writing.complete();
                  await release.future;
                  historyJson = v;
                }));
        q.setPolicy(_upOnly);
        await q.restore();
        await writing.future;
        q.setNetwork(_mobile);
        release.complete();
        await settle(q);
        expect(q.tasks.single.status, WebTaskStatus.done);
      });

      test('省データでもサービスを張っている間は裏でも続ける', () async {
        final r = await stallSending();
        r.q.setPolicy(const TransferNetPolicy());
        r.q.setNetwork(_saverServed);
        r.q.setForeground(false);
        expect(r.t.status, WebTaskStatus.uploading, reason: r.t.error);
        s.stallPart = null;
        r.q.setNetwork(_saver);
        await settle(r.q);
        expect(r.t.status, WebTaskStatus.queued, reason: r.t.error);
        r.q.setNetwork(_saverServed);
        await finish(r);
      });

      test('省データで裏に回ると止め、前面に戻ると再開する', () async {
        final r = await stallSending();
        r.q.setPolicy(const TransferNetPolicy());
        r.q.setNetwork(_saver);
        r.q.setForeground(false);
        await settle(r.q);
        expect(r.t.status, WebTaskStatus.queued, reason: r.t.error);
        expect(r.q.waitOf(r.t.id), NetWait.dataSaver);
        expect(r.q.waitingCount, 0);
        s.stallPart = null;
        r.q.setForeground(true);
        await finish(r);
      });
    });
  });
}
