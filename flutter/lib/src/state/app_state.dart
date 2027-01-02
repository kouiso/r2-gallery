import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/foundation.dart';

import '../api/client.dart';
import '../diag/error_details.dart';
import '../diag/perf_log.dart';
import '../api/models.dart';
import '../config/baked.dart' as baked;
import '../grid/photos_chrome.dart';
import '../grid/media_kind.dart';
import '../grid/sort_mode.dart';
import '../offline/offline_store.dart';
import '../store/capture_access.dart';
import '../store/device_auth.dart';
import '../store/exit_log.dart';
import '../store/kv.dart';
import '../store/listing_cache.dart';
import '../store/lock_platform.dart';
import '../store/lock_policy.dart';
import '../store/pin.dart';
import '../transfer/net_policy.dart';
import '../transfer/net_state.dart';
import '../transfer/transfer_api.dart';
import '../transfer/transfer_platform.dart';
import '../transfer/transfer_queue.dart';
import '../upload/thumbs.dart';
import '../viewer/device_export.dart';
import '../webdl/cookies.dart';
import '../webdl/media_name.dart';
import '../webdl/web_fetcher.dart';
import '../webdl/web_transfer.dart';
import 'load_more_backoff.dart';
import 'write_guard.dart';
import 'pairing.dart';
import 'trash_ops.dart';

/// 端末の画面ロックの有無の問い合わせ結果。unknown は「確かめられなかった」で、
/// 無いとは扱わない（ロックを外したり抜け道を出したりしない）。
enum DeviceLockProbe { unknown, available, unavailable }

/// 接続状態とアプリ全体の導線を持つ状態。画面ツリーはこれを watch する。
class AppState extends ChangeNotifier {
  AppState({
    ApiClient? api,
    this.bakedEndpoint = baked.bakedEndpoint,
    this.bakedToken = baked.bakedToken,
    this.disableLock = baked.disableLockForTesting,
    this.disableCaptureProtection = baked.disableCaptureProtectionForTesting,
    DeviceAuth? deviceAuth,
    LockClock? clock,
    bool? isWeb,
    TransferPlatform? transferPlatform,
    OfflineStore? offline,
    ListingCache? listingCache,
    SecretKv? netSettings,
    ExternalBrowser? externalBrowser,
    this.netWaitLimit = const Duration(seconds: 3),
  })  : _netSettings = netSettings ?? const KvSecretKv(),
        api = api ?? ApiClient(),
        _offlineRoot = offline ?? OfflineStore(),
        listingCache = listingCache ?? ListingCache.platform(),
        externalBrowser = externalBrowser ?? PlatformExternalBrowser(),
        transferPlatform = transferPlatform ?? PlatformTransferBridge(),
        deviceAuth = deviceAuth ?? LocalDeviceAuth(),
        _clock = clock ?? PlatformLockClock(),
        _isWeb = isWeb ?? kIsWeb;

  final ApiClient api;

  /// 回線の設定の置き場。テストで読み書きの失敗を作る
  final SecretKv _netSettings;

  /// Wi‑Fi 限定の時に、最初の回線の知らせを待つ上限
  final Duration netWaitLimit;
  final String bakedEndpoint;
  final String bakedToken;

  /// 検証ビルド用に端末ロックを外す印。本番では R2_DISABLE_LOCK を渡さないので常に false。
  final bool disableLock;

  /// 検証ビルド用に画面撮影の保護だけを外す印。本番では R2_DISABLE_CAPTURE_PROTECTION を渡さないので常に false。
  final bool disableCaptureProtection;
  final DeviceAuth deviceAuth;
  final ExternalBrowser externalBrowser;
  final LockClock _clock;
  final bool _isWeb;

  /// 端末認証が使えず PIN だけで守る環境（web）。設定画面の出し分けに使う。
  bool get isWeb => _isWeb;

  /// 埋め込みの接続先で繋げなかった時に接続画面で理由を出すための印。
  bool bakedProbeFailed = false;

  // 起動を固まらせないための上限。KMP 版の PROBE_BUDGET_MS と同じ考え方。
  static const _bakedProbeBudget = Duration(seconds: 8);
  // 一部端末では認証可否の問い合わせが固まるので、起動を待たせない上限
  static const _authProbeBudget = Duration(seconds: 3);
  // 鍵ストアの読み出しなどが固まっても、読み込み中のまま止めない上限（KMP 版 INIT_BUDGET_MS）
  static const _initBudget = Duration(seconds: 20);

  /// 接続画面で「接続せずに取り込みだけ使う」を選んだ。保存はしない（KMP 版 browseOnly と同じ）。
  bool browseOnly = false;

  /// 起動やライブラリ取得の失敗。上部のバナーで理由と再試行を出す（黙って空の画面にしない）。
  String? startupError;

  /// ライブラリ一覧を取りに行っている最中か。空の一覧と「まだ来ていない」を見分けるため。
  bool librariesLoading = false;

  /// 今のライブラリ一覧が回線の答えか。控えから戻した時は false で、
  /// ロック解除や復帰の機会に取り直す（#24 作業A）。
  bool librariesFromNet = false;

  /// 回線の一覧を取れなかった最後の時刻。圏外のまま通知シェードなどで前面に戻るたびに
  /// 取りに行かないよう、復帰の取り直しだけこの時刻から間を空ける（解除・再試行は空けない）
  DateTime? _librariesFailedAt;
  static const _librariesRetryGap = Duration(seconds: 30);
  @visibleForTesting
  DateTime Function() nowForRetry = DateTime.now;

  /// 接続済みか、接続なしでの利用を選んだか。ロックや窓の保護はこの間ずっと効かせる。
  bool get sessionOpen => connected || browseOnly;

  bool loading = true;
  bool connected = false;
  bool locked = false;
  bool hasPin = false;

  /// 端末の画面ロックで守るか（既定ON。KMP版 deviceLockEnabled と同じ）。
  bool deviceLockEnabled = true;

  /// 端末の画面ロック/生体の問い合わせ結果。web では unavailable になる。
  DeviceLockProbe deviceLockProbe = DeviceLockProbe.unknown;

  /// 端末に使える画面ロック/生体があると確かめられたか。
  bool get deviceLockAvailable => deviceLockProbe == DeviceLockProbe.available;

  /// ロック画面で端末認証を試させるか。確かめられなかった時も試させる（無いと決めつけない）。
  bool get deviceUnlockOffered =>
      !_isWeb && deviceLockProbe != DeviceLockProbe.unavailable;

  int relockGraceMs = relockGraceDefaultMs;

  /// 画面キャプチャ保護の利用者設定。既定は ON。許可の無い利用者には切り替えさせない。
  bool captureProtectionEnabled = true;

  /// Cloudflare Access と Worker の両方を通った確認があるか。無い間は OFF を効かせない。
  bool captureAccessAllowed = false;
  int captureAccessExpiresAt = 0;
  bool captureAccessChecking = false;
  String? captureAccessError;
  String? _captureAccessToken;

  /// 許可を確かめ終えた接続と、確かめている最中の接続。世代の番号は接続の差し替えより
  /// 後に進む所があるので、番号ではなく接続そのもので見分ける。
  Connection? _captureAccessVerifiedOn;
  Connection? _captureAccessRefreshingOn;
  Object? _captureAccessCheck;
  Future<void> _captureWrites = Future<void>.value();
  Timer? _captureAccessExpiryTimer;

  /// 認証ダイアログ表示中。ダイアログが出す一時停止/復帰を「バックグラウンドに行った」と数えないための印。
  bool authenticating = false;
  Future<ClockReading>? _backgroundedAt;
  Future<void>? _foregroundRun;
  bool _backgroundedDuringExternal = false;
  bool _screenDetached = false;
  int _externalActivities = 0;

  List<Library> libraries = [];
  String? activeLib;

  /// 写真タブの並び順と選択ヘッダー。上のアプリバーと下の操作バーはシェルが描くので、
  /// 写真タブの中身とシェルの間をここでつなぐ。
  final PhotosChrome photosChrome = PhotosChrome();



  /// ネット取り込みのキュー。タブを離れても、PINでロックされても取り込みを続けるため、
  /// 画面ではなくここが持つ（KMP 版もキューは ViewModel 側にあった）。
  late final WebTransferQueue webQueue = WebTransferQueue(
    api: api,
    // 落とされても確定済みのパートから送る。Web 版は台帳が無いので一度に送る
    transferApi: kIsWeb ? null : ApiClientTransferApi(api),
    makeThumb: thumbFromFile,
    // 取得時の Cookie は送り先ごとに内蔵ブラウザから引き直す（別ホストへ漏らさない）
    fetcher: WebFetcher(cookieFor: webViewCookieFor),
    // アプリを消されても次の起動で続きから取り込めるよう、進み具合と一時ファイルを残す。
    // Web 版は内蔵ブラウザが無く取り込み自体を使わない
    ledger: kIsWeb ? null : const KvWebLedgerStore(),
    persistentStageDir: kIsWeb ? null : WebTransferQueue.defaultStageDir,
    connOf: () => api.conn,
    netReady: _netReady,
  );

  /// 転送を裏でも続けるサービスと回線の知らせ。
  final TransferPlatform transferPlatform;

  /// 端末に暗号化して置くオフライン保存。
  final OfflineStore _offlineRoot;

  /// API に安定した利用者 ID が無いため、同じ接続資格だけを同じ保存先とみなす。
  /// 資格情報そのものはファイル名・目録・ログへ残さない。
  String? get offlineAccountId {
    final c = api.conn;
    if (c == null) return null;
    return hash.sha256.convert(utf8.encode('${c.endpoint}\u0000${c.token}')).toString();
  }

  OfflineStore get offline =>
      _offlineRoot.forAccount(offlineAccountId ?? 'signed-out');

  bool get offlineAccessible => connected && !locked && api.conn != null;
  bool _offlineLibrariesKnown = false;
  int _libraryGeneration = 0;
  int _connectionIntent = 0;
  Future<void> _connectionWrites = Future<void>.value();

  // 旧保存の画面と取得中の認可一覧を、資格情報の永続化より先に閉じる。
  void _revokeConnection() {
    if (_transfersWired) transfers.pauseOfflineDownloads();
    ++_libraryGeneration;
    // 切断→別の接続先で繋ぎ直す時も、直前の送り先を見て未送信転送を止められるよう残す
    _lastEndpoint = api.conn?.endpoint ?? _lastEndpoint;
    _dropCaptureAccess();
    api.setConnection(null);
    connectionGen++;
    _offlineLibrariesKnown = false;
    connected = false;
    browseOnly = false;
    librariesLoading = false;
    libraries = [];
    librariesFromNet = false;
    _librariesFailedAt = null;
    activeLib = null;
    startupError = null;
    notifyListeners();
  }

  // 切替とログアウトが重なっても、古い資格の書込みが最後に残らないよう直列化する。
  Future<void> _persistConnection(Connection? next, {int? intent}) {
    final write = _connectionWrites.then((_) async {
      if (intent != null && intent != _connectionIntent) return;
      if (next == null) {
        try {
          await Kv.remove(Keys.endpoint);
        } finally {
          await Kv.remove(Keys.token);
        }
      } else {
        try {
          // 保存が途中で失敗しても、新endpointと古tokenの組合せを次回起動へ残さない。
          await Kv.remove(Keys.token);
          await Kv.set(Keys.endpoint, next.endpoint);
          await Kv.set(Keys.token, next.token);
        } finally {
          if (intent != null && intent != _connectionIntent) {
            await Kv.remove(Keys.endpoint);
            await Kv.remove(Keys.token);
          }
        }
      }
    });
    _connectionWrites = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }

  // 回線が無く一覧を確認できない起動では、同じ資格で以前保存した内容をローカル認証後に読む。
  // 一覧取得に成功した後は、その一覧から外れたライブラリを見せない。
  bool canReadOffline(String lib) => offlineAccessible &&
      (!_offlineLibrariesKnown || libraries.any((l) => l.id == lib));

  /// 目録を読んだ接続の世代。接続先が変わると保存先も変わるので、世代ごとに読み直す。
  int _primedOfflineConnection = -1;

  // 目録は接続ごとに分かれている。繋ぎ直した時に読み直さないと、
  // 保存済みの項目が未保存のまま出る。読み終えたら isOffline の答えが変わるので通知する
  void _primeOfflineManifest() {
    final gen = connectionGen;
    if (gen == _primedOfflineConnection) return;
    _primedOfflineConnection = gen;
    unawaited(offline.count().then((_) {
      if (gen == connectionGen) notifyListeners();
    }, onError: (Object _) => debugPrint('offline manifest unavailable')));
  }

  /// 一覧の先頭ページの控え。起動直後に回線を待たず最初の写真を出すため。
  final ListingCache listingCache;

  /// アップロードとオフライン保存のキュー。画面ではなくここが持ち、ロック中も裏で続ける。
  late final TransferQueue transfers = TransferQueue(
    api: ApiClientTransferApi(api),
    offline: _offlineRoot,
    requireDownloadAccount: true,
    canUseOfflineAccount: (id, lib) =>
        id != null && id == offlineAccountId && connected && api.conn != null &&
        (!_offlineLibrariesKnown || libraries.any((l) => l.id == lib)),
    makeThumb: thumbFromFile,
    configured: () => api.conn != null,
    connOf: () => api.conn,
    netReady: _netReady,
  );

  // 写真タブは IndexedStack で生き続けて一覧を持ち続ける。ゴミ箱から戻すなど写真タブの外で中身が
  // 変わった時に知らせんと、戻した写真がアプリを開き直すまで写真タブに出ない
  /// 前面へ戻り、ロック判定が終わった直後に1回だけ立つ。一覧の署名URL差し替えは
  /// これに乗せる（#24 作業B）。
  final StreamController<void> _resumed = StreamController<void>.broadcast();

  /// 前面へ戻ってロック判定が済んだ合図。画面はこれに乗って期限切れURLを差し替える。
  Stream<void> get resumed => _resumed.stream;

  // ロック中に戻った時も流す。長く裏にいた後はふつうロックが掛かるので、ロック中に止めると
  // 一番要る場面で差し替えが走らない。一覧は Offstage で残り、画面はロックが覆うので、
  // ライブラリの先読みと同じく裏で URL を取り直してよい（#24 詳細設計の端の場合「ロック中に戻った」）
  void _emitResumed() {
    if (sessionOpen && !_resumed.isClosed) _resumed.add(null);
  }

  final StreamController<String> _contentChanged =
      StreamController<String>.broadcast();

  /// 写真タブの外で中身が変わったライブラリ。
  Stream<String> get contentChanged => _contentChanged.stream;

  void markContentChanged(String lib) => _contentChanged.add(lib);

  bool _transfersWired = false;
  bool _keepAlive = false;
  StreamSubscription<NetState>? _onlineSub;
  int _keepAliveWaiting = 0;
  bool _foreground = true;
  bool _disposed = false;

  // ---------- 回線の条件（#27） ----------

  TransferNetPolicy netPolicy = const TransferNetPolicy();
  Future<void>? _netPolicyLoad;
  Future<void>? _netLoad;
  bool _netOpen = false;
  final Completer<void> _firstNet = Completer<void>();

  // キューが始めようとした時に読み込みも起こす。配線より先に積まれた行が止まったままにならないように
  bool _netReady() {
    if (!_netOpen) unawaited(_loadNet());
    return _netOpen;
  }

  Future<void> loadNetPolicy() => _netPolicyLoad ??= () async {
        Future<bool> read(String key) async {
          try {
            return await _netSettings.get(key) == '1';
          } catch (e) {
            debugPrint('network setting not read: $e');
            return false;
          }
        }

        final up = await read(Keys.uploadWifiOnly);
        final down = await read(Keys.downloadWifiOnly);
        if (_disposed) return;
        netPolicy = TransferNetPolicy(
            uploadWifiOnly: up, downloadWifiOnly: down);
        notifyListeners();
      }();

  Future<void> _netWrites = Future<void>.value();

  /// 戻り値は保存できたか。失敗してもこの起動の間は効かせる
  Future<bool> setUploadWifiOnly(bool v) => _saveNetPolicy(
      Keys.uploadWifiOnly,
      v,
      (p) => TransferNetPolicy(
          uploadWifiOnly: v, downloadWifiOnly: p.downloadWifiOnly));

  Future<bool> setDownloadWifiOnly(bool v) => _saveNetPolicy(
      Keys.downloadWifiOnly,
      v,
      (p) => TransferNetPolicy(
          uploadWifiOnly: p.uploadWifiOnly, downloadWifiOnly: v));

  Future<bool> _saveNetPolicy(String key, bool v,
      TransferNetPolicy Function(TransferNetPolicy) next) async {
    // 読み込みが後から終わって、選んだ値を古い値で上書きしないように
    await loadNetPolicy();
    netPolicy = next(netPolicy);
    // 配線前はキューがまだ無い。配線する時にこの値を渡す
    if (_netLoad != null) {
      transfers.setPolicy(netPolicy);
      webQueue.setPolicy(netPolicy);
    }
    notifyListeners();
    // 続けて切り替えた時に、古い値が後から書かれないように順に書く
    final write =
        _netWrites.then((_) => _netSettings.set(key, v ? '1' : '0'));
    _netWrites = write.then<void>((_) {}, onError: (Object _) {});
    try {
      await write;
      return true;
    } catch (e) {
      debugPrint('network setting not saved: $e');
      return false;
    }
  }

  Future<void> _loadNet() => _netLoad ??= _openNet();

  Future<void> _openNet() async {
    if (_disposed) return;
    void seen() {
      if (!_firstNet.isCompleted) _firstNet.complete();
    }

    // 知らせの無い環境（Web など）は流れがすぐ閉じるので、待たずに進む
    // ここで失敗したまま抜けると、門が開かず転送が1件も始まらない
    try {
      _onlineSub = transferPlatform.network.listen((s) {
        transfers.setNetwork(s);
        webQueue.setNetwork(s);
        seen();
      }, onDone: seen);
    } catch (e) {
      debugPrint('connectivity feed unavailable: $e');
      seen();
    }
    await loadNetPolicy();
    if (_disposed) return;
    // 知らせの前の回線は Wi‑Fi 扱いなので、Wi‑Fi 限定の行がモバイル回線で始まり得る
    if ((netPolicy.uploadWifiOnly || netPolicy.downloadWifiOnly) &&
        !_firstNet.isCompleted) {
      await _firstNet.future.timeout(netWaitLimit, onTimeout: () {});
    }
    if (_disposed) return;
    transfers.setPolicy(netPolicy);
    webQueue.setPolicy(netPolicy);
    _netOpen = true;
    transfers.wake();
    webQueue.wake();
  }

  /// 前回の起動で残った転送を戻し、回線とサービスの見張りを始める。何度呼んでも1回だけ。
  void _wireTransfers() {
    if (_transfersWired) return;
    _transfersWired = true;
    transfers.addListener(_syncKeepAlive);
    webQueue.addListener(_syncKeepAlive);
    transfers.setForeground(_foreground);
    webQueue.setForeground(_foreground);
    unawaited(_loadNet());
    unawaited(transfers.restore());
    unawaited(webQueue.restore());
    // 目録を先に読み、一覧で「保存済み」を同期で引けるようにする
    unawaited(offline.count().then((_) => notifyListeners(),
        onError: (Object _) => debugPrint('offline manifest unavailable')));
  }

  void _syncKeepAlive() {
    final want = transfers.hasActiveWork || webQueue.activeCount > 0;
    // 通知の「Wi‑Fi を待っています」は、何も動いていない時だけ出す
    final waiting =
        !want || transfers.hasRunningWork || webQueue.hasRunningWork
            ? 0
            : transfers.waitingCount + webQueue.waitingCount;
    if (want != _keepAlive) {
      _keepAlive = want;
      _keepAliveWaiting = waiting;
      unawaited(transferPlatform.setKeepAlive(want, waiting: waiting));
    } else if (want && waiting != _keepAliveWaiting) {
      // 裏からサービスを起動し直すと OS に拒まれ得るので、通知だけを差し替える
      _keepAliveWaiting = waiting;
      unawaited(transferPlatform.updateKeepAlive(waiting: waiting));
    }
  }

  // PIN ロック中の早期 return より前で呼ぶ。ロック中に裏へ回っても回線の判定は要る
  void _setForeground(bool v) {
    _foreground = v;
    if (!_transfersWired) return;
    transfers.setForeground(v);
    webQueue.setForeground(v);
    // Android の時間切れでサービスだけが止まることがあるので張り直す。張ってあっても害は無い
    if (v && _keepAlive) {
      unawaited(
          transferPlatform.setKeepAlive(true, waiting: _keepAliveWaiting));
    }
  }

  /// 失敗した転送を積み直し、待ちを解く（接続・ロック解除・アプリへの復帰の後。KMP 版と同じ）。
  void _kickTransfers() {
    if (!_transfersWired) return;
    transfers.retryAllFailed();
    transfers.wake();
    // ネット取り込みの失敗も同じく積み直す。戻せない行（形式・URL）は retry 側が弾く
    for (final t in webQueue.tasks) {
      if (t.status == WebTaskStatus.error) webQueue.retry(t.id);
    }
    webQueue.wake();
  }

  /// オフライン保存を出せる環境か（暗号化して端末に置ける時だけ）。
  bool get offlineSupported => OfflineStore.supported;

  /// 選んだ写真・動画をオフライン保存に積む。積んだ件数を返す（保存済み・積み済みは数えない）。
  Future<int> saveOffline(String fallbackLib, List<MediaItem> items) async {
    if (!offlineSupported) return 0;
    if (!offlineAccessible ||
        items.any((it) => !canReadOffline(it.lib ?? fallbackLib))) {
      throw const ApiError(403, '接続とロック解除を確認してください');
    }
    _wireTransfers();
    return (await transfers.enqueueDownloads(fallbackLib, items,
        targetStore: offline)).length;
  }

  /// 端末にオフライン保存済みか。目録を読む前は false。
  bool isOffline(String lib, String key) =>
      canReadOffline(lib) && offline.hasCached(lib, key);

  bool isOfflinePending(String lib, String key) => canReadOffline(lib) &&
      transfers.tasks.any((t) => t.kind == 'down' && t.lib == lib &&
          t.itemKey == key && !t.finished && t.offlineAccountId == offlineAccountId);

  /// オフライン保存した中身を復号して返す（回線なしで見る用）。無ければ null。
  Future<Uint8List?> offlineBytes(String lib, String key) async {
    if (!canReadOffline(lib)) return null;
    final store = offline;
    final bytes = await store.readBytes(lib, key);
    if (!canReadOffline(lib) || store.accountId != offlineAccountId) return null;
    return bytes;
  }

  Future<void> removeOffline(String lib, String key) async {
    if (!canReadOffline(lib)) throw const ApiError(403, '接続とロック解除を確認してください');
    await offline.remove(lib, key);
  }

  /// アップロードしてよい保存先か。読み取り専用や見つからないライブラリには積まない。
  /// 判定は #145 の書き込みガードと同じもの（未接続・一覧に無い・読み取り専用を止める）。
  bool canUploadTo(String? lib) => writeBlock(lib, WriteAction.upload) == null;

  /// 選んだファイルをアップロードに積む。書き込めない保存先なら積まずに 0 を返す。
  /// [albumId] はアップロード時に選んだ入れ先（#102）。
  Future<int> upload(String lib, List<UploadSource> sources,
      {String? albumId}) async {
    if (!canUploadTo(lib)) return 0;
    // キューへの唯一の入口。一覧に出ない形式はここで止める（確認シートが先に分けるが、
    // ほかの道から来た分もキューへ入れない）
    final listed =
        sources.where((s) => isListedUpload(s.name, s.mime)).toList();
    if (listed.isEmpty) return 0;
    _wireTransfers();
    return (await transfers.enqueueUploads(lib, listed, albumId: albumId))
        .length;
  }

  /// 起動時の復元。ペアリングリンクの処理など、保存した接続が戻ってからでないと
  /// 判定を誤る処理はこれを待つ。init を呼んでいなければ null
  Future<void>? get ready => _inited;
  Future<void>? _inited;

  Future<void> init() => _inited ??= _init();

  Future<void> _init() async {
    startupError = null;
    try {
      await _initOnce().timeout(_initBudget);
    } on TimeoutException {
      startupError = '初期化がタイムアウトしました';
    } on Object catch (e) {
      startupError = describeStartupError(e);
    }
    // 前回の起動で残った転送を戻す。起動に失敗しても、台帳の行は接続後に動き出す
    _wireTransfers();
    // 前回までの終了理由を端末に残す。起動を待たせない（#1 作業1）
    unawaited(ExitLog.instance.collect());
    loading = false;
    notifyListeners();
  }

  Future<void> _initOnce() async {
    final intent = _connectionIntent;
    // 旧PINの移行判定は hasPin 済みでないと発火しないので、PIN の有無だけ先に読む。
    // 残り3つは互いに依存しないので並べる。起動の待ちは一番遅い1本分だけになる（#24 作業A）
    hasPin = await PinLock.hasPin();
    final (ep, tk, _) = await (
      Kv.get(Keys.endpoint),
      Kv.get(Keys.token),
      _loadLockSettings(),
    ).wait;
    // 作業Dで起動の待ちを区間に分けて測るため、読み出しが終わった時刻をここに残す
    PerfLog.mark('init.read');
    if (intent != _connectionIntent) return;
    if (ep != null && tk != null) {
      api.setConnection(Connection(ep, tk));
      _lastEndpoint = ep;
      connected = true;
      locked = _gateAtStart;
      // 前回見えた一覧を先に戻す。回線の答えが遅くても解除後すぐ出せる（#24 作業A）
      await _restoreLibrarySnapshot(ep);
      // 一覧のメタ情報を取るだけで、画面はロックが塞ぐ。PIN 入力中に取り終えておけば解除後すぐ出せる
      _loadLibraries();
    } else if (bakedEndpoint.isNotEmpty && bakedToken.isNotEmpty) {
      await _connectBaked();
    }
  }

  /// 起動失敗バナーの「再試行」。繋がっていれば一覧だけ取り直す（ロックし直さない）。
  Future<void> retryStartup() async {
    startupError = null;
    if (connected) {
      notifyListeners();
      await _loadLibraries();
      return;
    }
    loading = true;
    notifyListeners();
    // 再試行なので前の復元を待っていても意味がない。もう一度取り直す
    _inited = null;
    await init();
  }

  void dismissStartupError() {
    startupError = null;
    notifyListeners();
  }

  /// 接続画面の「接続せずに取り込みだけ使う」。接続画面から動けない行き止まりを作らない。
  /// 端末の取り込み履歴が見えるので、ロックが効く端末ではここでも一度ロックを通す。
  void skipConnect() {
    browseOnly = true;
    _backgroundedAt = null;
    locked = canLock && _gateAtStart;
    notifyListeners();
  }

  /// 取り込みだけ使っている所から接続画面へ戻る。
  void leaveBrowseOnly() {
    browseOnly = false;
    notifyListeners();
  }

  /// 接続先を差し替えた回数。同じライブラリ id の別の接続先でも画面の一覧・選択を作り直す合図に使う
  int connectionGen = 0;

  /// 最後に実際に繋がっていた送り先。切断で接続が null になった後も残し、
  /// 別の接続先へ繋ぎ直した時に残った転送を新しい送り先へ誤送せんよう比べる
  String? _lastEndpoint;

  /// 送り先が変わる時に呼ぶ。前の送り先へ向けて積んだ転送・取り込みを止め、旧接続先の一覧を捨てる。
  /// 比べる相手は今の接続、無ければ最後に繋がっていた送り先（切断→別の接続先でも漏れないため）。
  /// 行は取り消さず一時停止に留める。退避したファイルも残り、同じ送り先へ戻れば続きから送れる
  void _pauseUnsentIfSwitching(String endpoint) {
    final staleTo = api.conn?.endpoint ?? _lastEndpoint;
    if (staleTo == null || isSameEndpoint(staleTo, endpoint)) return;
    transfers.pauseUnsent();
    webQueue.pauseUnsent();
    // 旧接続先の一覧・選択を新しい接続先のものとして見せない。取得に失敗しても残らない
    libraries = [];
    activeLib = null;
  }

  // connect / tryConnect / saveConnection で入力の確かめ方と文言を揃える
  ({String endpoint, String token})? _validInput(
      String endpoint, String token, void Function(String) onError) {
    final input = normalizeConnectInput(endpoint, token);
    if (input != null) return input;
    final ep = endpoint.trim();
    onError(ep.contains('://') && !ep.startsWith('https://')
        ? 'エンドポイントは https:// で始めてください'
        : connectFailedMessage);
    return null;
  }

  Future<void> _applyConnection(String endpoint, String token) async {
    // 保存の待ちに入る前に窓の保護を戻すため、差し替えより先に消して知らせる
    _dropCaptureAccess();
    notifyListeners();
    _pauseUnsentIfSwitching(endpoint);
    api.setConnection(Connection(endpoint, token));
    _lastEndpoint = endpoint;
    await Kv.set(Keys.endpoint, endpoint);
    await Kv.set(Keys.token, token);
    connected = true;
    browseOnly = false;
    bakedProbeFailed = false;
    startupError = null;
    // 同じライブラリ id でも中身は別の接続先のもの。先に上げて、通知で画面が古い一覧を使い続けないようにする
    connectionGen++;
    notifyListeners();
    await _loadLibraries();
  }

  // 確かめてから差し替えるまでの間に別の接続が割り込まんよう、接続の確かめと適用は1本に並べる
  Future<void>? _connectLock;

  Future<T> _connectSerial<T>(Future<T> Function() body) async {
    final prev = _connectLock;
    final done = Completer<void>();
    _connectLock = done.future;
    try {
      if (prev != null) await prev;
      return await body();
    } finally {
      done.complete();
    }
  }

  Future<String?> connect(String endpoint, String token) =>
      _connectSerial(() => _connectNow(endpoint, token));

  Future<String?> _connectNow(String endpoint, String token) async {
    String? err;
    final input = _validInput(endpoint, token, (e) => err = e);
    if (input == null) return err;
    // 転送は送るたびに今の接続を読むので、送り先が変わると待機中の物が新しい送り先へ漏れる。
    // saveConnection と同じく未送信が残る切り替えは断る（ペアリングリンクもここを通る）
    final cur = api.conn;
    if (cur != null &&
        !isSameEndpoint(cur.endpoint, input.endpoint) &&
        hasUnsentTransfers) {
      return unsentTransfersMessage;
    }
    final intent = ++_connectionIntent;
    final ok = await api
        .probe(input.endpoint, input.token)
        .timeout(_bakedProbeBudget, onTimeout: () => false);
    if (!ok || intent != _connectionIntent) return connectFailedMessage;
    _pauseUnsentIfSwitching(input.endpoint);
    _revokeConnection();
    if (intent != _connectionIntent) return connectFailedMessage;
    final next = Connection(input.endpoint, input.token);
    try {
      await _persistConnection(next, intent: intent);
    } on Object {
      return connectFailedMessage;
    }
    if (intent != _connectionIntent) return connectFailedMessage;
    api.setConnection(next);
    // 一覧の控えは _lastEndpoint が無いと書かれない。繋いだ所で必ず入れる
    _lastEndpoint = next.endpoint;
    connected = true;
    bakedProbeFailed = false;
    notifyListeners();
    await _loadLibraries();
    return intent == _connectionIntent && identical(api.conn, next) && connected
        ? null : connectFailedMessage;
  }

  /// 接続先の変更画面の保存。connect と違い、届かない／トークンが違うを区別した理由を返す。
  /// 確かめて成功した時だけ接続を差し替え、失敗では今の接続にも保存値にも触れない。
  Future<String?> saveConnection(String endpoint, String token) =>
      _connectSerial(() => _saveConnectionNow(endpoint, token));

  Future<String?> _saveConnectionNow(String endpoint, String token) async {
    String? err;
    final input = _validInput(endpoint, token, (e) => err = e);
    if (input == null) return err;
    // 転送は送るたびに今の接続を読むので、切り替えると A に向けて積んだものが B へ送られる。
    // 同じ送り先（トークンの差し替えだけ）なら変わらないので止めない。パスが違えば同じホストでも別物
    final cur = api.conn;
    if (cur != null &&
        !isSameEndpoint(cur.endpoint, input.endpoint) &&
        hasUnsentTransfers) {
      return unsentTransfersMessage;
    }
    final r = await api
        .probeOutcome(input.endpoint, input.token)
        .timeout(_bakedProbeBudget, onTimeout: () => ProbeOutcome.unreachable);
    if (!r.success) return _probeReason(r);
    await _applyConnection(input.endpoint, input.token);
    return null;
  }

  static const unsentTransfersMessage =
      '送り終えていない転送があります。終わるのを待つか、転送の一覧から消してから切り替えてください。';

  /// まだ送る可能性のある転送の行があるか。失敗の行も接続のたびに自動で再試行されるので数える。
  /// ネット取り込みも同じ接続へ上げるので含める。
  bool get hasUnsentTransfers =>
      transfers.tasks.any((t) =>
          t.status != TransferStatus.done &&
          t.status != TransferStatus.cancelled) ||
      webQueue.tasks.any((t) =>
          t.status != WebTaskStatus.done &&
          t.status != WebTaskStatus.cancelled);

  String _probeReason(ProbeOutcome r) => r.tokenRejected
      ? 'トークンが違います。確認してください。'
      : '接続先に届きません。URLとネットワークを確認してください。';

  /// 接続先を保存せずに試す。今の接続・保存済みの値には一切触れない。
  /// 返す文字列は失敗の理由、成功なら null（件数は取れた時だけ）。
  Future<({String? error, int? libraryCount})> tryConnect(
      String endpoint, String token) async {
    String? err;
    final input = _validInput(endpoint, token, (e) => err = e);
    if (input == null) return (error: err, libraryCount: null);
    final r = await api
        .probeOutcome(input.endpoint, input.token)
        .timeout(_bakedProbeBudget, onTimeout: () => ProbeOutcome.unreachable);
    if (r.success) return (error: null, libraryCount: r.libraryCount);
    return (error: _probeReason(r), libraryCount: null);
  }

  Future<void> _connectBaked() async {
    final intent = _connectionIntent;
    final ok = await api
        .probe(bakedEndpoint, bakedToken)
        .timeout(_bakedProbeBudget, onTimeout: () => false);
    // 確かめている間にペアリングリンクや手入力で繋いだなら、そちらを優先して上書きしない
    if (connected || intent != _connectionIntent) return;
    if (!ok) {
      // 失敗時は保存せず接続画面へ。次回起動でまた埋め込み値を試せるようにしておく
      bakedProbeFailed = true;
      return;
    }
    final next = Connection(bakedEndpoint, bakedToken);
    await _persistConnection(next, intent: intent);
    if (connected || intent != _connectionIntent) return;
    api.setConnection(next);
    // 焼き込みの初回接続でも控えが書かれるよう、保存済み接続の起動と同じく覚える
    _lastEndpoint = next.endpoint;
    connected = true;
    locked = _gateAtStart;
    _loadLibraries();
  }

  bool get _gateAtStart => shouldGateAtStart(
      hasPin: hasPin, deviceLockEnabled: deviceLockEnabled, isWeb: _isWeb);

  Future<void> _loadLockSettings() async {
    deviceLockEnabled =
        !disableLock && await LockSettings.deviceLockEnabled();
    relockGraceMs = await LockSettings.relockGraceMs();
    await ErrorDetails.load();
    await _loadCaptureSettings();
    await refreshDeviceLockAvailable();
  }

  /// 画面ロックは端末設定で後から付け外しされるので、使う度に調べ直す。
  /// 時間切れや端末側のエラーでは「無い」にせず、前に使えたならそのまま、そうでなければ unknown にする。
  Future<void> refreshDeviceLockAvailable() async {
    final prev = deviceLockProbe;
    DeviceLockProbe next;
    // 照会が実際に成功したか。キャッシュされた「前に使えた」だけでは
    // PIN の消去を許さない（消した後に端末認証が本当に使えないと入れなくなる）
    var probed = false;
    try {
      final ok = await deviceAuth.isAvailable().timeout(_authProbeBudget);
      next = ok ? DeviceLockProbe.available : DeviceLockProbe.unavailable;
      probed = true;
    } on Exception catch (e) {
      debugPrint('device lock probe failed: $e');
      next = prev == DeviceLockProbe.available
          ? DeviceLockProbe.available
          : DeviceLockProbe.unknown;
    }
    if (next != prev) {
      deviceLockProbe = next;
      notifyListeners();
    }
    // 旧PIN利用者の移行（#29）: 今回の照会で端末認証が使えると確かめられ、
    // 画面ロックで守る設定が残っている時だけ保存値を消す。
    // 確かめられない間は残す — 消してしまうと利用者が入れなくなる
    if (probed &&
        deviceLockProbe == DeviceLockProbe.available &&
        deviceLockEnabled &&
        !_isWeb &&
        hasPin) {
      try {
        await PinLock.removePin();
        hasPin = false;
        notifyListeners();
      } on Exception catch (e) {
        debugPrint('pin migration failed: $e');
        // 途中まで消えた可能性があるので保存値に合わせる。
        // ハッシュが消えていれば PIN はもう検証できず、残っていればまだ使える
        try {
          hasPin = await PinLock.hasPin();
          notifyListeners();
        } on Exception {
          // 読めなければ現状維持。次の照会でまた確かめる
        }
      }
    }
  }

  /// r2g://setup のリンクが運ぶ接続先とトークンを読む。tools/pairing-url.mjs と KMP 版が作る
  /// `?e=<endpoint>#<token>` 形式と、以前の Flutter 版の `?endpoint=..&token=..` の両方を受ける。
  /// 読めないリンクは null（呼ぶ側は無視してよい）。
  ({String endpoint, String token})? pairingParams(Uri uri) {
    final p = parsePairingString(uri.toString());
    if (p != null) return (endpoint: p.endpoint, token: p.token);
    final ep = uri.queryParameters['endpoint'];
    final tk = uri.queryParameters['token'];
    if (ep == null || tk == null) return null;
    return (endpoint: ep, token: tk);
  }

  /// リンクが、今の接続とは別の送り先を指すか。切り替える前に確認を取るかどうかの判定で、
  /// 未接続（初回ペアリング）・同じ送り先・読めないリンクは false（確認なしでよい）。
  /// トークンの差し替えだけなら同じ送り先なので、パスまで見て比べる
  bool pairingNeedsConfirm(Uri uri) {
    final p = pairingParams(uri);
    final cur = api.conn;
    if (p == null || cur == null) return false;
    return !isSameEndpoint(cur.endpoint, p.endpoint);
  }

  /// r2g://setup ペアリングリンクからの接続。
  /// 読めないリンクは無視する（落とさない）。別の送り先への切り替えに見えるリンクを
  /// ここへ直接渡すと確認なしで切り替わるので、UI 側は先に [pairingNeedsConfirm] で確かめる
  Future<bool> connectFromUri(Uri uri) async {
    final p = pairingParams(uri);
    if (p == null) return false;
    final err = await connect(p.endpoint, p.token);
    return err == null;
  }

  Future<void> disconnect() async {
    ++_connectionIntent;
    _revokeConnection();
    // 接続を外した後も前の接続先の一覧が端末に残り続けないよう、控えも捨てる。
    // 後片付けを待たずに画面だけは即座に未接続へ戻す。
    unawaited(listingCache.clear());
    unawaited(Kv.remove(Keys.libraries));
    await _persistConnection(null);
  }

  Future<void> _loadLibraries() async {
    final connection = api.conn;
    if (connection == null) return;
    _primeOfflineManifest();
    refreshCaptureAccessIfNeeded();
    final generation = ++_libraryGeneration;
    bool current() => generation == _libraryGeneration &&
        identical(connection, api.conn) && connected;
    librariesLoading = true;
    notifyListeners();
    try {
      final loaded = await api.libraries();
      if (!current()) return;
      final saved = activeLib ?? await Kv.get(Keys.library);
      if (!current()) return;
      libraries = loaded;
      librariesFromNet = true;
      _librariesFailedAt = null;
      PerfLog.mark('libs.net', {'n': loaded.length});
      _offlineLibrariesKnown = true;
      activeLib = loaded.any((l) => l.id == saved)
          ? saved
          : (loaded.isNotEmpty ? loaded.first.id : null);
      startupError = null;
      unawaited(_saveLibrarySnapshot());
    } on Object catch (e) {
      if (!current()) return;
      _librariesFailedAt = nowForRetry();
      if (libraries.isEmpty) {
        startupError = 'ライブラリを取得できませんでした（${describeStartupError(e)}）';
      }
    } finally {
      if (current()) {
        librariesLoading = false;
        _kickTransfers();
        notifyListeners();
      }
    }
  }

  /// 最後に見えた一覧を接続先ごとに端末へ控える。次の起動で回線を待たずに出すため（#24 作業A）。
  Future<void> _saveLibrarySnapshot() async {
    final ep = _lastEndpoint;
    if (ep == null || !connected) return;
    try {
      await Kv.set(
          Keys.libraries,
          jsonEncode({
            'v': 1,
            'endpoint': ep,
            'activeLib': activeLib,
            'libraries': libraries.map((l) => l.toJson()).toList(),
          }));
    } on Object catch (e) {
      debugPrint('library snapshot save failed: $e');
    }
  }

  /// 控えは同じ接続先の時だけ戻す。壊れた控えは黙って捨て、回線の答えを待つ。
  Future<void> _restoreLibrarySnapshot(String endpoint) async {
    try {
      final raw = await Kv.get(Keys.libraries);
      if (raw == null) return;
      final j = jsonDecode(raw);
      // 形の違う控え（v が 1 でない）は読み違えるので使わず、回線の答えを待つ
      if (j is! Map || j['v'] != 1 || j['endpoint'] != endpoint) return;
      final libs = (j['libraries'] as List?)
              ?.whereType<Map>()
              .map((m) => Library.fromJson(Map<String, dynamic>.from(m)))
              .toList() ??
          const <Library>[];
      if (libs.isEmpty) return;
      libraries = libs;
      // 選ばれていたライブラリは永続キーを優先し、一覧に無ければ先頭に寄せる
      final savedActive = await Kv.get(Keys.library) ?? j['activeLib'] as String?;
      activeLib =
          libs.any((l) => l.id == savedActive) ? savedActive : libs.first.id;
      PerfLog.mark('libs.cached', {'n': libs.length});
    } on Object catch (e) {
      debugPrint('library snapshot restore failed: $e');
    }
  }

  void setLib(String id) {
    activeLib = id;
    notifyListeners();
    Kv.set(Keys.library, id);
  }

  void unlock() {
    locked = false;
    _backgroundedAt = null;
    notifyListeners();
    _refetchLibrariesIfStale();
  }

  /// ロック中の先読みが通っていれば取り直さない。控えだけで起動した時は回線の一覧を取り直す。
  /// 控えがある時は、取得中に頼み直すと世代が進んで先の答えが捨てられ同じ要求が2本飛ぶので重ねない
  /// （失敗したら次の復帰で取り直す）。一覧が全く無い時は、固まった要求を待つと
  /// 何分も何も出せないので、重ねてでも頼み直す。
  void _refetchLibrariesIfStale({bool throttle = false}) {
    final stale = libraries.isEmpty || activeLib == null || !librariesFromNet;
    if (!stale) return;
    final failedAt = _librariesFailedAt;
    if (throttle &&
        failedAt != null &&
        nowForRetry().difference(failedAt) < _librariesRetryGap) {
      return;
    }
    if (libraries.isNotEmpty && librariesLoading) return;
    _loadLibraries();
  }

  /// 端末の画面ロックで解除する。成功したらロックを外す。
  /// 問い合わせが固まっただけの端末でも解除できるよう、無いと確かめられた時以外は認証を出す。
  Future<bool> deviceUnlock() async {
    await refreshDeviceLockAvailable();
    if (!deviceUnlockOffered) return false;
    authenticating = true;
    try {
      final ok = await deviceAuth.verify('ロック解除');
      if (ok) unlock();
      return ok;
    } finally {
      authenticating = false;
    }
  }

  bool get canLock => canLockNow(
      hasPin: hasPin,
      deviceLockEnabled: deviceLockEnabled,
      deviceAvailable: deviceUnlockOffered);

  /// 窓を保護するか（Android の FLAG_SECURE）。画面撮影の保護はロックを使わない
  /// 利用者へも既定で効かせる。OFF にできるのは Access で許可された端末だけ。
  bool get wantsSecureWindow =>
      (locked || sessionOpen) && captureProtectionEffective;

  /// 期限切れの確認は残っていても許可として扱わない。表示も効果も即座に保護 ON へ戻す。
  /// 別の接続先で得た許可も、今の接続先で確かめ終わるまでは効かせない。
  bool get captureAccessActive =>
      captureAccessAllowed &&
      identical(_captureAccessVerifiedOn, api.conn) &&
      captureAccessExpiresAt > DateTime.now().millisecondsSinceEpoch;

  /// 許可が無い・期限切れの時は常に保護 ON。OFF は許可済みの利用者の端末だけで効く。
  bool get captureProtectionEffective =>
      !disableCaptureProtection &&
      (!captureAccessActive || captureProtectionEnabled);

  Future<void> _loadCaptureSettings() async {
    final intent = _connectionIntent;
    final protection = await Kv.get(Keys.captureProtection);
    final permit = await Kv.get(Keys.captureAccessToken);
    final expiresAt =
        int.tryParse(await Kv.get(Keys.captureAccessExpiresAt) ?? '') ?? 0;
    // 読んでいる間に別の接続先へ繋いだなら、前の接続先の証しと OFF を戻さない
    if (intent != _connectionIntent) return;
    final usable =
        permit != null && expiresAt > DateTime.now().millisecondsSinceEpoch;
    if (!usable && (permit != null || protection != null)) {
      // 閉じている間に期限が切れた OFF を、次の許可へ持ち越さないため
      await _clearCaptureAccess();
      return;
    }
    captureProtectionEnabled = protection != '0';
    _captureAccessToken = usable ? permit : null;
    captureAccessExpiresAt = usable ? expiresAt : 0;
    // 前回の起動での許可は、接続した後に Worker が認めるまで効かせない
    captureAccessAllowed = false;
  }

  /// 前面に置いたままでも期限の境界で再描画し、OFF のまま残らないようにする。
  void _scheduleCaptureAccessExpiry() {
    _captureAccessExpiryTimer?.cancel();
    _captureAccessExpiryTimer = null;
    if (!captureAccessAllowed) return;
    final remaining =
        captureAccessExpiresAt - DateTime.now().millisecondsSinceEpoch;
    if (remaining <= 0) return;
    _captureAccessExpiryTimer = Timer(Duration(milliseconds: remaining), () {
      _captureAccessExpiryTimer = null;
      if (_disposed) return;
      if (captureAccessActive) {
        _scheduleCaptureAccessExpiry();
        return;
      }
      unawaited(_clearCaptureAccess().then((_) {
        if (!_disposed) notifyListeners();
      }));
    });
  }

  /// Cloudflare Access の確認入口。Worker 側で Access JWT を確かめた後、用途を絞った証しをアプリのリンクへ返す。
  String? get captureAccessLoginUrl {
    final endpoint = api.conn?.endpoint;
    if (endpoint == null) return null;
    return '$endpoint/access/capture-policy';
  }

  /// Access の確認を端末のブラウザで始める。埋め込み WebView だと IdP に断られることがある。
  Future<bool> openCaptureAccess() async {
    final url = captureAccessLoginUrl;
    if (_isWeb || url == null) return false;
    captureAccessError = null;
    notifyListeners();
    final random = Random.secure();
    final state = base64UrlEncode(
      List<int>.generate(32, (_) => random.nextInt(256)),
    ).replaceAll('=', '');
    await Kv.set(Keys.captureAccessPendingState, state);
    final stateHash = hash.sha256.convert(utf8.encode(state)).toString();
    final joiner = url.contains('?') ? '&' : '?';
    final ok = await externalBrowser.open('$url${joiner}state_hash=$stateHash');
    if (!ok) {
      captureAccessError = 'ブラウザを開けませんでした';
      notifyListeners();
    }
    return ok;
  }

  bool isCaptureAccessLink(Uri u) =>
      u.scheme == 'r2g' && u.host == 'capture-access';

  /// Worker のリダイレクトで戻った証しを、設定を出す前にもう一度 Worker で確かめる。
  Future<void> onCaptureAccessLink(Uri u) async {
    if (!isCaptureAccessLink(u)) return;
    final params = Uri.splitQueryString(u.fragment);
    if (params['error'] != null) {
      captureAccessError = 'Cloudflare Access で許可されていません';
      notifyListeners();
      // 拒否のリンク自体は署名が無い。偽物で既存の許可を消さず、本物かどうかは Worker の再確認に任せる。
      await ready;
      final existing = _captureAccessToken;
      if (existing != null) await _verifyCaptureAccess(existing);
      return;
    }
    final permit = params['token'];
    if (permit == null || permit.isEmpty) return;
    // ブラウザから戻ってアプリが起き直した時は、保存した接続が戻る前に来る。
    // 復元前に捨てると確認できたはずの証しが消える。
    await ready;
    await _verifyCaptureAccess(permit, existing: false);
  }

  Future<bool> _verifyCaptureAccess(String permit, {bool existing = true}) async {
    final connection = api.conn;
    if (connection == null) return false;
    // 待つ間に接続先が替わったら前の接続先の答えなので、成功も失敗も捨てる。
    // 並走する新しい証しへ替わった時も、古い証しの答えでそれを上書きしない。
    bool current() =>
        !_disposed &&
        identical(connection, api.conn) &&
        (!existing || _captureAccessToken == permit);
    final check = _captureAccessCheck = Object();
    captureAccessChecking = true;
    captureAccessError = null;
    notifyListeners();
    try {
      final stateKey =
          existing ? Keys.captureAccessState : Keys.captureAccessPendingState;
      final state = await Kv.get(stateKey);
      if (!current()) return false;
      if (state == null || state.isEmpty) {
        throw const ApiError(403, 'missing_state', code: 'bad_access_state');
      }
      final expiresAt = await api.verifyCaptureAccess(permit, state);
      if (!current()) return false;
      if (expiresAt <= DateTime.now().millisecondsSinceEpoch) {
        throw const ApiError(403, 'expired', code: 'bad_access_token');
      }
      _captureAccessToken = permit;
      captureAccessAllowed = true;
      captureAccessExpiresAt = expiresAt;
      _captureAccessVerifiedOn = connection;
      _scheduleCaptureAccessExpiry();
      await _writeCapture(() async {
        if (!current()) return;
        await Kv.set(Keys.captureAccessToken, permit);
        await Kv.set(Keys.captureAccessExpiresAt, '$expiresAt');
        await Kv.set(Keys.captureAccessState, state);
        // 保存済みの証しの確かめ直しは、ブラウザで進行中の確認の state を消さない
        if (!existing) await Kv.remove(Keys.captureAccessPendingState);
      });
      return current();
    } on Object catch (e) {
      if (!current()) return false;
      final refused = e is ApiError && (e.status == 400 || e.status == 403);
      final denied = e is ApiError &&
          (e.status == 400 || e.status == 403) &&
          e.code == 'access_denied';
      captureAccessError = denied
          ? 'Cloudflare Access で許可されていません'
          : refused
          ? 'Cloudflare Access の確認ができませんでした'
          : 'Cloudflare Access の確認に届きませんでした';
      // 届いたばかりの証しは署名が無いリンク越しなので、確かめに落ちただけでは
      // この接続先で確かめ済みの許可まで消さない。
      if (existing) {
        // 失敗の種類によらず保護は ON へ戻す。断られた時だけ証しも消し、
        // 届かなかった時は次の機会に確かめ直せるよう証しを残す。
        captureAccessAllowed = false;
        // 端末から消し終わるのを待たずに窓の保護を戻す
        notifyListeners();
        if (refused) await _clearCaptureAccess();
      }
      return false;
    } finally {
      if (!_disposed && identical(check, _captureAccessCheck)) {
        captureAccessChecking = false;
        notifyListeners();
      }
    }
  }

  // 消去の後に前の許可や OFF の書込みが残らないよう、端末への書込みを頼んだ順に並べる。
  Future<void> _writeCapture(Future<void> Function() body) {
    final write = _captureWrites.then((_) => body());
    _captureWrites = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }

  /// 証しと OFF をまとめて消す。次に許可を得た時も保護 ON から始める。
  Future<void> _clearCaptureAccess({bool withPending = false}) {
    _captureAccessExpiryTimer?.cancel();
    _captureAccessExpiryTimer = null;
    _captureAccessToken = null;
    _captureAccessVerifiedOn = null;
    captureAccessAllowed = false;
    captureAccessExpiresAt = 0;
    captureProtectionEnabled = true;
    return _writeCapture(() async {
      for (final key in [
        Keys.captureAccessToken,
        Keys.captureAccessExpiresAt,
        Keys.captureAccessState,
        Keys.captureProtection,
        if (withPending) Keys.captureAccessPendingState,
      ]) {
        try {
          await Kv.remove(key);
        } on Object {
          // 残っても次の起動で Worker に確かめるまで効かないので、残りの削除を続ける
          debugPrint('capture access entry not removed: $key');
        }
      }
    });
  }

  /// 接続先を差し替える時と切断する時に呼ぶ。前の接続先の許可・OFF・確認の表示を残さない。
  void _dropCaptureAccess() {
    _captureAccessCheck = null;
    captureAccessChecking = false;
    captureAccessError = null;
    unawaited(_clearCaptureAccess(withPending: true));
  }

  /// 接続した時と前面へ戻った時に呼ぶ。確かめ終えた接続では繰り返さず、失敗した時は次の機会に
  /// もう一度確かめる。許可を外された利用者が古い確認のまま OFF にしないため。
  void refreshCaptureAccessIfNeeded() {
    final permit = _captureAccessToken;
    final connection = api.conn;
    if (permit == null || connection == null) return;
    if (captureAccessExpiresAt <= DateTime.now().millisecondsSinceEpoch) {
      unawaited(_clearCaptureAccess().then((_) {
        if (!_disposed) notifyListeners();
      }));
      return;
    }
    if (captureAccessActive) return;
    if (identical(_captureAccessRefreshingOn, connection)) return;
    _captureAccessRefreshingOn = connection;
    unawaited(_verifyCaptureAccess(permit).whenComplete(() {
      if (identical(_captureAccessRefreshingOn, connection)) {
        _captureAccessRefreshingOn = null;
      }
    }));
  }

  /// 画面保護の ON/OFF。許可が無い時は黙って変えず、保護 ON のままにする。
  Future<void> setCaptureProtectionEnabled(bool on) async {
    if (!captureAccessActive) return;
    captureProtectionEnabled = on;
    notifyListeners();
    try {
      await _writeCapture(
          () => Kv.set(Keys.captureProtection, on ? '1' : '0'));
    } on Object catch (e) {
      debugPrint('capture protection setting not saved: $e');
    }
  }

  /// ロックできたら true。解除手段が無い時は覆わず false を返す（行き止まりを作らない）。
  bool lockNow() {
    _backgroundedAt = null;
    if (!canLock) return false;
    locked = true;
    notifyListeners();
    return true;
  }

  /// 設定のトグル。ONにした直後にロックして、解除できることをその場で確かめさせる（KMP版と同じ）。
  Future<void> setDeviceLockEnabled(bool on) async {
    await LockSettings.setDeviceLockEnabled(on);
    deviceLockEnabled = on;
    if (on) {
      await refreshDeviceLockAvailable();
      locked = canLock;
    } else {
      locked = false;
    }
    notifyListeners();
    if (!locked) _loadLibraries();
  }

  Future<void> setRelockGraceMs(int ms) async {
    relockGraceMs = ms;
    notifyListeners();
    await LockSettings.setRelockGraceMs(ms);
  }

  /// ファイル選択など、アプリ自身が開く外部画面の間を包む。
  /// その間に裏へ回っても「毎回ロック」で即ロックせず、externalActivityGraceMs までは待つ。
  Future<T> runExternal<T>(Future<T> Function() body) async {
    _externalActivities++;
    try {
      return await body();
    } finally {
      _externalActivities--;
    }
  }

  int _backgroundGeneration = 0;
  int _foregroundRequestedGeneration = 0;

  /// アプリがバックグラウンドへ。認証ダイアログ由来の一時停止は数えない。
  void onBackground() {
    _setForeground(false);
    if (authenticating || locked || _backgroundedAt != null) return;
    _backgroundGeneration++;
    // 戻った時には外部画面の結果が先に返って数が減っていることがあるので、裏へ回った時点で覚える
    _backgroundedDuringExternal = _externalActivities > 0;
    _backgroundedAt = _clock.read();
  }

  /// 画面が閉じられた（最近使ったアプリの一覧から消された等）。転送中はエンジンが残り、
  /// 次に開いた画面が同じ状態につながる。消す前は毎回起動し直しでロックが出ていたので、
  /// 猶予に関係なく、次に前面へ戻った時に起動時と同じロックをかける。
  void onDetached() {
    _backgroundGeneration++;
    _screenDetached = true;
  }

  /// 前面に戻った。猶予を超えていたら再ロックする。
  /// 先にロックしてから端末の画面ロックを問い合わせる。問い合わせの遅れや失敗で
  /// ロックが抜けると、その間ずっと中身が見えてしまう。
  /// 再生側も再ロック判定の完了を待ち、復帰直後だけ音が漏れるのを防ぐ。
  Future<void> get foregroundSettled => _foregroundRun ?? Future<void>.value();

  /// OS の音声操作でも、復帰まで再ロック判定を先送りして認証猶予を超えないようにする。
  Future<Duration?> backgroundPlaybackBudget() async {
    if (!sessionOpen || locked) return Duration.zero;
    if (!canLock) return null;
    final at = _backgroundedAt;
    if (at == null) return Duration.zero;
    final elapsed = elapsedBetween(await at, await _clock.read());
    if (!identical(at, _backgroundedAt)) return Duration.zero;
    final grace = effectiveGraceMs(
        graceMs: relockGraceMs, duringExternal: _backgroundedDuringExternal);
    return Duration(milliseconds: grace - elapsed + 1);
  }

  Future<void> onForeground() {
    _setForeground(true);
    _foregroundRequestedGeneration = _backgroundGeneration;
    final pending = _foregroundRun;
    if (pending != null) return pending;
    final done = Completer<void>();
    // 通知から復帰処理を再入されても、同じ判定を待てるよう先に公開する。
    _foregroundRun = done.future;
    unawaited(_settleForeground(done));
    return done.future;
  }

  Future<void> _settleForeground(Completer<void> done) async {
    try {
      while (true) {
        final generation = _foregroundRequestedGeneration;
        await _checkForeground();
        // 端末への問い合わせ中に再び裏へ回って戻った場合も、最新の猶予を判定し終えるまで
        // 再生側へ完了を返さない。まだ裏にいるだけなら、その時間は次の復帰まで残す。
        if (generation == _foregroundRequestedGeneration) break;
      }
      done.complete();
    } catch (error, stack) {
      done.completeError(error, stack);
    } finally {
      _foregroundRun = null;
    }
  }

  Future<void> _checkForeground() async {
    final at = _backgroundedAt;
    final duringExternal = _backgroundedDuringExternal;
    _backgroundedAt = null;
    final detached = _screenDetached;
    _screenDetached = false;
    if (connected) _kickTransfers();
    if (detached && sessionOpen && !locked && canLock && _gateAtStart) {
      locked = true;
      notifyListeners();
      await refreshDeviceLockAvailable();
      notifyListeners();
      // 裏にいた時間は測っていない。ここでも署名URLとライブラリの取り直しは要る
      _settledForeground();
      return;
    }
    if (at == null || !sessionOpen) {
      _settledForeground();
      return;
    }
    final elapsed = elapsedBetween(await at, await _clock.read());
    if (shouldRelock(
      elapsedMs: elapsed,
      graceMs: effectiveGraceMs(
          graceMs: relockGraceMs, duringExternal: duringExternal),
      locked: locked,
      canLock: canLock,
    )) {
      locked = true;
      notifyListeners();
    }
    await refreshDeviceLockAvailable();
    notifyListeners();
    _settledForeground(awayMs: elapsed);
  }

  /// 前面へ戻ってロックの判定が済んだ後の仕上げ。どの戻り方でも同じ事をするよう1か所に集める。
  void _settledForeground({int? awayMs}) {
    if (!sessionOpen) return;
    PerfLog.mark('resume', {
      'awayMs': ?awayMs,
      'locked': locked,
    });
    _emitResumed();
    // 控えだけで起動して回線の一覧をまだ取れていない時は、戻ったついでに取り直す。
    // 一覧のメタ情報だけなので、起動の先読みと同じくロック中でも取る（#24 決めた事 A-4a）
    if (connected) {
      refreshCaptureAccessIfNeeded();
      _refetchLibrariesIfStale(throttle: true);
    }
  }

  Future<void> refreshPinState() async {
    hasPin = await PinLock.hasPin();
    notifyListeners();
  }

  late DeviceExporter deviceExporter = DeviceExporter(api: api);

  bool get deviceExportSupported => deviceExporter.supported;

  /// 「端末に保存」。古い Android では保存許可のダイアログが出て裏へ回るので、登録の所だけ外部画面として包む。
  /// 失敗は DeviceExportError / ApiError で返し、呼び出し側が文言を出す。
  Future<void> exportToDevice(MediaItem item, {String? lib}) {
    final l = item.lib ?? lib ?? activeLib;
    if (l == null) {
      return Future.error(const DeviceExportError('ライブラリが未選択です'));
    }
    return deviceExporter.export(item, l, guardSave: runExternal);
  }

  @override
  void dispose() {
    _disposed = true;
    _captureAccessExpiryTimer?.cancel();
    _onlineSub?.cancel();
    _resumed.close();
    _contentChanged.close();
    super.dispose();
  }
}

/// 接続に失敗した時の文言（KMP 版の接続画面と同じ）。
const connectFailedMessage = '接続できませんでした。URLとトークンを確認してください。';

/// 起動失敗の理由を画面に出せる形にする。長すぎる文やトークンらしき並びは出さない。
String describeStartupError(Object e) {
  if (ErrorDetails.on) return describeErrorDetail(e);
  var msg = e.toString();
  msg = msg.replaceAll(RegExp(r'Bearer\s+\S+'), 'Bearer ***');
  if (msg.trim().isEmpty) msg = '不明なエラー';
  return msg.length > 240 ? msg.substring(0, 240) : msg;
}

/// 選択対象の安定キー（ライブラリ横断選択に備えて lib+key で識別）。
class SelKey {
  final String lib;
  final String key;
  const SelKey(this.lib, this.key);
  @override
  bool operator ==(Object other) =>
      other is SelKey && other.lib == lib && other.key == key;
  @override
  int get hashCode => Object.hash(lib, key);
}

/// 一覧画面の状態。ページング・選択・一括操作・バックフィルをまとめる。
class GalleryState extends ChangeNotifier {
  final ApiClient api;

  /// フォルダを辿る画面は直下だけを取り、サブフォルダを [folders] に並べる。
  final String prefix;
  final bool recursive;
  GalleryState(this.api,
      {this.prefix = '',
      this.recursive = true,
      this.sort = SortMode.dateNew,
      this.kind = MediaKind.all,
      this.loadMoreBackoff = const Duration(seconds: 3),
      this.cache});

  SortMode sort;

  /// 一覧の取り直しの間隔を測る時計。試験で差し替える。
  DateTime Function() nowForRetry = DateTime.now;

  /// 先頭ページの取得に失敗した時刻。圏外の間に、前面へ戻るたびに同じ要求を出さないため
  DateTime? _firstPageFailedAt;

  /// 写真/動画の絞り込み（#26）。Worker の type パラメータで全件に効かせる
  MediaKind kind;

  /// 先頭ページの控えの置き場。null なら控えない（テストの既定）。
  final ListingCache? cache;

  /// 端末に残しておいた先頭ページを出していて、まだ回線の答えで置き換わっていない間は true。
  /// この間の行は署名URLの期限が切れていることがある。
  bool showingCached = false;

  /// 一覧全体のメディア件数。Worker が返した時だけ入る。
  int? total;

  /// 控えに残す件数。Worker の1ページ分あれば最初の画面は埋まる
  static const snapshotSize = 200;

  Future<void>? _revalidation;
  Future<void> _saving = Future.value();

  /// 差分の取り直しは同時に1本だけ。走っている間の頼みは [_softAgain] で
  /// 「もう1回」の印だけ立て、返ってきた応答は必ず反映する（#181）
  Future<void>? _softRun;
  bool _softAgain = false;

  /// 先に一覧から外し、ゴミ箱へ送っている最中の行。送り終わるまでは Worker の一覧に
  /// まだ載っているので、その間に届いたページから蘇らせない。
  final Set<String> _trashing = {};

  List<MediaItem> _withoutTrashing(List<MediaItem> page) => _trashing.isEmpty
      ? page
      : [
          for (final it in page)
            if (!_trashing.contains(_rowId(it))) it,
        ];

  /// 並び順を変えたのに先頭ページをまだ取れていない間は true。この間に古い順の
  /// cursor を新しい順へ送ると、既出の分を返す・途中で終わる、になるため。
  bool _needsFirstPage = false;

  /// 今の [items] を Worker が [sort] の順で返したか。古い Worker は sort を無視して
  /// 新着順で返すので、その時だけ端末側で並べ直す。
  bool _serverSorted = false;

  /// Worker が並べた物は触らない(触ると続きの読み込みで位置が跳ぶ)。
  List<MediaItem> ordered() => _serverSorted ? items : sort.sorted(items);

  Future<void> changeSort(SortMode m, String lib) {
    if (m == sort) return Future.value();
    sort = m;
    // 取り直しが失敗しても、古い並びの cursor を新しい並びで使わせない
    cursor = null;
    _serverSorted = false;
    _needsFirstPage = true;
    return refresh(lib);
  }

  /// 種別の絞り込みを変える。cursor は絞り込み前の一覧の物なので使い回せない
  Future<void> changeKind(MediaKind k, String lib) {
    if (k == kind) return Future.value();
    kind = k;
    cursor = null;
    _serverSorted = false;
    _needsFirstPage = true;
    // 回線の答えを待つ間と取り直しが落ちた時も、手元の行は新しい種別で絞って見せる。
    // 絞らないと前の種別の一覧が残り、接続先が404の時などに絞り込みが効いていないように見える
    if (k != MediaKind.all) items = items.where(k.matches).toList();
    return refresh(lib);
  }

  /// 1回目の失敗の後に空ける時間。続けて失敗するたびに倍にし60秒で止める。
  /// スクロール通知ごとに呼ばれるので、空けないと圏外のあいだ再試行と再描画を繰り返す。
  final Duration loadMoreBackoff;

  /// 続き（または続き由来の取り直し）の失敗の後の待ち。立っている間は続きを頼まない。
  /// 明けたら通知して、末尾に居るグリッドが自分で頼み直す。Timer は端末の時刻に左右されない
  Timer? _backoffTimer;

  /// 続きの失敗が続いた回数。待ちの長さ（[loadMoreBackoffAfter]）に使う
  int _moreFailures = 0;
  Duration get _backoff => loadMoreBackoffAfter(loadMoreBackoff, _moreFailures);

  /// 一覧の上の帯の「再試行」が何をやり直すか。続きの失敗なら先頭へ巻き戻さない
  bool _lastErrorFromMore = false;

  /// 一覧が置き換わった回数。取り直しの間に戻ってきた古い続きを継ぎ足さんための印（#181）
  int listGen = 0;

  List<MediaItem> _items = [];
  List<MediaItem> get items => _items;
  set items(List<MediaItem> v) {
    _items = v;
    // 続きの重複除け（_ids）とバックフィルの走査位置（_backfillScanned）も一覧に揃える（#25 作業2）
    _ids
      ..clear()
      ..addAll(v.map((it) => '${it.lib}:${it.key}'));
    _backfillScanned = 0;
  }

  // loadMore の重複除けを毎回全件から組み直さないため、一覧の行を覚え続ける（#25 作業2）
  final Set<String> _ids = {};
  // backfillThumbs は前に調べた所より後ろだけを調べる。一覧の置き換えで 0 に戻る
  int _backfillScanned = 0;

  /// 続きページを末尾へ足す。items の setter は置き換え用で、_ids の全件の組み直しと
  /// 補完の走査位置の初期化をするので、継ぎ足しに使うとページ到着ごとの全件走査へ戻る。
  void _appendItems(Iterable<MediaItem> rows) {
    final added = [
      for (final it in rows)
        if (_ids.add('${it.lib}:${it.key}')) it,
    ];
    if (added.isEmpty) return;
    _items = [..._items, ...added];
  }
  List<String> folders = [];
  String? cursor;
  bool loading = false;
  bool loadingMore = false;
  String? error;
  int epoch = 0;

  bool selectionMode = false;
  final Set<SelKey> selection = {};
  bool bulkBusy = false;
  String? bulkError;

  /// 「すべて選択」で残りページを取り切っている最中。バーに読み込み中を出し、
  /// スクロール由来の続き読み込みがページを二重に進めないよう止める
  bool selectAllBusy = false;

  // 一覧アイテムのサムネバックフィルは1試行ずつに留める（失敗ループ防止）
  final Set<String> thumbTried = {};

  /// バックフィルでサムネを作れなかった・送れなかった件数。各行は1回しか試さんので、
  /// 握りつぶすと worker 側の拒否（415 など）が続いても誰にも見えなくなる
  int thumbBackfillFailures = 0;

  /// 先頭から取り直して一覧を置き換える。[fresh] は利用者が引っ張って取り直した時だけ立て、
  /// Worker に索引ではなくバケットを数え直させる（重いので自動の取り直しには使わない）。
  Future<void> refresh(String lib, {bool fresh = false}) {
    final run = _refresh(lib, fresh);
    _revalidation = run;
    return run;
  }

  Future<void> _refresh(String lib, bool fresh) async {
    final e = ++epoch;
    loading = true;
    // 取り直しの間に戻ってきた古い続きページを積まんよう、ページ送りも打ち切る
    loadingMore = false;
    // 先頭からの取り直しは、続きの失敗の待ちと数を一旦消す
    _backoffTimer?.cancel();
    _backoffTimer = null;
    _moreFailures = 0;
    _lastErrorFromMore = false;
    // 始まる前に来た「もう1回」の頼みは、この取り直しが含むので消す
    _softAgain = false;
    error = null;
    // 手元に何も無い時だけ控えを出す。回線を待たずにディスクのサムネで最初の画面を埋めるため
    if (items.isEmpty) unawaited(_showCached(lib, e));
    notifyListeners();
    try {
      // KMP 版のホームと同じく、サブフォルダの中まで含めた全メディアを出す
      final page = await api.folder(lib,
          prefix: prefix,
          cursor: null,
          recursive: recursive,
          sort: sort.apiValue,
          type: kind.apiValue,
          fresh: fresh);
      if (e != epoch) return;
      _adoptFirstPage(page);
      _saveSnapshot(lib);
      // 古い Worker が type を無視する時、先頭ページが全部除かれても 0 件で止めず
      // 続きを読み進める。空のままだと「メディアが無い」に見えるし、行が無いので
      // スクロール由来の続き読み込みも起きない
      while (e == epoch && !_disposed && items.isEmpty && cursor != null) {
        final before = cursor;
        await _fetchNextPage(lib);
        if (cursor == before) break;
      }
    } catch (err) {
      if (e != epoch) return;
      // 控えを出していれば消さずに残し、失敗は上の帯で知らせる
      error = ErrorDetails.text(err);
      _firstPageFailedAt = nowForRetry();
    }
    loading = false;
    notifyListeners();
    // 読み込み中に来た「もう1回」の頼みは、成功して終わった時に1回だけ取り直す
    if (e == epoch && error == null && _softAgain && !_disposed) {
      _softAgain = false;
      unawaited(softRefresh(lib));
    }
  }

  void _adoptFirstPage(FolderPage page) {
    _serverSorted = page.sort == sort.apiValue;
    _needsFirstPage = false;
    showingCached = false;
    // 古い Worker は type を無視するので、混ざった行は端末側で除く
    items = _withoutTrashing(page.items).where(kind.matches).toList();
    folders = page.folders;
    cursor = page.cursor;
    total = page.total;
    listGen++;
  }

  ListingScope? _scopeFor(String lib) {
    final endpoint = api.conn?.endpoint;
    if (endpoint == null) return null;
    return ListingScope(
        endpoint: endpoint,
        lib: lib,
        prefix: prefix,
        recursive: recursive,
        sort: sort.apiValue,
        type: kind.apiValue ?? 'all');
  }

  Future<void> _showCached(String lib, int e) async {
    final c = cache, scope = _scopeFor(lib);
    if (c == null || scope == null) return;
    final hit = await c.read(scope);
    // 回線の答えが先に来た・別の取り直しが始まった・その間に行が載った時は使わない
    if (hit == null || _disposed || e != epoch || !loading || items.isNotEmpty) {
      return;
    }
    items = hit.items;
    folders = hit.folders;
    total = hit.total;
    PerfLog.mark('grid.cached', {'n': hit.items.length});
    _serverSorted = hit.serverSort == sort.apiValue;
    // 控えの cursor は古くて当てにならない。続きは回線の先頭ページが取れてから頼む
    cursor = null;
    _needsFirstPage = true;
    showingCached = true;
    notifyListeners();
  }

  /// 今の先頭を控えに書く。ゴミ箱へ送った行が次の起動で控えから蘇らんよう、行を変えた後にも呼ぶ。
  /// 書き込みは順に流し、古い中身が後から上書きせんようにする
  void _saveSnapshot(String lib) {
    final c = cache, scope = _scopeFor(lib);
    if (c == null || scope == null) return;
    final snap = CachedListing(
      items: items.take(snapshotSize).toList(),
      folders: folders,
      serverSort: _serverSorted ? sort.apiValue : null,
      total: total,
      savedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _saving = _saving.then((_) => c.write(scope, snap));
  }

  /// 一覧を開いたまま中身が変わった時（アップロード・取り込みの完了、別のタブでの復元など）の取り直し。
  /// 先頭ページだけ取り、読み込み済みの続きのページと cursor は残して差分だけ反映する。
  /// [refresh] だと先頭ページに巻き戻り、読み進めた位置と続きのページを失うため。
  Future<void> softRefresh(String lib) {
    if (loading) {
      // 読み込み中は取り直しを積まず、終わった後に1回だけ取り直す
      _softAgain = true;
      return _revalidation ?? Future.value();
    }
    if (items.isEmpty || _needsFirstPage || showingCached) {
      return refresh(lib);
    }
    final running = _softRun;
    if (running != null) {
      _softAgain = true;
      return running;
    }
    return _softRun = _softLoop(lib).whenComplete(() => _softRun = null);
  }

  /// 差分の取り直しを1本ずつ回す。中に来た「もう1回」の頼みを捨てずに捌き、
  /// 返ってきた応答はその時点で必ず一覧へ映す（#181）
  Future<void> _softLoop(String lib) async {
    do {
      _softAgain = false;
      final e = epoch;
      try {
        final page = await api.folder(lib,
            prefix: prefix,
            cursor: null,
            recursive: recursive,
            sort: sort.apiValue,
            type: kind.apiValue);
        if (e != epoch) return;
        _mergeFirstPage(page);
        error = null;
        _lastErrorFromMore = false;
        _saveSnapshot(lib);
      } catch (err) {
        if (e != epoch) return;
        error = ErrorDetails.text(err);
        _lastErrorFromMore = false;
      }
      notifyListeners();
    } while (_softAgain && !_disposed);
  }

  String _rowId(MediaItem it) => '${it.lib}:${it.key}';

  /// 取り直した先頭ページを読み込み済みの一覧へ重ねる。先頭ページの範囲（読み込み済みの中で
  /// 先頭ページと重なる最後の行まで）は先頭ページの中身に置き換え、その後ろは残す。
  void _mergeFirstPage(FolderPage page) {
    final fetched = {for (final it in page.items) _rowId(it)};
    var last = -1;
    for (var i = 0; i < items.length; i++) {
      if (fetched.contains(_rowId(items[i]))) last = i;
    }
    // 重なりが無い・並びの扱いが変わった・先頭ページで全件の時は、続きを残す意味が無い
    if (last < 0 ||
        page.cursor == null ||
        (page.sort == sort.apiValue) != _serverSorted) {
      _adoptFirstPage(page);
      return;
    }
    final coveredAll = last >= items.length - 1;
    items = [
      ..._withoutTrashing(page.items).where(kind.matches),
      ...items.skip(last + 1).where((it) => !fetched.contains(_rowId(it))),
    ];
    // 読み込み済みが全部先頭ページの範囲に収まっていたなら、続きは先頭ページの cursor から
    if (coveredAll) {
      cursor = page.cursor;
      listGen++;
    }
    folders = page.folders;
    total = page.total;
  }

  /// 読み込み済みの行のどれかで署名URL（原本またはサムネ）が切れているか。
  bool get hasExpiredUrls => items.any((it) =>
      signedUrlExpired(it.url) ||
      (it.thumbUrl != null && signedUrlExpired(it.thumbUrl!)));

  /// 裏へ回って戻った時の復帰。読み込み済みの行の署名URLが切れている時だけ、
  /// 先頭から必要な分だけ取り直して各行のURLを新しい物へ差し替える。
  /// 並び・読み進めた位置・cursor・folders・total はそのまま残す（#24 作業B）。
  ///
  /// 回線の先頭ページが取れないまま失敗の帯を出している一覧（控えを出している・空のまま）は、
  /// URL の期限に関わらず先頭から取り直す。URL の差し替えだけでは帯と古い控えが残る。
  /// 控えは先頭ページだけなので、読んでいた位置は変わらない（#24）。
  /// 続きの取得の失敗は続きの待ち（backoff）に任せる。ここで取り直すと戻るたびに待ちが消える。
  /// 控えの末尾からの取り直しが失敗して待っている時も同じで、明けた後は回数を引き継いで取り直す
  Future<void> refreshIfExpired(String lib) {
    if (_disposed || loading || _softRun != null) return Future.value();
    final firstPageFailed =
        _needsFirstPage || (items.isEmpty && !_lastErrorFromMore);
    if (error != null && firstPageFailed) {
      if (_backoffTimer != null) return Future.value();
      final failedAt = _firstPageFailedAt;
      if (failedAt != null &&
          nowForRetry().difference(failedAt) < AppState._librariesRetryGap) {
        return Future.value();
      }
      // ただの refresh は続きの失敗の回数を消すので、続きの入口から失敗した物は同じ入口で取り直す
      return _lastErrorFromMore
          ? _refreshFromMore(lib, always: false)
          : refresh(lib);
    }
    if (items.isEmpty) return Future.value();
    // 走っている間に重ねて頼まれても同じ取り直しを待たせる
    final running = _resigning;
    // 並びを変えた後の行には、前の世代で始めた取り直しは効かん。同じ世代の間だけ使い回す
    if (running != null && _resigningEpoch == epoch) return running;
    if (!hasExpiredUrls) return Future.value();
    final run = _resignLoaded(lib);
    _resigning = run;
    _resigningEpoch = epoch;
    return run.whenComplete(() {
      if (identical(_resigning, run)) _resigning = null;
    });
  }

  /// 走っている署名URLの差し替え。開く時に、終わるのを待ってからその1件だけの引き直しへ進むため
  /// （待たずに引き直すと、差し替えが替える行まで1件ずつ重ねて取る）。
  Future<void>? _resigning;
  int _resigningEpoch = 0;

  /// 載っている行を ID で新しい行へ差し替える。消えた行や続きのページの
  /// 有無はここでは変えない（差分は softRefresh の仕事）。取り直しは
  /// 載っている全行を覆えるところまでで打ち切る。
  Future<void> _resignLoaded(String lib) async {
    final e = epoch;
    final remaining = {for (final it in items) _rowId(it)};
    final byKey = <String, MediaItem>{};
    final loaded = items.length;
    var seen = 0;
    var pages = 0;
    final watch = Stopwatch()..start();
    String? c;
    try {
      while (remaining.isNotEmpty && seen < loaded) {
        pages++;
        final page = await api.folder(lib,
            prefix: prefix,
            cursor: c,
            recursive: recursive,
            sort: sort.apiValue,
            type: kind.apiValue);
        if (e != epoch || _disposed) return;
        seen += page.items.length;
        for (final it in page.items) {
          final id = _rowId(it);
          if (remaining.remove(id)) byKey[id] = it;
        }
        c = page.cursor;
        if (c == null) break;
      }
    } catch (err) {
      if (e != epoch || _disposed) return;
      // 断られた（認証切れなど 4xx）は直すのに利用者の手が要るので、今まで通り帯で見せる
      if (isClientRejection(err)) {
        error = ErrorDetails.text(err);
        notifyListeners();
        return;
      }
      // 回線や相手の一時の不調なら、差し替えは裏の手入れなので帯を出さず取れた分だけ替える。
      // 残りは開く時に openTarget が1件ずつ引き直す（#24 作業B の端の場合）
      debugPrint('resign stopped: $err');
    }
    PerfLog.mark('resign.done', {
      'n': byKey.length,
      'left': remaining.length,
      'pages': pages,
      'ms': watch.elapsedMilliseconds,
    });
    if (byKey.isEmpty) return;
    items = [
      for (final it in items) byKey[_rowId(it)] ?? it,
    ];
    notifyListeners();
  }

  /// 一覧のタップで開く行を決める。控えを出している間は署名URLが切れていることがあり、
  /// そのまま開くと原本を読めない。取り直しを待ち、同じキーの新しい行で開く。消えていたら null。
  /// 控えでなくても、開き続けている間に URL の寿命が切れた時はその1件だけ引き直して開く（#210）。
  Future<({List<MediaItem> items, int index})?> openTarget(
      List<MediaItem> shown, int index,
      {required String lib}) async {
    final it = shown[index];
    if (!signedUrlExpired(it.url)) {
      return (items: shown, index: index);
    }
    // 復帰の差し替えが走っていれば終わりを待つ。それで直っていればそのまま開き、
    // 直らなかった時だけ下でその1件を引き直す（#24 決めた事 5）
    final resigning = _resigning;
    if (resigning != null && _resigningEpoch == epoch) {
      try {
        await resigning;
      } catch (err) {
        // 差し替えの失敗は _resignLoaded が帯か記録で扱い済み。ここは終わりを待つだけで、
        // 直ったかは直後の signedUrlExpired で判定し、直らなければ1件を引き直す
        debugPrint('resign wait failed: $err');
      }
      if (_disposed) return null;
      final now = ordered();
      final at = now.indexWhere((x) => x.key == it.key && x.lib == it.lib);
      if (at >= 0 && !signedUrlExpired(now[at].url)) {
        return (items: now, index: at);
      }
    }
    if (showingCached) {
      while (showingCached && loading) {
        final r = _revalidation;
        if (r == null) break;
        await r;
      }
      if (_disposed) return null;
      final now = ordered();
      final at = now.indexWhere((x) => x.key == it.key && x.lib == it.lib);
      if (at < 0) return null;
      // 取り直しが失敗して控えのまま止まった時は、切れたURLのまま開かず下でその1件を引き直す
      if (!signedUrlExpired(now[at].url)) return (items: now, index: at);
    }
    // 先頭ページへ巻き戻す refresh は読み進めた位置を失うので、その行だけを引き直して差し替える
    final rowLib = it.lib ?? lib;
    final MediaItem? fresh;
    try {
      fresh = await api.objectAt(rowLib, it.key);
    } catch (_) {
      return null;
    }
    if (_disposed || fresh == null) return null;
    items = [
      for (final x in items)
        if (x.key == it.key && (x.lib ?? lib) == rowLib) fresh else x,
    ];
    notifyListeners();
    final now = ordered();
    final at = now.indexWhere((x) => x.key == it.key && (x.lib ?? lib) == rowLib);
    return at < 0 ? null : (items: now, index: at);
  }

  Future<void> loadMore(String lib) async {
    if (loadingMore || loading || selectAllBusy) return;
    if (_backoffTimer != null) return;
    if (_needsFirstPage) {
      await _refreshFromMore(lib, always: false);
      return;
    }
    if (cursor == null) return;
    await _fetchNextPage(lib);
  }

  /// 帯の「再試行」。最後の失敗が続き（続き由来の取り直しを含む）なら、
  /// 待ちを消して続きを頼み直す。読み進めた位置を先頭へ巻き戻さないため。
  /// それ以外（起動・引っ張って更新の失敗）は今までどおり先頭から取り直す。
  Future<void> retry(String lib) {
    if (_lastErrorFromMore) {
      _backoffTimer?.cancel();
      _backoffTimer = null;
      return loadMore(lib);
    }
    return refresh(lib);
  }

  /// 続きの入口から呼ぶ取り直し。失敗したら続きの失敗と同じ数え方で待ちをかける
  /// （覚えを消した後、圏外で取り直しが回り続けないため）。
  /// [always] なら成否によらず待ちを1回ぶん数える（並び違いの取り直し）。
  Future<void> _refreshFromMore(String lib, {required bool always}) async {
    final before = _moreFailures;
    await refresh(lib);
    if (_disposed) return;
    if (always) {
      _noteMoreFailure(before, showRetry: false);
    } else if (_needsFirstPage && error != null && !loading) {
      _noteMoreFailure(before, showRetry: true);
    }
  }

  /// 続きの失敗を1回数えて、次を試すまでの待ちを始める。
  /// [showRetry] なら帯の「再試行」が先頭ではなく続きをやり直すよう覚える。
  void _noteMoreFailure(int before, {required bool showRetry}) {
    _moreFailures = before + 1;
    if (showRetry) _lastErrorFromMore = true;
    _backoffTimer?.cancel();
    // 明けたら通知し、末尾に居るグリッドに頼み直させる（末尾から離れていれば頼まない）
    _backoffTimer = Timer(_backoff, () {
      _backoffTimer = null;
      notifyListeners();
    });
  }

  /// 続きの 1 ページを実際に取る。入口のガード（backoff・取り合い）は呼び出し側の責務。
  Future<void> _fetchNextPage(String lib) async {
    final e = epoch;
    final g0 = listGen;
    final sent = cursor;
    loadingMore = true;
    notifyListeners();
    // PerfLog(#25): 続き1ページの待ち時間を測る定点。取り直しで書き直しても残す
    final pageWatch = Stopwatch()..start();
    final before = items.length;
    PerfLog.mark('page.ask', {'n': before});
    try {
      final page = await api.folder(lib,
          prefix: prefix,
          cursor: cursor,
          recursive: recursive,
          sort: sort.apiValue,
          type: kind.apiValue);
      if (e != epoch) return;
      // 取り直しで一覧が置き換わっていたら、古い cursor の続きは継ぎ足さない
      if (g0 != listGen) {
        loadingMore = false;
        notifyListeners();
        return;
      }
      // 先頭ページは Worker の並びだったのに、続きが別の並びで返ったら cursor は使えない
      // (Worker の入れ替わり)。続きを継ぎ足さず先頭から取り直し、待ちを1回ぶん数える
      if (_serverSorted && page.sort != sort.apiValue) {
        loadingMore = false;
        await _refreshFromMore(lib, always: true);
        return;
      }
      // 重複除けは一覧が持ち続ける集合で行う。全件から組み直すと届くたびに重くなる（#25 作業2）
      _appendItems(_withoutTrashing(page.items).where(kind.matches));
      if (!recursive) folders = page.folders;
      // 送った cursor をそのまま返す応答（進まない Worker）は続きの終わりとする
      cursor = page.cursor == sent ? null : page.cursor;
      _moreFailures = 0;
      // 続きが取れたなら、続きの失敗の帯は消す
      if (_lastErrorFromMore) {
        error = null;
        _lastErrorFromMore = false;
      }
      PerfLog.mark('page.done', {
        'n': items.length,
        'added': items.length - before,
        'ms': pageWatch.elapsedMilliseconds,
      });
    } catch (err) {
      if (e != epoch) return;
      if (g0 != listGen) {
        loadingMore = false;
        notifyListeners();
        return;
      }
      PerfLog.mark('page.fail', {'ms': pageWatch.elapsedMilliseconds});
      // 続きの取得失敗も黙らせず、一覧の上の帯で知らせる
      error = ErrorDetails.text(err);
      _noteMoreFailure(_moreFailures, showRetry: true);
    }
    loadingMore = false;
    notifyListeners();
  }

  SelKey selKeyOf(MediaItem it, String fallbackLib) =>
      SelKey(it.lib ?? fallbackLib, it.key);

  void toggleSelect(MediaItem it, String fallbackLib) {
    final k = selKeyOf(it, fallbackLib);
    if (selection.contains(k)) {
      selection.remove(k);
    } else {
      selection.add(k);
      selectionMode = true;
    }
    if (selection.isEmpty) selectionMode = false;
    notifyListeners();
  }

  void startSelection(MediaItem it, String fallbackLib) {
    selection.add(selKeyOf(it, fallbackLib));
    selectionMode = true;
    notifyListeners();
  }

  void clearSelection() {
    selection.clear();
    selectionMode = false;
    notifyListeners();
  }

  /// 見えている全件が選択済みか。選択は取り直し後も残るので件数だけでは比べない。
  bool allSelected(String fallbackLib) =>
      items.isNotEmpty &&
      items.every((it) => selection.contains(selKeyOf(it, fallbackLib)));

  /// 全部選択済みなら外し、そうでなければ全部選ぶ。画面外に残った選択は触らない。
  void toggleAll(String fallbackLib) {
    if (allSelected(fallbackLib)) {
      selection.removeAll(items.map((it) => selKeyOf(it, fallbackLib)));
    } else {
      selection.addAll(items.map((it) => selKeyOf(it, fallbackLib)));
    }
    selectionMode = selection.isNotEmpty;
    notifyListeners();
  }

  /// 「すべて選択」。続きページが残っていたら先に全部取り切ってから選ぶ。
  /// 読み込み済み分だけ選ぶと「選んだはずの写真が保存されない」に見えるため。
  /// 途中で取れなかった時は、取れた分だけ選ぶ（失敗は一覧の帯で知らせ済み）。
  Future<void> selectAllFully(String fallbackLib) async {
    if (selectAllBusy) return;
    selectAllBusy = true;
    notifyListeners();
    try {
      // スクロール由来の続き読み込みが飛んでいたら、終わるまで待ってから回り始める
      while (loadingMore || loading) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        if (_disposed) return;
      }
      while (cursor != null) {
        final before = cursor;
        await _fetchNextPage(fallbackLib);
        if (_disposed) return;
        // cursor が進まない＝取得失敗（帯で知らせ済み）か、同じ続きを返すおかしな応答
        if (cursor == before) break;
      }
      selection.addAll(items.map((it) => selKeyOf(it, fallbackLib)));
      selectionMode = selection.isNotEmpty;
    } finally {
      selectAllBusy = false;
      notifyListeners();
    }
  }

  /// 日付見出しの丸。その日が全部選ばれていれば外し、そうでなければまとめて選ぶ。
  void toggleDay(List<MediaItem> day, String fallbackLib) {
    final keys = day.map((it) => selKeyOf(it, fallbackLib)).toList();
    if (keys.every(selection.contains)) {
      selection.removeAll(keys);
    } else {
      selection.addAll(keys);
    }
    selectionMode = selection.isNotEmpty;
    notifyListeners();
  }

  /// 操作が失敗した時に、先に解いた選択を戻す。
  void reselect(Iterable<SelKey> keys) {
    selection.addAll(keys);
    selectionMode = selection.isNotEmpty;
    notifyListeners();
  }

  void selectAll(List<MediaItem> visible, String fallbackLib) {
    for (final it in visible) {
      selection.add(selKeyOf(it, fallbackLib));
    }
    selectionMode = selection.isNotEmpty;
    notifyListeners();
  }

  /// [test] に当たる行を一覧から外す。元の位置へ戻せるよう、位置と直前の行を控えて返す。
  List<RemovedRow> removeRows(bool Function(MediaItem it) test) {
    final out = <RemovedRow>[];
    final kept = <MediaItem>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (test(it)) {
        out.add(RemovedRow(it, i, i == 0 ? null : _rowId(items[i - 1])));
      } else {
        kept.add(it);
      }
    }
    if (out.isNotEmpty) {
      items = kept;
      notifyListeners();
    }
    return out;
  }

  /// [removeRows] で外した行を元の位置へ戻す。外した後に一覧が変わっていても、直前の行の後ろへ置く。
  /// 取り直しで既に戻っている行は重ねない。
  void reinsertRows(List<RemovedRow> rows) {
    if (rows.isEmpty) return;
    final list = [...items];
    final present = {for (final it in list) _rowId(it)};
    for (final r in [...rows]..sort((a, b) => a.index.compareTo(b.index))) {
      if (!present.add(_rowId(r.item))) continue;
      final prev = r.prevId;
      var at = 0;
      if (prev != null) {
        final p = list.indexWhere((it) => _rowId(it) == prev);
        at = p >= 0 ? p + 1 : r.index.clamp(0, list.length);
      }
      list.insert(at, r.item);
    }
    items = list;
    notifyListeners();
  }

  /// [targets] をすぐ一覧から外し、ゴミ箱へは裏で送る（待たせると操作がもたつくため）。
  /// 送れなかった行は元の位置へ戻す。一覧の取り直しはしない。
  PendingTrash trashOptimistic(String lib, List<SelKey> targets) {
    final set = targets.toSet();
    selection.removeAll(set);
    if (selection.isEmpty) selectionMode = false;
    bulkError = null;
    final rows = removeRows((it) => set.contains(selKeyOf(it, lib)));
    final sending = {for (final r in rows) _rowId(r.item)};
    _trashing.addAll(sending);
    notifyListeners();
    _saveSnapshot(lib);
    final done = trashAll(api, [for (final t in targets) (lib: t.lib, key: t.key)])
        .then((res) {
      _trashing.removeAll(sending);
      if (res.failed > 0) {
        final failed = {for (final f in res.failedTargets) SelKey(f.lib, f.key)};
        bulkError = '${res.failed}件をゴミ箱に移せませんでした';
        reinsertRows([
          for (final r in rows)
            if (failed.contains(selKeyOf(r.item, lib))) r,
        ]);
        _saveSnapshot(lib);
      }
      return res;
    });
    return PendingTrash(targets.length, rows, done);
  }

  /// 「元に戻す」。外した行はすぐ元の位置へ戻し、ゴミ箱へ送り終わるのを待ってから戻す。
  /// 戻せなかった行は外し直す（404 は別の所で先に戻されたので残す）。
  Future<RestoreOutcome> undoTrash(String lib, PendingTrash p) async {
    reinsertRows(p.rows);
    final res = await p.done;
    final out = await restoreAll(api, res.receipts);
    final gone = <SelKey>{
      for (final r in res.receipts)
        if (out.failures[r.trashKey] case final st? when st != 404)
          SelKey(r.lib, r.key),
      // trashKey を返さん古い Worker の分は戻す手段が無い
      for (final u in res.unrestorable) SelKey(u.lib, u.key),
    };
    if (gone.isNotEmpty) removeRows((it) => gone.contains(selKeyOf(it, lib)));
    _saveSnapshot(lib);
    if (res.unrestorable.isEmpty) return out;
    return RestoreOutcome(
      total: out.total + res.unrestorable.length,
      restored: out.restored,
      conflict: out.conflict,
      readOnly: out.readOnly,
      notFound: out.notFound,
      other: out.other + res.unrestorable.length,
      failures: out.failures,
    );
  }

  /// サムネ未生成の画像を1枚ずつ原本取得→縮小→PUTでバックフィル。
  /// 一斉に投げると原本の取得が表示用サムネの取得と回線を奪い合い、切替直後の一覧が詰まる。
  /// KMP 版と同じく1本ずつ順番に流す。
  void backfillThumbs(
    String lib, {
    required Future<Uint8List?> Function(MediaItem) makeThumb,
    Future<void> Function(MediaItem)? onThumbStored,
  }) {
    // 前に調べた所より後ろの行だけを調べる。全件をなめ直すと届くたびに重くなる（#25 作業2）
    final targets = [
      for (var i = _backfillScanned; i < items.length; i++)
        if (!items[i].thumbStored &&
            (items[i].isImage || items[i].isVideo) &&
            // 上限を超える原本は補完に積まない（#1 作業2）。積まない行は
            // thumbTried にも入れず失敗にも数えない。一覧の行の size で取る前に弾く
            !(items[i].isImage &&
                (items[i].size ?? 0) > maxThumbSourceBytes) &&
            thumbTried.add('${items[i].lib ?? lib}:${items[i].key}'))
          items[i],
    ];
    _backfillScanned = items.length;
    if (targets.isEmpty) return;
    _backfillQueue.addAll(targets.map((t) => (lib: lib, item: t)));
    if (_backfilling) return;
    _backfilling = true;
    () async {
      // 画像は一覧の時点で原本由来の thumbUrl を持つので再取得は要らない。
      // 動画だけ thumbUrl が null のままなので、作れた時だけその行の署名URLを引き直す
      String? videoLib;
      final storedVideos = <String>{};
      while (_backfillQueue.isNotEmpty && !_disposed) {
        final next = _backfillQueue.removeAt(0);
        try {
          final thumb = await makeThumb(next.item);
          if (thumb != null && thumb.isNotEmpty) {
            await api.putThumb(next.item.lib ?? next.lib, next.item.key, thumb);
            if (next.item.isVideo) {
              videoLib = next.lib;
              storedVideos.add(_idOf(next.item, next.lib));
            }
            await onThumbStored?.call(next.item);
          }
        } catch (e) {
          thumbBackfillFailures++;
          debugPrint('thumb backfill failed ($thumbBackfillFailures): '
              '${next.item.key}: $e');
        }
      }
      // 引き直しは待たずに投げる。待つ間に来た呼び出しがキューに積まれたまま取り残されるため
      _backfilling = false;
      final lib = videoLib;
      if (lib != null && !_disposed) {
        unawaited(_adoptStoredThumbs(lib, storedVideos));
      }
    }();
  }

  String _idOf(MediaItem it, String fallbackLib) =>
      '${it.lib ?? fallbackLib}:${it.key}';

  /// サムネを保存できた動画の行だけを、サーバーの最新の行に差し替える。
  /// refresh() は先頭 1 ページに巻き戻して続きページを捨て、スクロール位置が飛ぶので使わない。
  /// 保存できたキーごとに objectAt で 1 件だけ引くので、読み込み済みの件数によらず 1 キー 1 回で済む。
  Future<void> _adoptStoredThumbs(String lib, Set<String> ids) async {
    final e = epoch;
    var changed = false;
    for (final id in ids) {
      if (e != epoch || _disposed) return;
      // id は「lib:key」で key に : が入りうるので、一覧の行から key を拾う
      final row = items.where((it) => _idOf(it, lib) == id).firstOrNull;
      if (row == null) continue;
      try {
        final fresh = await api.objectAt(lib, row.key);
        if (e != epoch) return;
        if (fresh == null || !kind.matches(fresh)) continue;
        items = [
          for (final it in items)
            if (_idOf(it, lib) == id) fresh else it,
        ];
        changed = true;
      } catch (_) {
        // 引けなかった行はサムネ無しのまま。次に一覧を取り直した時に揃う
      }
    }
    if (changed) notifyListeners();
  }

  final List<({String lib, MediaItem item})> _backfillQueue = [];
  bool _backfilling = false;
  bool _disposed = false;

  @override
  void notifyListeners() {
    // 画面を閉じた後に通信が返っても落ちんようにする（ロック画面へ切り替わった時など）
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _backoffTimer?.cancel();
    super.dispose();
  }
}

/// 一覧から先に外した1行。[prevId] は外す直前に1つ前にあった行で、戻す時の目印にする。
class RemovedRow {
  final MediaItem item;
  final int index;
  final String? prevId;
  const RemovedRow(this.item, this.index, this.prevId);
}

/// 先に一覧から外し、裏でゴミ箱へ送っている途中の操作。
class PendingTrash {
  /// 送った件数（読み込み前の行も含む）。「N件をゴミ箱に移しました」に使う
  final int count;
  final List<RemovedRow> rows;

  /// ゴミ箱へ送り終わった結果。戻すための trashKey はここで揃う
  final Future<TrashOutcome> done;
  const PendingTrash(this.count, this.rows, this.done);
}
