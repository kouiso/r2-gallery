import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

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

/// Worker の API 呼び出しだけに Trace ID を付ける。
/// 署名 URL の `/m/`・`/t/`・`/v/` は写真の key が path に出るため、ここでは記録しない。
class ApiTraceInterceptor extends Interceptor {
  ApiTraceInterceptor(this._endpoint);

  static const header = 'x-r2g-trace-id';
  final String? Function() _endpoint;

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
    final trace = options.headers[header] is String
        ? options.headers[header] as String
        : newTraceId();
    options.headers[header] = trace;
    options.extra['r2gTrace'] = trace;
    options.extra['r2gTraceStart'] = DateTime.now().millisecondsSinceEpoch;
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    _mark('api.done', response.requestOptions, status: response.statusCode);
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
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
