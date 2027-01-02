import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/diag/diag_log.dart';
import 'package:r2_gallery/src/diag/trace.dart';

void main() {
  test('診断記録は同じ envelope を持つ', () {
    final j = diagEnvelope('app', 'api.done', {'trace': 'tr'}, at: 123);
    expect(j['v'], 1);
    expect(j['src'], 'app');
    expect(j['ev'], 'api.done');
    expect(j['at'], 123);
    expect(j['trace'], 'tr');
  });

  test('項目側は envelope の共通キーを上書きできない', () {
    final j = diagEnvelope('worker', 'http', {'v': 9, 'src': 'x', 'ev': 'y', 'at': 1}, at: 123);
    expect(j['v'], 1);
    expect(j['src'], 'worker');
    expect(j['ev'], 'http');
    expect(j['at'], 123);
  });

  test('Trace ID は Worker へそのまま通せる形で毎回変わる', () {
    final a = newTraceId();
    final b = newTraceId();
    expect(a, isNot(b));
    expect(a, matches(r'^[A-Za-z0-9_-]{16,80}$'));
  });

  test('失敗種別は key を畳んだ動的な値から種別だけを残す', () {
    expect(safeTraceErrorCode('checksum_mismatch'), 'checksum_mismatch');
    expect(
      safeTraceErrorCode('not_in_library: private/secret-photo.jpg'),
      'not_in_library',
    );
    expect(safeTraceErrorCode('bad value/private-photo.jpg'), 'dynamic_error');
  });

  test('path はアルバムの id だけを伏せる', () {
    expect(safeTracePath('/v1/a/albums/%E5%AE%B6%E6%97%8F'), '/v1/a/albums/:id');
    expect(safeTracePath('/v1/a/albums/trip-2026/items/remove'), '/v1/a/albums/:id/items/remove');
    expect(safeTracePath('/proxy/v1/a/albums/trip/order'), '/proxy/v1/a/albums/:id/order');
    expect(safeTracePath('/v1/a/albums'), '/v1/a/albums');
    expect(safeTracePath('/v1/a/folders'), '/v1/a/folders');
  });
}
