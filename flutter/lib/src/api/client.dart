import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../diag/api_trace.dart';
import '../diag/error_label.dart';
import '../diag/trace.dart';
import 'models.dart';
import 'review_meta.dart';

/// 接続の確認結果。理由を画面に出し分けるための物
class ProbeOutcome {
  final bool success;
  final bool tokenRejected;
  final int? libraryCount;
  const ProbeOutcome._(this.success, this.tokenRejected, this.libraryCount);
  const ProbeOutcome.ok({int? libraryCount}) : this._(true, false, libraryCount);
  static const unreachable = ProbeOutcome._(false, false, null);
  static const badToken = ProbeOutcome._(false, true, null);
}

class Connection {
  final String endpoint;
  final String token;
  const Connection(this.endpoint, this.token);
}

/// 大きさの上限を超える応答を [ApiClient.fetchBytes] が切った時の例外。
/// 途中まで受けた分は捨てる。呼び出し側は普通の失敗として数えればよい
class TooLargeError implements Exception {
  final int limit;
  const TooLargeError(this.limit);
  @override
  String toString() => 'response exceeds $limit bytes';
}

/// worker API クライアント。KMP版 ApiClient.kt と同等のエンドポイント群。
class ApiClient {
  /// [dio] と [retryDelay] はテストで通信を差し替え・待ち時間を縮めるための口。
  ApiClient({Dio? dio, this.retryDelay = const Duration(milliseconds: 300), ApiTracePolicy? tracePolicy})
      : tracePolicy = tracePolicy ?? ApiTracePolicy(),
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              // 大きい動画をワーカー越しにPUTする経路があるので受け側は長めに取る
              receiveTimeout: const Duration(minutes: 5),
              sendTimeout: const Duration(minutes: 5),
            )) {
    _dio.interceptors.add(ApiTraceInterceptor(() => conn?.endpoint, this.tracePolicy));
  }

  final ApiTracePolicy tracePolicy;
  Connection? conn;

  final Dio _dio;
  final Duration retryDelay;

  /// 一覧系 GET の再試行回数（KMP 版 HttpRequestRetry と同じ 2 回）。
  static const _maxRetries = 2;

  void setConnection(Connection? c) => conn = c;

  // Options.headers への代入は丸ごと置き換わる。後から ..headers = で足すと Authorization が消えて
  // 401 になるので、追加のヘッダはここで一緒に渡す
  Options _auth([Map<String, dynamic>? extra]) {
    final c = conn;
    if (c == null) throw const ApiError(0, 'not configured');
    return Options(headers: {'Authorization': 'Bearer ${c.token}', ...?extra});
  }

  Never _toApiError(Object e) {
    if (e is ApiError) throw e;
    if (e is DioException) {
      final body = e.response?.data;
      final code = body is Map ? body['error'] : null;
      final o = e.requestOptions;
      throw ApiError(e.response?.statusCode ?? 0, e.message ?? 'network error',
          code: code is String ? code : null,
          request: '${o.method} ${o.uri.path}',
          kind: dioErrorKind(e));
    }
    // 応答を流しで読む途中の切断は Dio に包まれずに来る。種類が無いと呼び手が通信断と見分けられない
    throw ApiError(0, e.toString(),
        kind: isDisconnectError(e) ? DioExceptionType.connectionError.name : null);
  }

  String _lib(String id) => '/v1/${Uri.encodeComponent(id)}';

  /// 古い keep-alive 接続の切断や Worker のコールドスタート 5xx のような、やり直せば通る失敗か。
  /// 4xx は入力側の問題なので繰り返しても変わらず、待たせるだけになる。
  bool _isTransient(Object e) {
    if (e is! DioException) return false;
    return switch (e.type) {
      DioExceptionType.connectionError ||
      DioExceptionType.connectionTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.sendTimeout =>
        true,
      DioExceptionType.badResponse => (e.response?.statusCode ?? 0) >= 500,
      _ => false,
    };
  }

  // 再試行は本文を持たない GET の一覧系だけに閉じる。PUT のアップロードはストリーム本文を
  // 使い切っていて再送できず、POST は二重実行になり得るので、ここには載せない
  Future<T> _get<T>(String path, T Function(Response r) read,
      {Map<String, dynamic>? query}) async {
    // 再試行は同じ操作の続きなので、Worker 側で一連の試行として辿れるよう ID は変えない
    var trace = newTraceId();
    for (var attempt = 0;; attempt++) {
      try {
        final res = await _dio.get('${conn!.endpoint}$path',
            options: _auth({'x-r2g-trace-id': trace}), queryParameters: query);
        final effective = res.requestOptions.extra['r2gTrace'];
        if (effective is String) trace = effective;
        return read(res);
      } catch (e) {
        if (e is DioException) {
          final effective = e.response?.requestOptions.extra['r2gTrace'];
          // web の互換確認では最初の送信へ ID を載せられない。Worker が返した ID を
          // 次の再試行へ使い、失敗とやり直しを同じ記録へ寄せる
          if (effective is String) trace = effective;
        }
        if (attempt >= _maxRetries || !_isTransient(e)) throw _toApiError(e);
        await Future<void>.delayed(retryDelay);
      }
    }
  }

  Future<T> _post<T>(String path, Object? body, T Function(Response r) read,
      {String? trace}) async {
    try {
      final res = await _dio.post('${conn!.endpoint}$path',
          data: body,
          options: _auth({'x-r2g-trace-id': ?trace}));
      return read(res);
    } catch (e) {
      throw _toApiError(e);
    }
  }

  /// endpoint+token が有効かを保存せずに試す（接続設定画面の検証用）。
  Future<bool> probe(String endpoint, String token) async {
    try {
      final res = await _dio.get(
        '${endpoint.replaceAll(RegExp(r'/+$'), '')}/v1/libraries',
        options: Options(
          headers: {
            'Authorization': 'Bearer ${token.trim()}',
            'x-r2g-trace-id': newTraceId(),
          },
          extra: {'r2gTraceEndpoint': endpoint},
        ),
      );
      return res.statusCode != null && res.statusCode! < 400;
    } catch (_) {
      return false;
    }
  }

  /// probe と同じ確認だが、失敗の理由（届かない／トークンが違う）も返す。
  /// 接続先の変更画面で、保存の前に試して理由を出すのに使う。
  Future<ProbeOutcome> probeOutcome(String endpoint, String token) async {
    try {
      final res = await _dio.get(
        '${endpoint.replaceAll(RegExp(r'/+$'), '')}/v1/libraries',
        options: Options(
          headers: {
            'Authorization': 'Bearer ${token.trim()}',
            'x-r2g-trace-id': newTraceId(),
          },
          extra: {'r2gTraceEndpoint': endpoint},
        ),
      );
      final n = ((res.data is Map ? res.data['libraries'] : null) as List?)
          ?.length;
      return res.statusCode != null && res.statusCode! < 400
          ? ProbeOutcome.ok(libraryCount: n)
          : ProbeOutcome.unreachable;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      return code == 401 || code == 403
          ? ProbeOutcome.badToken
          : ProbeOutcome.unreachable;
    } catch (_) {
      return ProbeOutcome.unreachable;
    }
  }

  Future<List<Library>> libraries() => _get('/v1/libraries',
      (r) => ((r.data['libraries'] as List?) ?? const [])
          .map((e) => Library.fromJson(e as Map<String, dynamic>))
          .toList());

  Future<FolderPage> folder(String libId,
      {String prefix = '',
      String? cursor,
      bool recursive = false,
      String? sort,
      String? type,
      bool fresh = false}) {
    return _get('${_lib(libId)}/folders', (r) {
      final items = ((r.data['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
          .toList();
      return FolderPage(
        items: items,
        cursor: r.data['cursor'] as String?,
        prefix: (r.data['prefix'] as String?) ?? prefix,
        folders: ((r.data['folders'] as List?) ?? const []).cast<String>(),
        sort: r.data['sort'] as String?,
        total: (r.data['total'] as num?)?.toInt(),
      );
    }, query: {
      'prefix': prefix,
      if (recursive) 'recursive': '1',
      // 名前順だとゴミ箱等の先頭キーに新規アップが埋もれて出てこない（新着順に揃える）
      'order': 'recent',
      // 並び順は Worker に渡して全体に対して並べさせる。古い Worker は無視して新着順で返す
      'sort': ?sort,
      // 種別の絞り込み（写真/動画）も Worker 側で全件に効かせる。古い Worker は無視するので、
      // その時は端末側で混ざった行を除く（app_state の MediaKind.matches）
      'type': ?type,
      'cursor': ?cursor,
      // 利用者が引っ張って取り直した時だけ、Worker の索引ではなくバケットを数え直させる
      if (fresh) 'fresh': '1',
    });
  }

  Future<List<Album>> albums(String libId) =>
      _get('${_lib(libId)}/albums', (r) {
        return ((r.data['albums'] as List?) ?? const [])
            .map((e) => Album.fromJson(e as Map<String, dynamic>))
            .toList();
      });

  // アルバム編集とフォルダ作成（KMP 版 ApiClient.kt の albumCreate〜mkdir）。
  // テストの差し替え口を一つにするため、どれも sendJson を通す
  String _albumPath(String lib, String albumId) =>
      '${_lib(lib)}/albums/${Uri.encodeComponent(albumId)}';

  /// 作成したアルバムの id を返す。空の名前は worker が 400、読み取り専用ライブラリは 403 で弾く。
  Future<String> albumCreate(String lib, String title) async {
    final data =
        await sendJson('POST', '${_lib(lib)}/albums', body: {'title': title});
    final id = data is Map ? data['id'] : null;
    if (id is! String || id.isEmpty) {
      throw const ApiError(0, 'アルバムの作成結果を読めませんでした');
    }
    return id;
  }

  Future<void> albumRename(String lib, String albumId, String title) =>
      sendJson('PATCH', _albumPath(lib, albumId), body: {'title': title});

  Future<void> albumDelete(String lib, String albumId) =>
      sendJson('DELETE', _albumPath(lib, albumId));

  /// worker は1回500件まで、同じ項目は重ねず数えない。呼び出し側で [albumAddChunk] ごとに分ける。
  Future<void> albumAdd(String lib, String albumId, List<String> keys) =>
      sendJson('POST', '${_albumPath(lib, albumId)}/items',
          body: {'keys': keys});

  Future<void> albumRemove(String lib, String albumId, List<String> keys) =>
      sendJson('POST', '${_albumPath(lib, albumId)}/items/remove',
          body: {'keys': keys});

  /// 並び順の書き戻し。worker は今の中身と完全に同じ集合でないと 409 を返すので、
  /// 読み込み済みの一部ではなく [albumAll] で取った全件を渡す。
  Future<void> albumOrder(String lib, String albumId, List<MediaItem> items) =>
      sendJson('POST', '${_albumPath(lib, albumId)}/order', body: {
        'items': [
          for (final it in items) {'key': it.key, 'lib': it.lib ?? lib},
        ],
      });

  /// アルバムの中身を最後のページまで取る。並び替えは全件が要るため。
  Future<List<MediaItem>> albumAll(String lib, String albumId) async {
    final out = <MediaItem>[];
    String? cursor;
    do {
      final p = await album(lib, albumId, cursor: cursor, limit: 200);
      out.addAll(p.items);
      cursor = p.cursor;
    } while (cursor != null);
    return out;
  }

  /// 空のフォルダを作る（worker が `<prefix>/.keep` を置く）。
  Future<void> mkdir(String lib, String prefix) =>
      sendJson('POST', '${_lib(lib)}/ops/mkdir', body: {'prefix': prefix});

  Future<AlbumPage> album(String libId, String albumId,
      {String? cursor, int limit = 60}) {
    return _get('${_lib(libId)}/albums/${Uri.encodeComponent(albumId)}', (r) {
      final items = ((r.data['items'] as List?) ?? const [])
          .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
          .toList();
      return AlbumPage(
        items: items,
        cursor: r.data['cursor'] as String?,
        title: (r.data['title'] as String?) ?? '',
        count: (r.data['count'] as num?)?.toInt() ?? 0,
        readOnly: (r.data['readOnly'] as bool?) ?? true,
      );
    }, query: {
      'limit': limit,
      'cursor': ?cursor,
    });
  }

  /// 写真・動画の表示名を保存する。[title] が null なら名前を外す（key は変わらない）。
  /// 返すのは Worker が保存した名前（空白を畳んだ形）。外した時は null。
  Future<String?> setTitle(String libId, String key, String? title) async {
    final res = await sendJson('PUT', '${_lib(libId)}/title',
        body: {'key': key, 'title': title});
    if (title == null) return null;
    final saved = res is Map ? res['title'] : null;
    return saved is String && saved.trim().isNotEmpty ? saved.trim() : title;
  }

  /// DeepSeek の名前の案を1つ受け取る。保存はしない。
  /// [consent] が true の時だけ Worker は画像を送る（利用者の許可を取った後にだけ呼ぶ）。
  Future<String> suggestTitle(String libId, String key,
      {required bool consent}) async {
    final res = await sendJson('POST', '${_lib(libId)}/title/suggest',
        body: {'key': key, 'consent': consent});
    final t = res is Map ? res['title'] : null;
    if (t is! String || t.trim().isEmpty) {
      throw const ApiError(502, '名前の案が返りませんでした', code: 'ai_empty');
    }
    return t.trim();
  }

  Future<String> trash(String libId, String key) async {
    final res = await _post('${_lib(libId)}/ops/trash', {'key': key},
        (r) => r.data as Map<String, dynamic>);
    return (res['trashKey'] as String?) ?? '';
  }

  Future<String> restore(String libId, String trashKey) async {
    final res = await _post('${_lib(libId)}/ops/restore', {'trashKey': trashKey},
        (r) => r.data as Map<String, dynamic>);
    return (res['key'] as String?) ?? '';
  }

  // ---- 重複の確認（#100 / #101）----

  /// Worker 側のハッシュ計算を1回分進める。pending が 0 になるまで呼び直す。
  /// 古い Worker は 404 を返す（重複の確認に未対応）。
  Future<DuplicateScan> duplicateScan(String libId) =>
      _post('${_lib(libId)}/duplicates/scan', const <String, Object>{}, (r) {
        final d = r.data;
        int n(String k) => d is Map ? (d[k] as num?)?.toInt() ?? 0 : 0;
        return DuplicateScan(
            pending: n('pending'), hashed: n('hashed'), skipped: n('skipped'));
      });

  /// 中身が同じ項目の組を、空けられる容量の大きい順に読む。ハッシュ計算はしない。
  Future<DuplicatePage> duplicates(String libId,
      {String? cursor, int limit = 50}) {
    return _get('${_lib(libId)}/duplicates', (r) {
      final d = r.data;
      int n(String k) => d is Map ? (d[k] as num?)?.toInt() ?? 0 : 0;
      return DuplicatePage(
        groups: ((d is Map ? d['groups'] as List? : null) ?? const [])
            .map((e) => DuplicateGroup.fromJson(e as Map<String, dynamic>))
            .toList(),
        cursor: d is Map ? d['cursor'] as String? : null,
        total: n('total'),
        reclaimable: n('reclaimable'),
        pending: n('pending'),
        skipped: n('skipped'),
      );
    }, query: {
      'limit': limit,
      'cursor': ?cursor,
    });
  }

  /// 重複の片方をゴミ箱へ。[keep] は残す方で、Worker が消す方のアルバム所属を移す。
  /// 残す方が消えていれば 409 keeper_missing、同じ中身と記録されていなければ 409 not_duplicate。
  Future<String> trashDuplicate(String libId, String key,
      {required String keep}) async {
    final res = await _post('${_lib(libId)}/ops/trash',
        {'key': key, 'duplicateOf': keep}, (r) => r.data);
    final tk = res is Map ? res['trashKey'] : null;
    return tk is String ? tk : '';
  }

  // ---- 見た目の照合（重複・似ている写真）----
  // 古い Worker はどれも 404 を返す。呼び出し側は ApiError(status: 404) を見て従来の重複画面に戻す

  /// 照合の進み具合。照合前の同意（通信量の見積もり）に使う
  Future<SimilarStatus> similarStatus(String libId) =>
      _get('${_lib(libId)}/similar/status',
          (r) => SimilarStatus.fromJson(_obj(r.data)));

  /// [shard]（0〜31）のうち、まだ署名の無い画像を [after] の続きから読む
  Future<SimilarTodoPage> similarTodo(String libId, int shard,
          {String? after, int? limit}) =>
      _get('${_lib(libId)}/similar/todo',
          (r) => SimilarTodoPage.fromJson(_obj(r.data), lib: libId),
          query: {
            'shard': shard,
            'after': ?after,
            'limit': ?limit,
          });

  /// 署名をまとめて送る（Worker は1回 200 件まで）。方式が古ければ 409 alg_mismatch
  Future<SignaturePostResult> postSignatures(
          String libId, List<SignatureUpload> items,
          {String alg = similarAlg}) =>
      _post('${_lib(libId)}/similar/signatures', {
        'alg': alg,
        'items': [for (final i in items) i.toJson()],
      }, (r) => SignaturePostResult.fromJson(_obj(r.data)));

  /// [tab] は "dup"（重複）か "similar"（似ている）。[cursor] は前のページが返した物
  Future<SimilarPage> similarGroups(String libId, String tab,
          {String? cursor, int? limit}) =>
      _get('${_lib(libId)}/similar', (r) => SimilarPage.fromJson(_obj(r.data)),
          query: {
            'tab': tab,
            'cursor': ?cursor,
            'limit': ?limit,
          });

  /// オリジナルを [keep] に選び直した時、[keys]（60 件まで）を Worker に付け直させる
  Future<Map<String, SimilarLabel>> similarRelabel(
          String libId, String keep, List<String> keys) =>
      _post('${_lib(libId)}/similar/relabel', {'keep': keep, 'keys': keys},
          (r) {
        final labels = _obj(_obj(r.data)['labels']);
        return {
          for (final e in labels.entries)
            if (e.key is String)
              e.key as String: SimilarLabel.fromJson(_obj(e.value)),
        };
      });

  /// まとめてゴミ箱へ（1回 40 件まで）。Worker は端末の組分けを信じず1件ずつ確かめ直すので、
  /// 失敗は要求全体ではなく項目ごとに results で返る
  Future<List<SimilarTrashItemResult>> similarTrash(
          String libId, List<({String key, String keep})> items) =>
      _post('${_lib(libId)}/similar/trash', {
        'items': [
          for (final i in items) {'key': i.key, 'keep': i.keep},
        ],
      }, (r) => ((_obj(r.data)['results'] as List?) ?? const [])
          .map((e) => SimilarTrashItemResult.fromJson(_obj(e)))
          .toList());

  /// 直後の「元に戻す」専用の一括取り消し（1回 40 件まで）。アルバムも削除前の形に戻る
  Future<List<SimilarUndoItemResult>> similarUndo(
          String libId, List<String> trashKeys) =>
      _post('${_lib(libId)}/similar/undo', {'trashKeys': trashKeys},
          (r) => ((_obj(r.data)['results'] as List?) ?? const [])
              .map((e) => SimilarUndoItemResult.fromJson(_obj(e)))
              .toList());

  // 応答の形が崩れていても型エラーで落とさず、空として各モデルの既定値に寄せる
  static Map _obj(Object? v) => v is Map ? v : const {};

  /// アップロード前の照合。results[i] が items[i] に答える（1回 1000 件まで）。
  /// sha256 を付けない項目はサイズの一致数だけを返す。
  Future<ObjectCheck> checkObjects(
      String libId, List<({int size, String? sha256})> items) {
    return _post('${_lib(libId)}/objects/check', {
      'items': [
        for (final i in items) {'size': i.size, 'sha256': ?i.sha256},
      ],
    }, (r) {
      final d = r.data;
      final results = ((d is Map ? d['results'] as List? : null) ?? const [])
          .map((e) {
        final m = e as Map<String, dynamic>;
        return ObjectCheckResult(
          sizeMatches: (m['sizeMatches'] as num?)?.toInt() ?? 0,
          matches: ((m['matches'] as List?) ?? const [])
              .map((x) => MediaItem.fromJson(x as Map<String, dynamic>))
              .toList(),
        );
      }).toList();
      return ObjectCheck(
        results: results,
        pending: d is Map ? (d['pending'] as num?)?.toInt() ?? 0 : 0,
      );
    });
  }

  /// そのキーのファイルが今あれば返す。無ければ null。
  /// 専用の口は無いので、キーそのものを接頭辞にした一覧から同じキーを探す
  /// （ゴミ箱へ移したものは別の接頭辞へ動くので、ここでは見つからない）。
  Future<MediaItem?> objectAt(String libId, String key) async {
    String? cursor;
    do {
      final page = await folder(libId, prefix: key, cursor: cursor);
      for (final it in page.items) {
        if (it.key == key) return it;
      }
      cursor = page.cursor;
    } while (cursor != null);
    return null;
  }

  /// レビュー（AI講評）が無いライブラリ・項目では null が返る。
  Future<ReviewMeta?> meta(String libId, String key) =>
      _get('${_lib(libId)}/meta', (r) {
        final m = r.data['meta'];
        return m is Map<String, dynamic> ? ReviewMeta.fromJson(m) : null;
      }, query: {'key': key});

  /// 署名URLの中身をファイルへ直接落とす。大きい動画をメモリに載せないため。
  Future<void> downloadToFile(String url, String path) async {
    try {
      await _dio.download(url, path);
    } catch (e) {
      throw _toApiError(e);
    }
  }

  /// 同名・同サイズだけでは送信済みと決められない。復旧時だけ中身を照合する。
  /// 大きい動画でも、原本と応答をストリームで読み、メモリには全体を載せない。
  Future<bool> fileMatches(String url, File file, {CancelToken? cancelToken}) async {
    try {
      final size = await file.length();
      final expected = await sha256.bind(file.openRead()).first;
      final res = await _dio.get<ResponseBody>(url,
          options: Options(responseType: ResponseType.stream),
          cancelToken: cancelToken);
      final body = res.data;
      if (body == null) throw const ApiError(502, '保存済みファイルを確認できません');
      var received = 0;
      final actual = await sha256.bind(body.stream.map((chunk) {
        received += chunk.length;
        return chunk;
      })).first;
      if (received != size) {
        throw const ApiError(502, '保存済みファイルを最後まで確認できません');
      }
      return actual == expected;
    } catch (e) {
      throw _toApiError(e);
    }
  }

  void _verifyStoredObject(Object? data, String key, int size) {
    if (data is! Map || data['key'] != key || data['size'] != size) {
      throw const ApiError(502, 'アップロード結果を確認できません。再試行してください',
          code: unverifiedUpload);
    }
  }

  Future<TrashPage> trashList(String libId, {String? cursor}) {
    return _get('${_lib(libId)}/trash', (r) {
      final items = ((r.data['items'] as List?) ?? const [])
          .map((e) => TrashItem.fromJson(e as Map<String, dynamic>))
          .toList();
      return TrashPage(items, r.data['cursor'] as String?,
          retentionDays: (r.data['retentionDays'] as num?)?.toInt());
    }, query: {
      'cursor': ?cursor,
    });
  }

  /// オブジェクト全体を一括PUT。409 は既存キー。
  Future<void> putObject(
    String libId,
    String key,
    Uint8List bytes,
    String contentType, {
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
    bool verifyStorage = false,
    String? sha256,
  }) async {
    try {
      final res = await _dio.put(
        '${conn!.endpoint}${_lib(libId)}/objects?key=${Uri.encodeQueryComponent(key)}',
        data: Stream.fromIterable([bytes]),
        options: _auth({
          'Content-Type':
              contentType.isEmpty ? 'application/octet-stream' : contentType,
          'Content-Length': bytes.length,
          // 重複確認で計算済みの値だけ添える。R2 が照合し、Worker が重複の記録に使う
          'x-content-sha256': ?sha256,
        }),
        onSendProgress: onProgress,
        cancelToken: cancelToken,
      );
      if (verifyStorage) _verifyStoredObject(res.data, key, bytes.length);
    } catch (e) {
      throw _toApiError(e);
    }
  }

  /// サムネを PUT する。画像は JPEG、動画は WEBP で作るので、表記は中身から決める。
  Future<void> putThumb(String libId, String key, Uint8List bytes) async {
    final type = thumbContentType(bytes);
    // 形式を変えて出し直す再試行も同じ操作なので、Worker 側では同じ ID で辿る
    var trace = newTraceId();
    void adopt(String? effective) {
      if (effective != null) trace = effective;
    }

    try {
      await _putThumb(libId, key, bytes, type,
          trace: trace, onEffectiveTrace: adopt);
    } on ApiError catch (e) {
      // webp しか受けん前の worker がまだ動いとる間は、これまでどおり webp の札で送る。
      // 今の worker は札より中身で形式を記録するので、どちらに当たっても保存は正しくなる
      if (e.status != 415 || type != 'image/jpeg') rethrow;
      await _putThumb(libId, key, bytes, 'image/webp',
          trace: trace, onEffectiveTrace: adopt);
    }
  }

  Future<void> _putThumb(
      String libId, String key, Uint8List bytes, String contentType,
      {String? trace, void Function(String?)? onEffectiveTrace}) async {
    void adopt(RequestOptions options) {
      final effective = options.extra['r2gTrace'];
      onEffectiveTrace?.call(effective is String ? effective : null);
    }

    try {
      final res = await _dio.put(
        '${conn!.endpoint}${_lib(libId)}/thumb?key=${Uri.encodeQueryComponent(key)}',
        data: Stream.fromIterable([bytes]),
        options: _auth({
          'Content-Type': contentType,
          'Content-Length': bytes.length,
          'x-r2g-trace-id': ?trace,
        }),
      );
      adopt(res.requestOptions);
    } catch (e) {
      // web の互換確認では最初の送信へ ID を載せられない。形式を変えて出し直す
      // 再試行では、Worker が返した ID を同じ操作の ID として使う
      if (e is DioException && e.response != null) adopt(e.response!.requestOptions);
      throw _toApiError(e);
    }
  }

  /// [maxBytes] を超える応答は、応答ヘッダか受けた量で分かった時点で切って [TooLargeError]。
  /// 上限の無い呼び出しは今までどおり一括で読む。一覧の補完が巨大な原本を丸ごと
  /// メモリへ読んで落ちるのを防ぐため、サムネ補完の経路にだけ上限を付ける（#1 作業2）
  Future<Uint8List> fetchBytes(String url, {int? maxBytes}) async {
    if (maxBytes == null) {
      try {
        final res = await _dio.get<Uint8List>(url,
            options: Options(responseType: ResponseType.bytes));
        return res.data ?? Uint8List(0);
      } catch (e) {
        throw _toApiError(e);
      }
    }
    final cancel = CancelToken();
    try {
      final res = await _dio.get<ResponseBody>(url,
          options: Options(responseType: ResponseType.stream),
          cancelToken: cancel);
      final body = res.data;
      if (body == null) return Uint8List(0);
      // 分かる時は読む前に弾く。content-length の無い応答は受けながら数える
      if (body.contentLength > maxBytes) {
        cancel.cancel();
        throw TooLargeError(maxBytes);
      }
      final builder = BytesBuilder(copy: false);
      var received = 0;
      var tooLarge = false;
      await for (final chunk in body.stream) {
        received += chunk.length;
        if (received > maxBytes) {
          tooLarge = true;
          cancel.cancel();
          break;
        }
        builder.add(chunk);
      }
      if (tooLarge) throw TooLargeError(maxBytes);
      return builder.takeBytes();
    } on TooLargeError {
      rethrow;
    } catch (e) {
      throw _toApiError(e);
    }
  }

  /// 署名 URL の物の etag だけを HEAD で聞く（本文は取らない）。etag が無ければ null。
  /// 置き場に残ったサムネが今の物と同じ版かを、署名を作る前に確かめるのに使う
  Future<String?> headEtag(String url) async {
    try {
      final res = await _dio.head<void>(url);
      return res.headers.value('etag');
    } catch (e) {
      throw _toApiError(e);
    }
  }

  /// 任意メソッドで JSON を送る。アルバム編集など機能ごとのファイルから、認証とエラー変換を揃えて使うため。
  Future<dynamic> sendJson(String method, String path,
      {Object? body, Map<String, dynamic>? query}) async {
    try {
      final res = await _dio.request('${conn?.endpoint}$path',
          data: body,
          queryParameters: query,
          options: _auth().copyWith(method: method));
      return res.data;
    } catch (e) {
      throw _toApiError(e);
    }
  }

  // ---- multipart (大きいファイル用) ----

  Future<({String uploadId, String? trace})> _multipartCreate(
      String libId, String key, String contentType,
      {String? trace}) {
    return _post('${_lib(libId)}/objects/multipart',
        {'key': key, 'contentType': contentType}, (r) {
      final effective = r.requestOptions.extra['r2gTrace'];
      return (
        uploadId: (r.data['uploadId'] as String?) ?? '',
        trace: effective is String ? effective : null,
      );
    }, trace: trace);
  }

  Future<void> _multipartComplete(String libId, String key, String uploadId,
      List<Map<String, dynamic>> parts, {int? expectedSize, String? trace}) {
    return _post('${_lib(libId)}/objects/multipart/complete',
        {'key': key, 'uploadId': uploadId, 'parts': parts}, (r) {
      if (expectedSize != null) _verifyStoredObject(r.data, key, expectedSize);
    }, trace: trace);
  }

  /// 続きから送る呼び手向けの完了。保存された大きさが [size] と違えば [unverifiedUpload]。
  Future<void> completeMultipartVerified(String libId, String key,
          String uploadId, List<Map<String, dynamic>> parts, int size,
          {String? trace}) =>
      _multipartComplete(libId, key, uploadId, parts,
          expectedSize: size, trace: trace);

  /// 大きいファイルは multipart で分割アップ（R2 の最小パート 5MB に合わせる）。
  Future<void> putLargeObject(
    String libId,
    String key,
    Uint8List bytes,
    String contentType, {
    void Function(int sent, int total)? onProgress,
  }) {
    return _putMultipart(
      libId,
      key,
      contentType,
      bytes.length,
      (offset, len) async => Uint8List.sublistView(bytes, offset, offset + len),
      onProgress,
      null,
    );
  }

  /// 端末のファイルをそのまま送る。ネットから取り込んだ大きい動画をメモリに載せんよう、
  /// 小さいものだけ一括PUTし、それ以外は1パートぶんずつ読んで multipart に流す。
  Future<void> putFile(
    String libId,
    String key,
    File file,
    String contentType, {
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final size = await file.length();
    if (size <= multipartThreshold) {
      await putObject(libId, key, await file.readAsBytes(), contentType,
          onProgress: onProgress, cancelToken: cancelToken, verifyStorage: true);
      return;
    }
    final raf = await file.open();
    try {
      await _putMultipart(libId, key, contentType, size, (offset, len) async {
        await raf.setPosition(offset);
        // read は要求より短く返ることがある。足りんまま送ると壊れた動画になる
        final buf = Uint8List(len);
        var got = 0;
        while (got < len) {
          final n = await raf.readInto(buf, got, len);
          if (n <= 0) throw const ApiError(0, 'file ended unexpectedly');
          got += n;
        }
        return buf;
      }, onProgress, cancelToken, verifyStorage: true);
    } finally {
      await raf.close();
    }
  }

  /// これを超えるものは multipart に切り替える境目。
  static const multipartThreshold = 8 * 1024 * 1024;

  Future<void> _putMultipart(
    String libId,
    String key,
    String contentType,
    int total,
    Future<Uint8List> Function(int offset, int len) readChunk,
    void Function(int sent, int total)? onProgress,
    CancelToken? cancelToken, {
    bool verifyStorage = false,
  }) async {
    const partSize = 8 * 1024 * 1024;
    var operationTrace = newTraceId();
    final created =
        await _multipartCreate(libId, key, contentType, trace: operationTrace);
    final uploadId = created.uploadId;
    // web の互換確認では create へ ID を載せられない。Worker が返した ID を
    // part・complete・abort へ使い、1回のアップロードを同じ記録に寄せる
    operationTrace = created.trace ?? operationTrace;
    final parts = <Map<String, dynamic>>[];
    var sent = 0;
    try {
      for (var i = 0; i < total; i += partSize) {
        final end = (i + partSize > total) ? total : i + partSize;
        final chunk = await readChunk(i, end - i);
        final partNo = parts.length + 1;
        // worker の part 受け口は PUT（POST だと届かない）
        try {
          final res = await _dio.put(
            '${conn!.endpoint}${_lib(libId)}/objects/multipart/part'
            '?key=${Uri.encodeQueryComponent(key)}&uploadId=$uploadId&part=$partNo',
            data: Stream.fromIterable([chunk]),
            options: _auth({
              'Content-Type': 'application/octet-stream',
              'Content-Length': chunk.length,
              'x-r2g-trace-id': operationTrace,
            }),
            cancelToken: cancelToken,
          );
          parts.add({
            'partNumber': res.data['partNumber'] ?? partNo,
            'etag': res.data['etag'],
          });
        } catch (e) {
          throw _toApiError(e);
        }
        sent += chunk.length;
        onProgress?.call(sent, total);
      }
      await _multipartComplete(libId, key, uploadId, parts,
          expectedSize: verifyStorage ? total : null, trace: operationTrace);
    } catch (_) {
      try {
        await _post('${_lib(libId)}/objects/multipart/abort',
            {'key': key, 'uploadId': uploadId}, (r) => r.data,
            trace: operationTrace);
      } catch (abortError) {
        // 呼び出し側に返すのは元の失敗。abort の失敗は残骸が残ったことだけ記録する
        debugPrint('multipart abort failed: ${errorLabel(abortError)}');
      }
      rethrow;
    }
  }
}

/// 完了の応答が手元の物と合わなかった時の [ApiError.code]。
const unverifiedUpload = 'unverified_upload';

/// 1回の albumAdd に載せるキー数。KMP 版と同じく大きな選択でもリクエストを太らせない。
const albumAddChunk = 200;

/// 仮想アルバム「その他」。中身を書き換えられないので追加先の候補から外す。
const otherAlbumId = '__other__';

/// サムネの先頭バイトから Content-Type を決める。JPEG・WEBP 以外は worker が 415 で弾く
String thumbContentType(Uint8List b) {
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
    return 'image/jpeg';
  }
  bool tag(int at, String s) =>
      String.fromCharCodes(b.sublist(at, at + 4)) == s;
  if (b.length >= 12 && tag(0, 'RIFF') && tag(8, 'WEBP')) return 'image/webp';
  return 'application/octet-stream';
}
