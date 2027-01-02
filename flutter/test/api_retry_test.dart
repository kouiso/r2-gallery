import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/diag/api_trace.dart';

/// 呼ばれたメソッドを記録し、あらかじめ並べた応答（例外 or ステータス）を順に返す。
class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.script, {this.echoTrace = false});
  final List<Object> script;
  final bool echoTrace;
  final List<String> methods = [];
  final List<String?> traces = [];
  final List<RequestOptions> sent = [];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    sent.add(options);
    methods.add(options.method);
    traces.add(options.headers['x-r2g-trace-id'] as String?);
    final step = script.length >= methods.length
        ? script[methods.length - 1]
        : script.last;
    if (step is int) {
      return ResponseBody.fromString(
        jsonEncode({'libraries': <Object>[]}),
        step,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
          if (echoTrace) 'x-r2g-trace-id': ['server-trace-123456'],
        },
      );
    }
    throw DioException.connectionError(
        requestOptions: options, reason: 'boom');
  }

  @override
  void close({bool force = false}) {}
}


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
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
        if (echoTrace) 'x-r2g-trace-id': ['server-trace-123456'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

const _fail = 'connection-error';

(ApiClient, _ScriptedAdapter) _client(List<Object> script) {
  final adapter = _ScriptedAdapter(script);
  final dio = Dio()..httpClientAdapter = adapter;
  final api = ApiClient(dio: dio, retryDelay: Duration.zero)
    ..setConnection(const Connection('https://w.example', 'tk'));
  return (api, adapter);
}

void main() {
  test('GET は接続エラーを 2 回まで再試行して、通れば成功にする', () async {
    final (api, adapter) = _client([_fail, _fail, 200]);
    final libs = await api.libraries();
    expect(libs, isEmpty);
    expect(adapter.methods, ['GET', 'GET', 'GET']);
  });

  test('GET は 2 回再試行してもだめなら ApiError で返す（それ以上は粘らない）', () async {
    final (api, adapter) = _client([_fail]);
    await expectLater(api.libraries(), throwsA(isA<ApiError>()));
    expect(adapter.methods.length, 3);
  });

  test('GET は 5xx も再試行する', () async {
    final (api, adapter) = _client([503, 200]);
    await api.libraries();
    expect(adapter.methods.length, 2);
  });

  test('GET でも 4xx は再試行しない', () async {
    final (api, adapter) = _client([404, 200]);
    await expectLater(api.libraries(), throwsA(isA<ApiError>()));
    expect(adapter.methods.length, 1);
  });

  test('POST は接続エラーでも再試行しない（二重実行になり得る）', () async {
    final (api, adapter) = _client([_fail, 200]);
    await expectLater(api.trash('review', 'a.jpg'), throwsA(isA<ApiError>()));
    expect(adapter.methods, ['POST']);
  });

  test('PUT は接続エラー・5xx のどちらでも再試行しない（ストリーム本文は再送できない）', () async {
    final (api, adapter) = _client([_fail, 200]);
    await expectLater(
        api.putThumb('review', 'a.jpg', Uint8List.fromList([1, 2, 3])),
        throwsA(isA<ApiError>()));
    final (api2, adapter2) = _client([503, 200]);
    await expectLater(
        api2.putObject('review', 'a.jpg', Uint8List.fromList([1, 2, 3]),
            'image/jpeg'),
        throwsA(isA<ApiError>()));
    expect(adapter.methods, ['PUT']);
    expect(adapter2.methods, ['PUT']);
  });

  test('Worker への呼び出しには Trace ID を付け、GET の再試行では同じ ID を使う', () async {
    final (api, adapter) = _client([_fail, 200]);
    await api.libraries();
    expect(adapter.traces.length, 2);
    expect(adapter.traces[0], matches(r'^[A-Za-z0-9_-]{16,80}$'));
    expect(adapter.traces[1], adapter.traces[0]);
  });

  test('POST と PUT にも Trace ID を付ける', () async {
    final (api, adapter) = _client([200, 200]);
    try {
      await api.trash('review', 'a.jpg');
    } catch (_) {}
    try {
      await api.putThumb('review', 'a.jpg', Uint8List.fromList([1, 2, 3]));
    } catch (_) {}
    expect(adapter.traces.length, 2);
    expect(adapter.traces[0], matches(r'^[A-Za-z0-9_-]{16,80}$'));
    expect(adapter.traces[1], matches(r'^[A-Za-z0-9_-]{16,80}$'));
  });

  test('大きい物の multipart 送信は create・part・complete を同じ Trace ID で追う', () async {
    final adapter = _MultipartAdapter();
    final api = ApiClient(dio: Dio()..httpClientAdapter = adapter)
      ..setConnection(const Connection('https://w.example', 'tk'));
    await api.putLargeObject(
      'review',
      'movie.mp4',
      Uint8List.fromList([1, 2, 3]),
      'video/mp4',
    );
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


  test('Web 互換待ちの multipart は echo の Trace ID を part と complete へ引き継ぐ', () async {
    final adapter = _MultipartAdapter(echoTrace: true);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example', 'tk'));

    await api.putLargeObject(
      'review',
      'movie.mp4',
      Uint8List.fromList([1, 2, 3]),
      'video/mp4',
    );

    expect(adapter.traces, [
      isNull,
      'server-trace-123456',
      'server-trace-123456',
    ]);
  });

  test('Web 互換待ちでは echo が見えるまで Trace ID を送らず、見えた後は付ける', () async {
    final adapter = _ScriptedAdapter([200, 200], echoTrace: true);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example', 'tk'));

    await api.libraries();
    await api.libraries();

    expect(adapter.traces[0], isNull);
    expect(adapter.traces[1], matches(r'^[A-Za-z0-9_-]{16,80}$'));
  });

  test('Web 互換確認の前に応答なしで失敗しても、記録に使う ID を残す', () async {
    final adapter = _ScriptedAdapter(['offline']);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example', 'tk'));

    await expectLater(api.libraries(), throwsA(isA<ApiError>()));

    expect(adapter.traces, everyElement(isNull));
    final recorded = adapter.sent.map((o) => o.extra['r2gTrace']).toList();
    expect(recorded.first, matches(r'^[A-Za-z0-9_-]{16,80}$'));
    expect(recorded.toSet(), hasLength(1));
  });

  test('応答なしの失敗の後でも、再試行で返った echo を採る', () async {
    final adapter = _ScriptedAdapter(['offline', 200, 200], echoTrace: true);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example', 'tk'));

    await api.libraries();
    await api.libraries();

    expect(adapter.sent[1].extra['r2gTrace'], 'server-trace-123456');
    expect(adapter.traces.take(2), everyElement(isNull));
    expect(adapter.traces[2], matches(r'^[A-Za-z0-9_-]{16,80}$'));
  });

  test('署名 URL の応答なしの失敗には ID を付けない', () async {
    final adapter = _ScriptedAdapter(['offline']);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example', 'tk'));
    final out = File('${Directory.systemTemp.path}/r2-signed-media-fail.bin');

    await expectLater(
        api.downloadToFile('https://w.example/m/lib/v1/photo.jpg', out.path),
        throwsA(anything));

    expect(adapter.sent, isNotEmpty);
    expect(adapter.sent.map((o) => o.extra['r2gTrace']), everyElement(isNull));
  });

  test('Web 互換確認の echo を GET の再試行へ引き継ぐ', () async {
    final adapter = _ScriptedAdapter([503, 200], echoTrace: true);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example', 'tk'));

    await api.libraries();

    expect(adapter.traces, [isNull, 'server-trace-123456']);
  });

  test('Web 互換確認の echo をサムネ形式の再送へ引き継ぐ', () async {
    final adapter = _ScriptedAdapter([415, 200], echoTrace: true);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example', 'tk'));

    await api.putThumb('review', 'a.jpg', Uint8List.fromList([0xff, 0xd8, 0xff, 1]));

    expect(adapter.traces, [isNull, 'server-trace-123456']);
  });

  test('Web 互換待ちで echo の無い旧 Worker へは Trace ID を付けない', () async {
    final adapter = _ScriptedAdapter([200, 200]);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example', 'tk'));

    await api.libraries();
    await api.libraries();

    expect(adapter.traces, [isNull, isNull]);
  });

  test('Web 互換待ちでは大文字 host と既定 port の揺れでも Trace ID を外す', () async {
    final adapter = _ScriptedAdapter([200]);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://W.EXAMPLE:443', 'tk'));

    await api.libraries();

    expect(adapter.traces, [isNull]);
  });

  test('写真の key に API と同名の区間があっても署名取得へ Trace ID を付けない', () async {
    final adapter = _ScriptedAdapter([200]);
    final api = ApiClient(dio: Dio()..httpClientAdapter = adapter)
      ..setConnection(const Connection('https://w.example', 'tk'));
    final out = File('${Directory.systemTemp.path}/r2-signed-media-test.bin');

    await api.downloadToFile(
        'https://w.example/m/lib/folder/v1/photo.jpg', out.path);

    expect(adapter.traces, [isNull]);
  });

  test('Web 互換確認は同じ origin でも接続先の path ごとに分ける', () async {
    final adapter = _ScriptedAdapter([200, 200, 200], echoTrace: true);
    final api = ApiClient(
      dio: Dio()..httpClientAdapter = adapter,
      retryDelay: Duration.zero,
      tracePolicy: ApiTracePolicy(waitForServerEcho: true),
    )..setConnection(const Connection('https://w.example/current', 'tk'));

    await api.libraries();
    await api.probeOutcome('https://w.example/legacy', 'tk');
    await api.libraries();

    expect(adapter.traces[0], isNull);
    expect(adapter.traces[1], isNull);
    expect(adapter.traces[2], matches(r'^[A-Za-z0-9_-]{16,80}$'));
  });

  test('接続確認にも Trace ID を付ける', () async {
    final (api, adapter) = _client([200]);
    await api.probe('https://new.example', 'tk');
    expect(adapter.traces.length, 1);
    expect(adapter.traces[0], matches(r'^[A-Za-z0-9_-]{16,80}$'));
  });

  test('壊れた接続先文字列でも診断の正規化は API 呼び出しを止めない', () {
    expect(normalizeTraceEndpoint('http://[::1'), 'http://[::1');
    expect(normalizeTraceEndpoint('https://W.EXAMPLE:443/'), 'https://w.example');
  });

  test('接続先がパス付きでも Worker API に Trace ID を付ける', () async {
    final adapter = _ScriptedAdapter([200]);
    final api = ApiClient(dio: Dio()..httpClientAdapter = adapter)
      ..setConnection(const Connection('https://w.example/proxy', 'tk'));
    await api.libraries();
    expect(adapter.traces.length, 1);
    expect(adapter.traces[0], matches(r'^[A-Za-z0-9_-]{16,80}$'));
  });
}
