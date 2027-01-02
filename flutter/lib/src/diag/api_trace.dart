import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'perf_log.dart';
import 'trace.dart';

bool isDisconnectError(Object? e) =>
    e is SocketException || e is HttpException || e is TimeoutException;

/// [ApiError.kind] に入れる失敗の種類。Dio は送受信の途中の切断も、証明書の誤りや壊れた応答も
/// unknown にまとめるので、切断だけは通信断の種類に寄せて呼び手が待てるようにする。
String dioErrorKind(DioException e) =>
    e.type == DioExceptionType.unknown && isDisconnectError(e.error)
        ? DioExceptionType.connectionError.name
        : e.type.name;

/// Web 版が旧い Worker へ繋がった時、独自ヘッダを最初から足すと CORS の事前確認で
/// 一覧取得そのものが止まる。応答に echo が見えた新しい Worker へだけヘッダを出す。
class ApiTracePolicy {
  ApiTracePolicy({bool? waitForServerEcho})
      : _waitForServerEcho = waitForServerEcho ?? kIsWeb;

  final bool _waitForServerEcho;
  final Set<String> _supportedEndpoints = {};

  bool canSendTrace(String endpoint) =>
      !_waitForServerEcho || _supportedEndpoints.contains(endpoint);

  void observeResponse(Response? response) {
    if (response == null) return;
    final endpoint = response.requestOptions.extra['r2gTraceEndpoint'];
    if (endpoint is String &&
        response.headers.value(ApiTraceInterceptor.header) != null) {
      _supportedEndpoints.add(endpoint);
    }
  }
}

String normalizeTraceEndpoint(String endpoint) {
  // 大文字の host や既定 port は Uri が正規形へ落とす。生の接続先文字列のまま比べると、
  // 同じ Worker なのに API と判定できず互換待ちのヘッダだけが残る
  // 壊れた接続先の判定で診断が本処理を止めないよう、解釈できない文字列は生のまま比較へ残す
  final parsed = Uri.tryParse(endpoint);
  final normalized = parsed == null ? endpoint : parsed.toString();
  return normalized.replaceAll(RegExp(r'/+$'), '');
}

/// Worker の API 呼び出しだけに Trace ID を付ける。
/// 署名 URL の `/m/`・`/t/`・`/v/` は写真の key が path に出るため、ここでは記録しない。
class ApiTraceInterceptor extends Interceptor {
  ApiTraceInterceptor(this._endpoint, this._policy);

  static const header = 'x-r2g-trace-id';
  final String? Function() _endpoint;
  final ApiTracePolicy _policy;

  String? _targetEndpoint(RequestOptions options) {
    final explicit = options.extra['r2gTraceEndpoint'];
    if (explicit is String) return normalizeTraceEndpoint(explicit);
    final active = _endpoint();
    return active == null ? null : normalizeTraceEndpoint(active);
  }

  bool _isWorkerApi(RequestOptions options, String endpoint) {
    // 接続先は reverse proxy の下のパスを含められる。先頭固定だと `/proxy/v1/...` を
    // API と判定できず、実際の送信だけ記録から抜ける
    final url = options.uri.toString();
    if (url != endpoint && !url.startsWith('$endpoint/')) return false;
    // 署名 media の key は `v1` や `access` という区間を含められる。path 全体を探すと
    // 写真の key を診断ログへ残すので、接続先を外した先頭の API 区間だけを見る
    final rest = url == endpoint ? '' : url.substring(endpoint.length);
    final path = rest.replaceFirst(RegExp(r'^/+'), '/');
    return path == '/v1' ||
        path.startsWith('/v1/') ||
        path == '/access' ||
        path.startsWith('/access/');
  }

  void _mark(String ev, RequestOptions options,
      {int? status, String? kind, String? code}) {
    final trace = options.extra['r2gTrace'] as String?;
    final started = options.extra['r2gTraceStart'] as int?;
    if (trace == null || started == null) return;
    PerfLog.mark(ev, {
      'trace': trace,
      'method': options.method,
      'path': safeTracePath(options.uri.path),
      'ms': DateTime.now().millisecondsSinceEpoch - started,
      'status': ?status,
      'kind': ?kind,
      'code': ?code,
    });
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final endpoint = _targetEndpoint(options);
    if (endpoint == null || !_isWorkerApi(options, endpoint)) {
      handler.next(options);
      return;
    }
    options.extra['r2gTraceEndpoint'] = endpoint;
    if (!_policy.canSendTrace(endpoint)) {
      // 応答が1つも返らない失敗には echo が無い。手元の記録に使う ID を控えておく。
      // `r2gTrace` に入れると後から返る echo を採れないので、別の欄にする
      options.extra['r2gTraceLocal'] = options.headers[header] ?? newTraceId();
      options.headers.remove(header);
      // 新しい Worker は inbound が無くても応答へ ID を返す。その echo を拾えば、
      // 互換確認の最初の1回もアプリと Worker の記録を結べる
      options.extra['r2gTraceStart'] = DateTime.now().millisecondsSinceEpoch;
      handler.next(options);
      return;
    }
    final trace = options.headers[header] is String
        ? options.headers[header] as String
        : newTraceId();
    options.headers[header] = trace;
    options.extra['r2gTrace'] = trace;
    options.extra['r2gTraceStart'] = DateTime.now().millisecondsSinceEpoch;
    handler.next(options);
  }

  void _adoptEcho(Response? response) {
    if (response == null) return;
    final echoed = response.headers.value(header);
    final options = response.requestOptions;
    if (echoed != null &&
        options.extra['r2gTrace'] is! String &&
        RegExp(r'^[A-Za-z0-9_-]{16,80}$').hasMatch(echoed)) {
      options.extra['r2gTrace'] = echoed;
    }
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    _policy.observeResponse(response);
    _adoptEcho(response);
    _mark('api.done', response.requestOptions, status: response.statusCode);
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    _policy.observeResponse(err.response);
    _adoptEcho(err.response);
    // 接続失敗やタイムアウトは Worker 側の記録と結べない代わりに、アプリ側の1件は残す
    if (err.response == null) {
      err.requestOptions.extra['r2gTrace'] ??=
          err.requestOptions.extra['r2gTraceLocal'];
    }
    final body = err.response?.data;
    _mark(
      'api.fail',
      err.requestOptions,
      status: err.response?.statusCode,
      kind: dioErrorKind(err),
      code: body is Map && body['error'] is String
          ? safeTraceErrorCode(body['error'] as String)
          : null,
    );
    handler.next(err);
  }
}
