import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/transfer/net_state.dart';

void main() {
  test('NetState.fromEvent は bool と Map を読む', () {
    expect(NetState.fromEvent(true), NetState.unknownOnline);
    expect(NetState.fromEvent(false), NetState.offline);
    // 実機の channel は型引数の無い Map を渡すので、同じ形で確かめる
    expect(
      NetState.fromEvent(<Object?, Object?>{
        'online': true,
        'wifi': false,
        'metered': true,
        'dataSaver': true,
      }),
      const NetState(
          online: true, wifi: false, metered: true, dataSaver: true),
    );
    // 読めない欄で Wi‑Fi 扱いにすると、限定の行がモバイル回線へ漏れる
    expect(
      NetState.fromEvent(<Object?, Object?>{'online': true, 'wifi': 'yes'}),
      const NetState(
          online: true, wifi: false, metered: false, dataSaver: false),
    );
    expect(NetState.fromEvent(<Object?, Object?>{'online': 1}), isNull);
    expect(NetState.fromEvent(<Object?, Object?>{}), isNull);
    expect(NetState.fromEvent('x'), isNull);
    expect(NetState.fromEvent(null), isNull);
  });
}
