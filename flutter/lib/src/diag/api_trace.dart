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
  final Set<String> _supportedOrigins = {};

  bool canSendTrace(Uri uri) =>
      !_waitForServerEcho || _supportedOrigins.contains(uri.origin);

  void observeResponse(Response? response) {
    if (response == null) return;
    if (response.headers.value(ApiTraceInterceptor.header) != null) {
      _supportedOrigins.add(response.requestOptions.uri.origin);
    }
  }
}

/// Worker の API 呼び出しだけに Trace ID を付ける。
/// 署名 URL の `/m/`・`/t/`・`/v/` は写真の key が path に出るため、ここでは記録しない。
class ApiTraceInterceptor extends Interceptor {
  ApiTraceInterceptor(this._endpoint, this._policy);

  static const header = 'x-r2g-trace-id';
  final String? Function() _endpoint;
  final ApiTracePolicy _policy;

  bool _isApiPath(String path) =>
      RegExp(r'(^|/)(v1|access)/').hasMatch(path);

  bool _isWorkerApi(RequestOptions options) {
    // 接続先は reverse proxy の下のパスを含められる。先頭固定だと `/proxy/v1/...` を
    // API と判定できず、実際の送信だけ記録から抜ける
    if (options.headers[header] is String) {
      return _isApiPath(options.uri.path);
    }
    final endpoint = _endpoint();
    if (endpoint == null) return false;
    final base = endpoint.replaceAll(RegExp(r'/+$'), '');
    final url = options.uri.toString();
    if (url != base && !url.startsWith('$base/')) return false;
    return _isApiPath(options.uri.path);
  }

  void _mark(String ev, RequestOptions options,
      {int? status, String? kind, String? code}) {
    final trace = options.extra['r2gTrace'] as String?;
    final started = options.extra['r2gTraceStart'] as int?;
    if (trace == null || started == null) return;
    PerfLog.mark(ev, {
      'trace': trace,
      'method': options.method,
      'path': options.uri.path,
      'ms': DateTime.now().millisecondsSinceEpoch - started,
      'status': ?status,
      'kind': ?kind,
      'code': ?code,
    });
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (!_isWorkerApi(options)) {
      handler.next(options);
      return;
    }
    if (!_policy.canSendTrace(options.uri)) {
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
    final body = err.response?.data;
    _mark(
      'api.fail',
      err.requestOptions,
      status: err.response?.statusCode,
      kind: dioErrorKind(err),
      code: body is Map && body['error'] is String ? body['error'] as String : null,
    );
    handler.next(err);
  }
}
