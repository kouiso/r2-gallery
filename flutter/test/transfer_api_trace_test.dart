import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/diag/api_trace.dart';
import 'package:r2_gallery/src/transfer/transfer_api.dart';

const _echoTrace = 'server-trace-123456';

class _MultipartAdapter implements HttpClientAdapter {
  _MultipartAdapter({this.echoTrace = false});
  final bool echoTrace;
  final List<String?> traces = [];
  final List<String> paths = [];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    await requestStream?.drain<void>();
    traces.add(options.headers['x-r2g-trace-id'] as String?);
    paths.add('${options.method} ${options.uri.path}');
    final Object body = switch (options.method) {
      'POST' when options.uri.path.endsWith('/multipart') => {'uploadId': 'u'},
      'PUT' when options.uri.path.endsWith('/multipart/part') => {
          'partNumber': 1,
          'etag': 'e',
        },
      'POST' when options.uri.path.endsWith('/multipart/complete') => {
          'key': 'movie.mp4',
          'size': 3,
        },
      _ => <String, Object>{},
    };
    return ResponseBody.fromString(jsonEncode(body), 200, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
      if (echoTrace) 'x-r2g-trace-id': [_echoTrace],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('転送キューの multipart も create・part・complete を同じ Trace ID で追う', () async {
    final adapter = _MultipartAdapter();
    final api = ApiClient()
      ..setConnection(const Connection('https://w.example', 'tk'));
    final transfer = ApiClientTransferApi(api, dio: Dio()..httpClientAdapter = adapter);

    final uploadId = await transfer.multipartCreate('review', 'movie.mp4', 'video/mp4');
    await transfer.putPart('review', 'movie.mp4', uploadId, 1, Uint8List.fromList([1, 2, 3]));
    await transfer.multipartComplete('review', 'movie.mp4', uploadId, [UploadPart(1, 'e')]);

    expect(adapter.paths, [
      'POST /v1/review/objects/multipart',
      'PUT /v1/review/objects/multipart/part',
      'POST /v1/review/objects/multipart/complete',
    ]);
    expect(adapter.traces.length, 3);
    expect(adapter.traces[0], matches(r'^[A-Za-z0-9_-]{16,80}$'));
    expect(adapter.traces[1], adapter.traces[0]);
    expect(adapter.traces[2], adapter.traces[0]);
  });

  test('サイズを確かめる完了も同じ Trace ID で追う', () async {
    final adapter = _MultipartAdapter();
    final apiDio = Dio()..httpClientAdapter = adapter;
    final api = ApiClient(dio: apiDio)
      ..setConnection(const Connection('https://w.example', 'tk'));
    final transfer = ApiClientTransferApi(api, dio: Dio()..httpClientAdapter = adapter);

    final uploadId = await transfer.multipartCreate('review', 'movie.mp4', 'video/mp4');
    await transfer.putPart('review', 'movie.mp4', uploadId, 1, Uint8List.fromList([1, 2, 3]));
    await transfer.multipartComplete('review', 'movie.mp4', uploadId, [UploadPart(1, 'e')],
        expectedSize: 3);

    expect(adapter.paths, [
      'POST /v1/review/objects/multipart',
      'PUT /v1/review/objects/multipart/part',
      'POST /v1/review/objects/multipart/complete',
    ]);
    expect(adapter.traces.length, 3);
    expect(adapter.traces[1], adapter.traces[0]);
    expect(adapter.traces[2], adapter.traces[0]);
  });

  test('Web 互換待ちの create は echo の Trace ID を part へ引き継ぐ', () async {
    final adapter = _MultipartAdapter(echoTrace: true);
    final api = ApiClient(tracePolicy: ApiTracePolicy(waitForServerEcho: true))
      ..setConnection(const Connection('https://w.example', 'tk'));
    final transfer = ApiClientTransferApi(api, dio: Dio()..httpClientAdapter = adapter);

    final uploadId = await transfer.multipartCreate('review', 'movie.mp4', 'video/mp4');
    await transfer.putPart('review', 'movie.mp4', uploadId, 1, Uint8List.fromList([1, 2, 3]));

    expect(adapter.traces, [isNull, _echoTrace]);
  });

  test('中止した uploadId の Trace ID は破棄する', () async {
    final adapter = _MultipartAdapter();
    final api = ApiClient()
      ..setConnection(const Connection('https://w.example', 'tk'));
    final transfer = ApiClientTransferApi(api, dio: Dio()..httpClientAdapter = adapter);

    final uploadId = await transfer.multipartCreate('review', 'movie.mp4', 'video/mp4');
    await transfer.multipartAbort('review', 'movie.mp4', uploadId);
    await transfer.multipartAbort('review', 'movie.mp4', uploadId);

    expect(adapter.traces.length, 3);
    expect(adapter.traces[1], adapter.traces[0]);
    expect(adapter.traces[2], isNot(adapter.traces[0]));
  });
}
