import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../api/models.dart';
import '../diag/error_details.dart';
import '../state/pairing.dart';
import '../store/kv.dart';
import '../store/private_storage.dart';
import '../transfer/multipart_sender.dart';
import '../transfer/net_policy.dart';
import '../transfer/net_state.dart';
import '../transfer/transfer_api.dart';
import '../transfer/transfer_queue.dart' show LedgerStore;
import 'detected.dart';
import 'hls.dart';
import 'media_name.dart';
import 'url_policy.dart';
import 'web_fetcher.dart';
import 'web_history.dart';

enum WebTaskStatus { queued, fetching, uploading, done, error, cancelled, paused }

/// 取り込み1件。ネットから端末へ取る→端末から R2 へ上げる、の2段を1つの行で見せる。
class WebTransferTask {
  WebTransferTask({
    required this.id,
    required this.lib,
    required this.url,
    required this.headers,
    required this.hls,
    required this.name,
    required this.mime,
  });

  final String id;
  final String lib;
  final String url;
  final Map<String, String> headers;
  final bool hls;
  final String name;
  final String mime;

  WebTaskStatus status = WebTaskStatus.queued;
  int loaded = 0;
  int size = 0;
  int hlsSeg = 0;
  int hlsTotal = 0;

  /// 端末に落とし終えたファイルに実際に追記したバイト数。再試行時に
  /// ファイルの実サイズと食い違えば、セグメント境界を推測せず最初から取り直す。
  int hlsBytes = 0;
  String? hlsVariant;
  String? error;

  /// R2 に確定したキー。
  String? key;

  /// この行を積んだ時の接続。別の送り先へは送らないために覚えておく（#149）
  String? connEndpoint;
  String? connToken;

  /// 今送っている（または最後に送りかけた）キーと、その何番目の名前か。
  /// 送り終えた直後に落とされても、次の起動でこのキーを確かめて二重に上げない。
  String? pendingKey;
  int keyAttempt = 0;
  File? staged;
  CancelToken? cancel;

  /// 送りかけの multipart と確定済みパート。落とされても続きから送るために台帳に残す。
  /// 送り先のキーは [pendingKey]。
  String? uploadId;
  List<UploadPart> parts = [];

  bool get active =>
      status == WebTaskStatus.queued ||
      status == WebTaskStatus.fetching ||
      status == WebTaskStatus.uploading;

  bool get finished => !active && status != WebTaskStatus.paused;

  /// 台帳に残す中身。アプリが消えても、次の起動で続きから取る／送るのに要るものだけ。
  Map<String, dynamic> toLedger() => {
        'id': id,
        'lib': lib,
        'url': url,
        'headers': headers,
        'hls': hls,
        'name': name,
        'mime': mime,
        'status': status.name,
        if (error != null) 'error': error,
        'size': size,
        'hlsSeg': hlsSeg,
        'hlsBytes': hlsBytes,
        'hlsTotal': hlsTotal,
        if (hlsVariant != null) 'hlsVariant': hlsVariant,
        if (pendingKey != null) 'pendingKey': pendingKey,
        'keyAttempt': keyAttempt,
        if (uploadId != null) 'uploadId': uploadId,
        if (parts.isNotEmpty) 'parts': [for (final p in parts) p.toJson()],
        // 端末に取り終えたか。取り終えていれば次は送るだけで済む
        'fetched': staged != null,
        if (connEndpoint != null) 'connEndpoint': connEndpoint,
        if (connToken != null) 'connToken': connToken,
      };

  /// 一時停止を頼まれた。止まった時に取り消しと区別し、落とした分を残すため。
  bool pauseRequested = false;

  /// 回線が合わなくなって止めた。利用者の取り消し・一時停止と区別し、順番待ちに戻すため。
  bool netStopRequested = false;

  /// 一覧に出す進捗。HLS は総バイト数が分からんのでセグメント数で数える。
  int get percent {
    if (hls && status == WebTaskStatus.fetching && hlsTotal > 0) {
      return (hlsSeg * 100 ~/ hlsTotal).clamp(0, 100);
    }
    if (size <= 0) return 0;
    return (loaded * 100 ~/ size).clamp(0, 100);
  }
}

/// ネット取り込みの台帳の置き場（アップロードの台帳とは別のキー）。
class KvWebLedgerStore implements LedgerStore {
  const KvWebLedgerStore();
  static const key = 'r2g.webQueue';
  @override
  Future<String?> read() => Kv.get(key);
  @override
  Future<void> write(String json) => Kv.set(key, json);
}

/// 検出したメディアを R2 に置く時の名前と MIME。HLS は取った中身が ts なのでそう名付ける。
({String name, String mime}) webUploadTarget(DetectedItem it) {
  final isHls = it.kind == DetectedKind.hls;
  final mime = isHls ? 'video/mp2t' : mimeForName(it.displayName);
  final base = isHls
      ? '${it.displayName.replaceFirst(RegExp(r'\.m3u8$', caseSensitive: false), '')}.ts'
      : it.displayName;
  return (name: normalizeUploadName(base, mime), mime: mime);
}

/// ギャラリーの一覧に出る形式か。音声などは保存できても一覧に出ず、見えないゴミになる。
bool isWebSavable(DetectedItem it) => hasListedExtension(webUploadTarget(it).name);

typedef ThumbMaker = Future<Uint8List?> Function(File file, String mime);

/// ブラウザで見つけたメディアを「端末に取る→R2 に上げる」キュー。
/// KMP 版 TransferQueue の web/hls 経路に対応する。大きい動画でメモリが膨らまんよう、
/// 取得は端末の一時ファイルへ追記し、アップロードも1パートずつ読んで流す。
class WebTransferQueue extends ChangeNotifier {
  WebTransferQueue({
    required this.api,
    WebFetcher? fetcher,
    Directory? stageDir,
    this.makeThumb,
    WebHistoryStore? history,
    this.parallel = 2,
    this.maxNetRetries = 3,
    this.retryDelay = const Duration(seconds: 2),
    this.ledger,
    Future<Directory> Function()? persistentStageDir,
    Connection? Function()? connOf,
    this.transferApi,
    this.partSize = 8 * 1024 * 1024,
    bool Function()? netReady,
  })  : _connOf = connOf ?? (() => null),
        _netReady = netReady ?? (() => true),
        fetcher = fetcher ?? WebFetcher(),
        history = history ?? WebHistoryStore(),
        _persistentDirFn = persistentStageDir,
        _dir = stageDir;

  final ApiClient api;

  /// 大きいファイルを続きから送る口。無い時（Web 版）は [ApiClient.putFile] で一度に送る。
  final TransferApi? transferApi;
  final int partSize;
  final WebFetcher fetcher;
  final WebHistoryStore history;
  final ThumbMaker? makeThumb;
  final int parallel;
  final int maxNetRetries;
  final Duration retryDelay;

  /// 同名キーが既にある時に「name (2)」…「name (9)」まで順に試す回数（KMP 版と同じ）。
  static const maxKeyAttempts = 9;

  /// アプリが消えても残る一時ファイルの置き場。OS の一時領域は再起動で消されることがあるため。
  static Future<Directory> defaultStageDir() => privatePersistentDirectory('web-stage');

  /// いまの接続。行がどの接続の物かを見るのに使う
  final Connection? Function() _connOf;

  /// 利用者の回線の設定を読み終えたか。読む前に始めるとモバイル回線を使い得る
  final bool Function() _netReady;

  /// 取り込みの台帳。無ければ記録しない（テストや Web 版）。
  final LedgerStore? ledger;
  final Future<Directory> Function()? _persistentDirFn;
  Future<void> _persistChain = Future.value();
  final Set<WebTransferTask> _completing = {};
  int _lastPersistMs = 0;
  Future<void>? _restoring;
  bool _restoreDone = false;

  /// 台帳を読めなかった（保存先の一時的な失敗など）。読めていない台帳を空で上書きすると、
  /// 前回の取り込みが次の起動でも戻せなくなるので、この起動では台帳に書かない。
  bool _ledgerUnreadable = false;

  Directory? _dir;
  bool _ownsDir = false;
  final List<WebTransferTask> _tasks = [];
  final Set<String> _running = {};
  final List<Completer<void>> _idleWaiters = [];
  int _seq = 0;
  final String _session =
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  int _lastNotifyMs = 0;
  bool _disposed = false;

  List<WebTransferTask> get tasks => List.unmodifiable(_tasks);

  /// 今の回線。知らせが来るまでは今まで通り動ける値
  NetState net = NetState.unknownOnline;
  TransferNetPolicy policy = const TransferNetPolicy();
  bool foreground = true;
  bool get online => net.online;
  int get activeCount => _tasks.where((t) => t.active).length;

  /// 保存を積む。同じ保存先で処理中の同じ URL は積み直さない。積んだ行を返す。
  List<WebTransferTask> enqueue(String lib, List<DetectedItem> items) {
    final inFlight = {
      for (final t in _tasks)
        if (t.lib == lib && t.active) t.url,
    };
    final added = <WebTransferTask>[];
    for (final it in items) {
      if (!inFlight.add(it.url)) continue;
      final target = webUploadTarget(it);
      final conn = _connOf();
      final t = WebTransferTask(
        // 前回の起動の台帳から戻した行と重ならないよう、起動ごとに変わる値を混ぜる（一時ファイル名にも使う）
        id: 'w${_session}_${++_seq}',
        lib: lib,
        url: it.url,
        headers: it.headers,
        hls: it.kind == DetectedKind.hls,
        name: target.name,
        mime: target.mime,
      )
        ..connEndpoint = conn?.endpoint
        ..connToken = conn?.token;
      if (!isWebUrl(t.url)) {
        // 検出一覧はページ（信用できん側）が送ってくる。端末内などへ向く URL は取りに行かない
        t.status = WebTaskStatus.error;
        t.error = 'http/https 以外の URL は保存できません';
      } else if (!hasListedExtension(t.name)) {
        // 一覧に出ない形式は、上げても見えないので取りに行かず理由を出す
        t.status = WebTaskStatus.error;
        t.error = 'ギャラリーに表示できない形式です（動画・画像のみ保存できます）';
      }
      _tasks.add(t);
      added.add(t);
    }
    _changed();
    unawaited(_persist());
    _pump();
    return added;
  }

  /// 前回の起動の台帳を読み戻し、途中だった取り込みを続きから再開する。何度呼んでも1回だけ。
  /// 一時停止していた行は止めたまま、失敗していた行は理由とやり直しボタン付きで戻す。
  Future<void> restore() => _restoring ??= _restore();

  Future<void> _restore() async {
    final ledger = this.ledger;
    if (ledger == null) {
      _restoreDone = true;
      return;
    }
    final restored = <WebTransferTask>[];
    var readOk = false;
    try {
      final dir = await _ensureDir();
      final raw = await ledger.read();
      readOk = true;
      final decoded = raw == null || raw.isEmpty ? null : jsonDecode(raw);
      if (decoded is List) {
        // 読み戻す前に積まれた行と id が重なる行は、同じ取り込みなので二重に戻さない
        final known = {for (final t in _tasks) t.id};
        for (final e in decoded) {
          final t = await _fromLedger(e, dir);
          if (t != null && known.add(t.id)) restored.add(t);
        }
      }
    } on FormatException catch (e) {
      // 中身が壊れた台帳は直しようがない。空として扱い、次の書き込みで置き換える
      readOk = true;
      debugPrint('web ledger unreadable: $e');
    } on Exception catch (e) {
      debugPrint('web ledger not restored: $e');
    }
    _ledgerUnreadable = !readOk;
    _restoreDone = true;
    if (_disposed) return;
    _tasks.insertAll(0, restored);
    // 読めなかった時は、台帳が指す一時ファイルを消さない
    if (readOk) await _sweepUnreferenced();
    _changed();
    // ここで書き終わりを待たない。読み終えるのを待っている先の書き込みが、この後ろに並んでいるため
    unawaited(_persist());
    _pump();
  }

  Future<WebTransferTask?> _fromLedger(Object? e, Directory dir) async {
    if (e is! Map) return null;
    final id = e['id'], lib = e['lib'], url = e['url'], name = e['name'];
    final mime = e['mime'], hls = e['hls'], headers = e['headers'];
    if (id is! String || lib is! String || url is! String || name is! String ||
        mime is! String || hls is! bool) {
      return null;
    }
    // 台帳は端末内の保存値でも、取りに行く先は改めて確かめる（http/https 以外は戻さない）
    if (!isWebUrl(url) || !hasListedExtension(name)) return null;
    final t = WebTransferTask(
      id: id,
      lib: lib,
      url: url,
      headers: headers is Map
          ? {
              for (final h in headers.entries)
                if (h.key is String && h.value is String)
                  h.key as String: h.value as String,
            }
          : const {},
      hls: hls,
      name: name,
      mime: mime,
    );
    // 端末内の保存値でも型は信用しない。読めない項目は無かったものとして扱う
    int n(String k) {
      final v = e[k];
      return v is num ? v.toInt() : 0;
    }

    String? str(String k) {
      final v = e[k];
      return v is String ? v : null;
    }

    t.size = n('size');
    t.hlsSeg = n('hlsSeg');
    t.hlsBytes = n('hlsBytes');
    t.hlsTotal = n('hlsTotal');
    t.keyAttempt = n('keyAttempt');
    t.hlsVariant = str('hlsVariant');
    t.pendingKey = str('pendingKey');
    t.connEndpoint = str('connEndpoint');
    t.connToken = str('connToken');
    // uploadId は送り先のキーと組でしか使えない（閉じることもできない）
    final uploadId = str('uploadId');
    if (uploadId != null && uploadId.isNotEmpty && t.pendingKey != null) {
      t.uploadId = uploadId;
      final parts = e['parts'];
      if (parts is List) {
        t.parts = [for (final p in parts) ?UploadPart.fromJson(p)];
      }
    }
    final file = _stagePath(dir, t);
    final exists = await file.exists();
    if (e['fetched'] == true) {
      if (exists && await file.length() > 0) {
        t.staged = file;
        t.loaded = confirmedBytes(t.parts, partSize, await file.length());
      } else {
        // 取り終えたはずの一時ファイルが消えていた。最初から取り直す
        t.hlsSeg = 0;
        t.hlsBytes = 0;
        t.hlsVariant = null;
        t.loaded = 0;
      }
    } else if (hls && exists) {
      // 台帳を書いた後に追記されたセグメントは数に入っていない。記録した所まで切り詰めて、そこから続ける
      final len = await file.length();
      if (len > t.hlsBytes) {
        final raf = await file.open(mode: FileMode.append);
        try {
          await raf.truncate(t.hlsBytes);
        } finally {
          await raf.close();
        }
      }
      t.loaded = t.hlsSeg;
    } else if (exists) {
      t.loaded = await file.length();
    }
    switch (e['status']) {
      case 'paused':
        t.status = WebTaskStatus.paused;
      case 'error':
        t.status = WebTaskStatus.error;
        t.error = str('error') ?? '前回の起動で取り込みに失敗しました';
      default:
        // 取得中・送信中・順番待ちだった行は、落とされた所から自動で続ける
        t.status = WebTaskStatus.queued;
    }
    return t;
  }

  // 台帳に無い一時ファイルは誰も使わないので消す
  Future<void> _sweepUnreferenced() async {
    final dir = _dir;
    if (dir == null || _persistentDirFn == null) return;
    final keep = {for (final t in _tasks) _stagePath(dir, t).path};
    try {
      await for (final f in dir.list()) {
        if (f is File && !keep.contains(f.path)) await f.delete();
      }
    } on FileSystemException catch (e) {
      debugPrint('web stage sweep skipped: $e');
    }
  }

  /// 書き込みは順番に。中身は書く直前の状態から作るので、後の書き込みが常に最新を持つ。
  /// 前回の台帳を読み終えるまでは書かない（読む前に上書きすると前回の取り込みが消える）。
  /// 完了の書き込み待ちの行（[_completing]）は載せない。前の行の完了を、後の書き込みが
  /// 「転送中」のまま書き戻さんようにするため（マイクロタスクの順番に頼らない）
  Future<void> _persist({bool requireSuccess = false}) {
    final ledger = this.ledger;
    if (ledger == null || _disposed) return Future.value();
    _lastPersistMs = DateTime.now().millisecondsSinceEpoch;
    final waitRestore = _restoreDone ? null : restore();
    final write = _persistChain.then((_) async {
      if (waitRestore != null) await waitRestore;
      // 読めなかった台帳には書かない（前回分を空で上書きせんため）。この起動では落とされた後の
      // 再開が効かんだけなので、取り込み自体は止めない。止めると読めん間ずっと取り込めなくなる
      if (_ledgerUnreadable || _disposed) return;
      final snapshot = jsonEncode([
        for (final t in _tasks)
          if (!_completing.contains(t) &&
              (t.active ||
                  t.status == WebTaskStatus.paused ||
                  t.status == WebTaskStatus.error))
            t.toLedger(),
      ]);
      try {
        await ledger.write(snapshot);
      } on Exception catch (e) {
        // 進捗の記録は次で取り戻せるが、送信前と完了の記録は失敗したまま進めない。
        debugPrint('web ledger not saved: $e');
        if (requireSuccess) throw StateError('転送状態を保存できません。再試行してください');
      }
    });
    // 呼び出し側には失敗を返すが、後の再試行まで失敗した Future に連鎖させない。
    _persistChain = write.then((_) {}, onError: (Object _) {});
    return write;
  }

  // HLS はセグメントごとに進むので、記録は間引く（戻す時は記録した所まで切り詰めるので古くても壊れない）
  void _persistSoon() {
    if (DateTime.now().millisecondsSinceEpoch - _lastPersistMs >= 1000) {
      unawaited(_persist());
    }
  }

  /// 同じ保存先へ同じ URL から取り込み済みで、そのファイルが今も R2 に残っていれば、その記録を返す。
  /// 見分けは URL の完全一致だけ。名前や大きさだけで比べると別の動画を止めてしまうため。
  /// 確かめられない時（通信失敗など）は null を返し、今まで通り取り込ませる。
  Future<WebHistoryEntry?> findDuplicate(String lib, String url) async {
    final List<WebHistoryEntry> entries;
    try {
      entries = await history.list();
    } catch (e) {
      debugPrint('web history not readable for duplicate check: $e');
      return null;
    }
    for (final e in entries) {
      if (e.url != url || e.key.isEmpty) continue;
      // 保存先を記録する前の履歴は、別のライブラリの取り込みかもしれない。大きさまで同じ時だけ同じものとみなす
      if (e.lib.isNotEmpty && e.lib != lib) continue;
      try {
        final now = await api.objectAt(lib, e.key);
        if (now == null) continue;
        // 消した後に同じ名前の別ファイルが置かれた時は、大きさが違うので止めない
        if (now.size != null && e.size > 0 && now.size != e.size) continue;
        if (e.lib.isEmpty && (now.size == null || now.size != e.size)) continue;
        return e;
      } catch (err) {
        debugPrint('duplicate check skipped: $err');
        return null;
      }
    }
    return null;
  }

  void cancel(String id) {
    final t = _find(id);
    if (t == null || !(t.active || t.status == WebTaskStatus.paused)) return;
    t.pauseRequested = false;
    t.netStopRequested = false;
    if (t.cancel == null || t.status == WebTaskStatus.paused) {
      t.cancel = null;
      unawaited(_dropStaged(t));
      unawaited(_abortSession(t));
      t.status = WebTaskStatus.cancelled;
      _changed();
      unawaited(_persist());
      _pump();
      return;
    }
    t.cancel!.cancel('user');
  }

  /// 一時停止。取り消しと違い、端末に落とせた分は残して再開で続きから取る。
  void pause(String id) {
    final t = _find(id);
    if (t == null || !t.active) return;
    t.pauseRequested = true;
    t.netStopRequested = false;
    if (t.cancel == null) {
      t.status = WebTaskStatus.paused;
      _changed();
      unawaited(_persist());
      _pump();
      return;
    }
    t.cancel!.cancel('pause');
  }

  void resume(String id) {
    final t = _find(id);
    if (t == null || t.status != WebTaskStatus.paused) return;
    t.pauseRequested = false;
    t.status = WebTaskStatus.queued;
    t.cancel = null;
    _changed();
    unawaited(_persist());
    _pump();
  }

  /// 接続先の切り替えなどで、まだ送る可能性のある行を全部止める。
  /// 失敗の行も接続のたびに積み直されるので一緒に止める。行と一時ファイルは残す
  void pauseUnsent() {
    var touched = false;
    for (final t in _tasks.toList()) {
      if (t.active) {
        pause(t.id);
        touched = true;
      } else if (t.status == WebTaskStatus.error) {
        t.status = WebTaskStatus.paused;
        touched = true;
      }
    }
    if (touched) {
      _changed();
      unawaited(_persist());
    }
  }

  /// 接続が戻った・ロックが解けたあとに、待っている行を動かし直す。
  void wake() => _pump();

  // 取得済みのファイルがあれば送信の段
  NetWait? _netWait(WebTransferTask t) => transferWait(
      net, policy, t.staged == null ? TransferLeg.download : TransferLeg.upload,
      foreground: foreground);

  /// オフラインは含めない。動いている行は通信の失敗として返ってくるのを待つ
  bool _mustStop(WebTransferTask t) {
    final w = _netWait(t);
    return w == NetWait.wifi || w == NetWait.dataSaver;
  }

  /// 順番待ちの行が回線を待っている理由
  NetWait? waitOf(String id) {
    final t = _find(id);
    return t == null ? null : waitFor(t);
  }

  /// 一覧用。行を持っている側が id で引き直すと、全行を作る時に件数の2乗になる
  NetWait? waitFor(WebTransferTask t) =>
      t.status == WebTaskStatus.queued ? _netWait(t) : null;

  /// Wi‑Fi を待っている件数。別の接続の行は Wi‑Fi に繋いでも動かないので数えない
  int get waitingCount => _tasks
      .where((t) =>
          t.status == WebTaskStatus.queued &&
          _forThisConn(t) &&
          _netWait(t) == NetWait.wifi)
      .length;

  bool get hasRunningWork => _tasks.any((t) =>
      t.status == WebTaskStatus.fetching ||
      t.status == WebTaskStatus.uploading);

  void setNetwork(NetState s) {
    if (net == s) return;
    net = s;
    _applyNet();
  }

  void setPolicy(TransferNetPolicy p) {
    policy = p;
    _applyNet();
  }

  void setForeground(bool v) {
    if (foreground == v) return;
    foreground = v;
    _applyNet();
  }

  @visibleForTesting
  void setOnline(bool value) =>
      setNetwork(value ? NetState.unknownOnline : NetState.offline);

  void _applyNet() {
    for (final t in _tasks) {
      final token = t.cancel;
      // 利用者が先に止めた行と、完了を記録している行は触らない
      if (!_running.contains(t.id) ||
          token == null ||
          token.isCancelled ||
          t.pauseRequested ||
          _completing.contains(t) ||
          !_mustStop(t)) {
        continue;
      }
      t.netStopRequested = true;
      token.cancel('network');
    }
    _changed();
    _pump();
  }

  /// 失敗・取り消しの行をやり直す。途中まで落とせていれば続きから取る。
  void retry(String id) {
    final t = _find(id);
    if (t == null ||
        (t.status != WebTaskStatus.error &&
            t.status != WebTaskStatus.cancelled)) {
      return;
    }
    if (!hasListedExtension(t.name) || !isWebUrl(t.url)) return;
    t.status = WebTaskStatus.queued;
    t.error = null;
    t.cancel = null;
    _changed();
    unawaited(_persist());
    _pump();
  }

  /// 完了・取り消しの1行を一覧から消す。
  void dismiss(String id) {
    final t = _find(id);
    if (t == null ||
        (t.status != WebTaskStatus.done &&
            t.status != WebTaskStatus.cancelled)) {
      return;
    }
    _tasks.remove(t);
    _changed();
  }

  /// 終わった行（完了・失敗・取り消し）を一覧から消す。一時ファイルも消す。
  void clearFinished() {
    final gone = _tasks.where((t) => t.finished).toList();
    _tasks.removeWhere((t) => t.finished);
    for (final t in gone) {
      _dropStaged(t);
      unawaited(_abortSession(t));
    }
    _changed();
    unawaited(_persist());
  }

  /// ここまでに頼んだ台帳の書き込みが終わるまで待つ（テスト用）。
  Future<void> ledgerWritten() async {
    Future<void> last;
    do {
      last = _persistChain;
      await last;
    } while (!identical(last, _persistChain));
  }

  /// 積んだものが全部片付くまで待つ（テスト用）。
  Future<void> idle() {
    if (_running.isEmpty && !_tasks.any(_startable)) {
      return Future.value();
    }
    final c = Completer<void>();
    _idleWaiters.add(c);
    return c.future;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final t in _tasks) {
      t.cancel?.cancel('dispose');
    }
    final d = _ownsDir ? _dir : null;
    if (d != null) {
      unawaited(d.delete(recursive: true).then((_) {}, onError: (Object e) {
        // 消し損ねても次に使う時の _sweepStale が消す
        debugPrint('web stage dir not removed: $e');
      }));
    }
    super.dispose();
  }

  // ---------- 内部 ----------

  WebTransferTask? _find(String id) {
    for (final t in _tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  void _changed() {
    if (_disposed) return;
    _lastNotifyMs = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
  }

  // 進捗はチャンクごとに来るので、描画し直しは間引く
  void _progress() {
    if (DateTime.now().millisecondsSinceEpoch - _lastNotifyMs >= 150) {
      _changed();
    }
  }

  /// その行が動いてよい接続か。積んだ時の接続と違う送り先へは送らない（#149）。
  /// 古い台帳の行は接続を持たないので、今の接続で動かす（切り替え前の従来通り）
  bool _forThisConn(WebTransferTask t) {
    final e = t.connEndpoint;
    if (e == null) return true;
    final cur = _connOf();
    return cur != null && isSameEndpoint(cur.endpoint, e);
  }

  bool _startable(WebTransferTask t) =>
      t.status == WebTaskStatus.queued &&
      _forThisConn(t) &&
      _netWait(t) == null;

  void _pump() {
    // 設定を読み終えると wake で呼び直される
    if (_disposed || !_netReady()) return;
    for (final t in _tasks) {
      if (_running.length >= parallel) break;
      if (!_running.contains(t.id) && _startable(t)) {
        _running.add(t.id);
        unawaited(_run(t));
      }
    }
    // 別の接続や回線待ちの行は残ったまま数えない。戻した時に動くので、待つと終わらない
    if (_running.isEmpty && !_tasks.any(_startable)) {
      for (final c in _idleWaiters) {
        if (!c.isCompleted) c.complete();
      }
      _idleWaiters.clear();
    }
  }

  Future<void> _run(WebTransferTask t) async {
    final token = CancelToken();
    t.cancel = token;
    t.netStopRequested = false;
    try {
      // 取り終えた後に一時ファイルが消えると、送る段だけを何度やり直しても通らないので取り直す
      final staged = t.staged;
      if (staged != null && !await staged.exists()) {
        await _dropStaged(t);
        // 確かめる間の取り消し・一時停止を、下の「待機に戻す」で捨てない
        _checkCancelled(token);
        // 始めた時は送る段として回線を見た。取る段に戻ったので、取る側の条件で見直す
        if (_netWait(t) != null) {
          t.status = WebTaskStatus.queued;
          return;
        }
      }
      if (t.staged == null) {
        // 取り直した中身が前と同じとは限らず、古いパートと混ぜると壊れた物が完了する
        await _abortSession(t);
        t.status = WebTaskStatus.fetching;
        _changed();
        await _persist(requireSuccess: true);
        _checkCancelled(token);
        t.staged = t.hls ? await _fetchHls(t, token) : await _fetchFile(t, token);
        _checkCancelled(token);
        await _persist(requireSuccess: true);
      }
      // 記録を書く間の取り消し・一時停止を、下の「待機に戻す」で捨てないように先に見る
      _checkCancelled(token);
      // 取り込み中に接続先が替わっていたら、取れた一時ファイルは残したまま待機に戻す。
      // 新しい送り先へは送らない。元の接続に戻れば続きから上げる（#149）
      if (!_forThisConn(t)) {
        t.status = WebTaskStatus.queued;
        return;
      }
      // 取得の段は動けても、送信の段は待つ設定のことがある
      if (_netWait(t) != null) {
        t.status = WebTaskStatus.queued;
        return;
      }
      t.status = WebTaskStatus.uploading;
      // 続きから送る行は、確定済みの分から数える
      t.loaded = t.uploadId == null
          ? 0
          : confirmedBytes(t.parts, partSize, await t.staged!.length());
      _changed();
      // 機内モードや回線の切り替えでは、回線の知らせより先に切断が届く。すぐ失敗にすると
      // 裏で止まったままになるので待って送り直す。確定済みのパートと送りかけの名前は _upload が拾う
      final sent = await _withNetRetry(token, () async {
        _checkCancelled(token);
        // 待つ間に接続先が替わっていたら、新しい送り先へは送らない（#149）
        if (!_forThisConn(t) || _mustStop(t)) return false;
        await _upload(t, token);
        return true;
      }, retryable: _isNetworkLoss);
      if (!sent) {
        t.status = WebTaskStatus.queued;
        return;
      }
      // サーバーが受け取った後に回線で止めた分は、完了を優先する。
      // 待機に戻すと、次の照合で大きいファイルを丸ごと取り直すことになる
      if (!t.netStopRequested || t.pauseRequested) _checkCancelled(token);
      // 履歴と台帳に完了を書き終えてから完了にする。完了にした途端に転送中の通知（サービス）が外れ、
      // 画面の無いエンジンは畳まれる。書き終える前に畳まれると、次の起動で同じ物を取り直してしまう
      _completing.add(t);
      try {
        await _persist(requireSuccess: true);
        await _record(t);
      } finally {
        _completing.remove(t);
      }
      t.status = WebTaskStatus.done;
      await _dropStaged(t);
    } catch (e) {
      if (token.isCancelled && t.pauseRequested) {
        t.status = WebTaskStatus.paused;
      } else if (_disposed) {
        // キューごと畳まれただけ。一時ファイルと台帳は次の起動の再開に残す
        t.status = WebTaskStatus.cancelled;
      } else if (token.isCancelled && t.netStopRequested) {
        // 落とせた分と送りかけは残し、合う回線で続きからやる
        t.status = WebTaskStatus.queued;
      } else if (token.isCancelled) {
        t.status = WebTaskStatus.cancelled;
        await _dropStaged(t);
        // 通信を待つ間、行の表示と次の行を止めない
        unawaited(_abortSession(t));
      } else if (_netWait(t) != null && _isNetworkLoss(e)) {
        // 失敗にすると動く行が無くなって裏のサービスが外れ、回線が戻っても前面に出るまで再開しない
        t.status = WebTaskStatus.queued;
      } else {
        // 落とせた分は残す。再試行は続きから取る／上げ直すだけで済む
        t.status = WebTaskStatus.error;
        t.error = _describe(e);
      }
    } finally {
      // 待機に戻る行に終わった token を残すと、取り消し・一時停止がそれに向かって効かない
      t.cancel = null;
      t.netStopRequested = false;
      _running.remove(t.id);
      _changed();
      unawaited(_persist());
      _pump();
    }
  }

  void _checkCancelled(CancelToken token) {
    if (token.isCancelled) {
      throw DioException.requestCancelled(
          requestOptions: RequestOptions(), reason: 'cancelled');
    }
  }

  Future<File> _stageFile(WebTransferTask t) async =>
      _stagePath(await _ensureDir(), t);

  Future<Directory> _ensureDir() async {
    var dir = _dir;
    if (dir != null) return dir;
    final persistent = _persistentDirFn;
    if (persistent != null) {
      dir = await persistent();
      if (!await dir.exists()) await dir.create(recursive: true);
      // 一時ファイルを残す置き場へ移ったので、前の版が OS の一時領域に残した置き場はもう誰も使わない
      await _sweepStale();
    } else {
      // 強制終了で残った前回の置き場は誰も使わんので、新しく作る前に掃除する
      await _sweepStale();
      dir = await Directory.systemTemp.createTemp('r2g-web-');
      _ownsDir = true;
    }
    return _dir = dir;
  }

  // 拡張子は名前から引き継ぐ。サムネ抽出などが拡張子を手掛かりにすることがあるため
  File _stagePath(Directory dir, WebTransferTask t) {
    final dot = t.name.lastIndexOf('.');
    return File('${dir.path}/${t.id}${dot < 0 ? '' : t.name.substring(dot)}');
  }

  // 強制終了で残った前回の一時ファイルは誰も使わんので、最初に掃除する
  Future<void> _sweepStale() async {
    try {
      await for (final e in Directory.systemTemp.list()) {
        if (e is Directory && e.uri.pathSegments.any((s) => s.startsWith('r2g-web-'))) {
          await e.delete(recursive: true);
        }
      }
    } on FileSystemException catch (e) {
      // 掃除は失敗しても取り込み自体には影響せん
      debugPrint('web stage sweep skipped: $e');
    }
  }

  Future<void> _dropStaged(WebTransferTask t) async {
    // 取得の途中で止まった部分ファイルは staged に入る前なので、置き場の規則から引く
    final dir = _dir;
    final f = t.staged ?? (dir == null ? null : _stagePath(dir, t));
    t.staged = null;
    t.hlsSeg = 0;
    t.hlsBytes = 0;
    t.hlsVariant = null;
    if (f == null) return;
    try {
      if (await f.exists()) await f.delete();
    } on FileSystemException catch (e) {
      // 消せなくても次の起動時の掃除で消える
      debugPrint('web staged file not removed: $e');
    }
  }

  bool _isTransient(Object e) {
    if (e is DioException) {
      return e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.connectionError ||
          _isTransient(e.error ?? '');
    }
    return e is SocketException || e is HttpException || e is TimeoutException;
  }

  // 送信側（API）の失敗は ApiError(status 0) に包まれる。status 0 には設定なし・応答の欠け・
  // 証明書の誤りも混じるので、回線が戻れば通る見込みのある種類だけを通信断とみなす
  static const _lostKinds = {
    'connectionError',
    'connectionTimeout',
    'receiveTimeout',
    'sendTimeout',
  };

  bool _isNetworkLoss(Object e) =>
      _isTransient(e) ||
      (e is ApiError && e.status == 0 && _lostKinds.contains(e.kind));

  /// 通信が切れた時は少し待って取り直す。ここでは回線の揺れだけを救い、HTTP エラーは救わない。
  Future<R> _withNetRetry<R>(CancelToken token, Future<R> Function() body,
      {bool Function(Object e)? retryable}) async {
    final canRetry = retryable ?? _isTransient;
    var tries = 0;
    while (true) {
      try {
        return await body();
      } catch (e) {
        if (token.isCancelled || !canRetry(e) || ++tries > maxNetRetries) {
          rethrow;
        }
        await Future<void>.delayed(retryDelay * tries);
        // 待つ間に止められていたら、次の通信を出さない
        _checkCancelled(token);
      }
    }
  }

  Future<File> _fetchFile(WebTransferTask t, CancelToken token) async {
    final dest = await _stageFile(t);
    var emptyRetried = false;
    var rangeRestarted = false;
    var netTries = 0;
    while (true) {
      final resumeAt = await dest.exists() ? await dest.length() : 0;
      final raf = await dest.open(mode: FileMode.append);
      try {
        await fetcher.download(
          t.url,
          t.headers,
          resumeAt: resumeAt,
          origin: t.url,
          cancelToken: token,
          onTotal: (n) => t.size = n,
          onChunk: (c) async {
            await raf.writeFrom(c);
          },
          onProgress: (w) {
            t.loaded = w;
            _progress();
          },
        );
      } on RangeUnsupported {
        // 部分ファイルに全体を追記すると壊れるので、最初から取り直す
        await raf.close();
        await dest.delete();
        t.loaded = 0;
        t.size = 0;
        continue;
      } catch (e) {
        await raf.close();
        // 取り終えた直後、台帳に印を書く前に消されると、手元のファイルは全部あるのに続きを頼んで 416 になる。
        // 手元の中身が今の元と同じか確かめる手段が無いので、1回だけ最初から取り直す
        if (e is WebFetchError && e.status == 416 && resumeAt > 0 && !rangeRestarted) {
          rangeRestarted = true;
          await dest.delete();
          t.loaded = 0;
          t.size = 0;
          continue;
        }
        if (!token.isCancelled && _isTransient(e) && ++netTries <= maxNetRetries) {
          await Future<void>.delayed(retryDelay * netTries);
          _checkCancelled(token);
          continue;
        }
        rethrow;
      }
      await raf.close();
      _checkCancelled(token);
      // 0 バイトは取れたことにならん（200 で空ボディが返る通信の揺れ）。1回だけ白紙から取り直す
      if (await dest.length() == 0) {
        if (emptyRetried) throw StateError('empty download');
        emptyRetried = true;
        await dest.delete();
        continue;
      }
      t.size = await dest.length();
      t.loaded = t.size;
      return dest;
    }
  }

  Future<File> _fetchHls(WebTransferTask t, CancelToken token) async {
    final dest = await _stageFile(t);
    // 台帳（hlsBytes）と実ファイルが食い違えば、途中のセグメント境界を推測せず最初からにする
    final actual = await dest.exists() ? await dest.length() : 0;
    if (actual != t.hlsBytes) {
      if (await dest.exists()) await dest.delete();
      t.hlsSeg = 0;
      t.hlsBytes = 0;
      t.loaded = 0;
    }
    Future<String> text(String url) => _withNetRetry(
        token, () => fetcher.fetchText(url, t.headers,
            origin: t.url, cancelToken: token));
    var playlist = t.hlsVariant;
    if (playlist == null) {
      final master = await text(t.url);
      playlist = hlsIsMaster(master) ? (hlsVariant(master, t.url) ?? t.url) : t.url;
    }
    final media = await text(playlist);
    if (hlsIsEncrypted(media)) {
      throw StateError('暗号化されたHLSは保存できません');
    }
    if (hlsNeedsInitSegment(media)) {
      throw StateError('fMP4形式のHLSには未対応です');
    }
    final segs = hlsSegments(media, playlist);
    if (segs.isEmpty) throw StateError('empty playlist');
    t.hlsTotal = segs.length;
    t.hlsVariant = playlist;
    while (t.hlsSeg < segs.length) {
      _checkCancelled(token);
      final bytes = await _withNetRetry(
        token,
        () => fetcher.fetchBytes(segs[t.hlsSeg], t.headers,
            origin: t.url, cancelToken: token),
      );
      // 消えた一時ファイルへ追記すると作り直されて、前の区間が欠けたまま完了してしまう
      if ((await dest.exists() ? await dest.length() : 0) != t.hlsBytes) {
        throw StateError('取得中に一時ファイルが欠けました。もう一度試してください');
      }
      // 追記と添字の更新は一組。ここで切れても、次は実サイズとの突き合わせで安全に取り直せる
      await dest.writeAsBytes(bytes, mode: FileMode.append, flush: true);
      t.hlsBytes = await dest.length();
      t.hlsSeg++;
      t.loaded = t.hlsSeg;
      _progress();
      _persistSoon();
    }
    if (await dest.length() == 0) throw StateError('empty download');
    t.size = await dest.length();
    t.loaded = t.size;
    return dest;
  }

  Future<void> _upload(WebTransferTask t, CancelToken token) async {
    final file = t.staged!;
    t.size = await file.length();
    var first = t.keyAttempt < 1 ? 1 : t.keyAttempt;
    // 中断中に他の端末が同名・同サイズの別ファイルを置くことがある。
    // 内容まで一致した時だけ送信済みとみなし、照合できない時は手元の原本を残す。
    String? freeKey;
    final pending = t.pendingKey;
    if (pending != null) {
      final there = await api.objectAt(t.lib, pending);
      _checkCancelled(token);
      if (there == null) {
        freeKey = pending;
      } else if (there.size == t.size &&
          await api.fileMatches(there.url, file, cancelToken: token)) {
        _checkCancelled(token);
        t.key = pending;
        // 送信済みなので、続きとして持っていた multipart は要らない
        await _abortSession(t);
        await _thumb(t, file, pending);
        return;
      } else {
        // 落ちている間に別のファイルがその名前に置かれた。次の名前から探す
        await _abortSession(t);
        first++;
      }
    }
    for (var attempt = first;; attempt++) {
      if (attempt > maxKeyAttempts) {
        throw const ApiError(409, '同じ名前のファイルが多すぎます');
      }
      final key = 'downloads/${suffixedName(t.name, attempt)}';
      if (key != freeKey && await api.objectAt(t.lib, key) != null) {
        _checkCancelled(token);
        continue;
      }
      // multipart はキーに紐づくので、名前を変える時は閉じてから
      if (key != t.pendingKey) await _abortSession(t);
      t.pendingKey = key;
      t.keyAttempt = attempt;
      await _persist(requireSuccess: true);
      try {
        await _send(t, token, file, key);
        t.key = key;
        break;
      } on ApiError catch (e) {
        if (e.status == 409 && !token.isCancelled) {
          // 完了が保存まで済んで応答だけ失われても 409 になる。中身を見ずに次の名前へ行くと二重になる。
          // 照合できない時は投げて送り先の記録を残し、次の再試行で確かめる
          final mine = await _storedIsMine(t, token, file, key);
          await _abortSession(t);
          if (mine) {
            t.key = key;
            t.loaded = t.size;
            break;
          }
          // 別の送信が同じ名前を取った。送り先の記録を外して次の名前へ
          t.pendingKey = null;
          freeKey = null;
          continue;
        }
        rethrow;
      }
    }
    await _thumb(t, file, t.key!);
  }

  /// [key] に今ある物が手元のファイルと同じ中身か。確かめられない時は例外のまま返す。
  Future<bool> _storedIsMine(
      WebTransferTask t, CancelToken token, File file, String key) async {
    final there = await api.objectAt(t.lib, key);
    _checkCancelled(token);
    if (there == null || there.size != t.size) return false;
    final same = await api.fileMatches(there.url, file, cancelToken: token);
    _checkCancelled(token);
    return same;
  }

  Future<void> _send(
      WebTransferTask t, CancelToken token, File file, String key) async {
    final transfer = transferApi;
    if (transfer == null || t.size <= ApiClient.multipartThreshold) {
      await api.putFile(
        t.lib,
        key,
        file,
        t.mime,
        cancelToken: token,
        onProgress: (sent, total) {
          t.loaded = sent;
          t.size = total;
          _progress();
        },
      );
      return;
    }
    final size = t.size;
    final raf = await file.open();
    try {
      await sendMultipart(
        api: transfer,
        lib: t.lib,
        key: key,
        mime: t.mime,
        size: size,
        partSize: partSize,
        read: (offset, len) async {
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
        },
        uploadId: t.uploadId,
        parts: t.parts,
        onCheckpoint: (id, parts) async {
          t.uploadId = id;
          t.parts = [...parts];
          if (parts.isNotEmpty) {
            t.loaded = confirmedBytes(parts, partSize, size);
          }
          _changed();
          // 記録できないまま進むと、落とされた時に開いた multipart を閉じる手掛かりも失う
          await _persist(requireSuccess: true);
        },
        onProgress: (v) {
          if (v > t.loaded) t.loaded = v;
          _progress();
        },
        abandon: () async {
          await _abortSession(t);
          t.loaded = 0;
        },
        // 一括で送る時（putFile）と同じく、保存された大きさを確かめてから完了にする
        complete: (id, parts) => api.completeMultipartVerified(
            t.lib, key, id, [for (final p in parts) p.toJson()], size),
        cancelToken: token,
      );
    } finally {
      await raf.close();
    }
    t.uploadId = null;
    t.parts = [];
  }

  /// 開いたままの multipart を閉じる。欄は通信の前に空にする（取り消し直後のやり直しが
  /// 閉じかけの uploadId を掴まないため）。失敗しても行の処理は止めない。
  Future<void> _abortSession(WebTransferTask t) async {
    final id = t.uploadId, key = t.pendingKey;
    t.uploadId = null;
    t.parts = [];
    final transfer = transferApi;
    if (transfer == null || id == null || key == null) return;
    try {
      // セッションは積んだ時の接続に開かれているので、切り替え後でもそちらへ送る（#149）
      final e = t.connEndpoint, tok = t.connToken;
      if (e != null && tok != null) {
        await transfer.multipartAbortOn(e, tok, t.lib, key, id);
      } else {
        await transfer.multipartAbort(t.lib, key, id);
      }
    } catch (e) {
      debugPrint('web multipart not aborted: $e');
    }
  }

  Future<void> _thumb(WebTransferTask t, File file, String key) async {
    final maker = makeThumb;
    if (maker == null) return;
    // サムネが無くても保存自体は成功。一覧を開いた時のバックフィルが後で補う
    try {
      final thumb = await maker(file, t.mime);
      // 生成中に止められた・接続先が替わったなら、新しい送り先へは上げない
      if (!t.active || t.pauseRequested || t.cancel?.isCancelled == true) {
        return;
      }
      if (!_forThisConn(t)) return;
      if (thumb != null && thumb.isNotEmpty) {
        await api.putThumb(t.lib, key, thumb);
      }
    } catch (e) {
      debugPrint('web thumb skipped: $e');
    }
  }

  Future<void> _record(WebTransferTask t) async {
    try {
      await history.add(WebHistoryEntry(
        name: t.name,
        key: t.key ?? '',
        url: t.url,
        mime: t.mime,
        size: t.size,
        at: DateTime.now().millisecondsSinceEpoch,
        lib: t.lib,
      ));
    } catch (e) {
      // 履歴は付随の記録。書けなくても取り込みは成功として扱う
      debugPrint('web history not saved: $e');
    }
  }

  String _describe(Object e) => ErrorDetails.compose(_shortReason(e), e);

  String _shortReason(Object e) {
    if (e is WebFetchError) {
      return e.status == 403
          ? 'HTTP 403（取得を拒否されました。ページを開き直してもう一度試してください）'
          : e.toString();
    }
    if (e is UnsupportedWebUrl) return e.toString();
    if (e is DioException) return e.message ?? 'network error';
    if (e is StateError) return e.message;
    return e.toString();
  }
}
