import 'package:dio/dio.dart';

import '../api/models.dart';
import 'api_trace.dart';
import 'trace.dart';

/// 例外から診断ログへ出してよい値だけを取り出す。
/// message・request には写真の key や URL が入りうるので使わない。
String errorLabel(Object? error) {
  final (status, kind, code) = switch (error) {
    ApiError e => (e.status, e.kind, e.code),
    DioException e => (e.response?.statusCode ?? 0, dioErrorKind(e), null),
    _ => (0, null, null),
  };
  return [
    '${error.runtimeType}',
    if (status > 0) 'HTTP $status',
    ?kind,
    if (code != null) safeTraceErrorCode(code),
  ].join(' ');
}
