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
}
