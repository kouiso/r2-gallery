import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/transfer/net_policy.dart';
import 'package:r2_gallery/src/transfer/net_state.dart';

const _mobile =
    NetState(online: true, wifi: false, metered: true, dataSaver: false);
const _meteredWifi =
    NetState(online: true, wifi: true, metered: true, dataSaver: false);
const _saverMobile =
    NetState(online: true, wifi: false, metered: true, dataSaver: true);
const _saverServed = NetState(
    online: true,
    wifi: false,
    metered: true,
    dataSaver: true,
    serviceRunning: true);

void main() {
  const uploadOnly = TransferNetPolicy(uploadWifiOnly: true);
  const downloadOnly = TransferNetPolicy(downloadWifiOnly: true);
  const both =
      TransferNetPolicy(uploadWifiOnly: true, downloadWifiOnly: true);

  NetWait? wait(NetState net,
          {TransferNetPolicy policy = const TransferNetPolicy(),
          TransferLeg leg = TransferLeg.upload,
          bool foreground = true}) =>
      transferWait(net, policy, leg, foreground: foreground);

  test('Wi‑Fi 限定のアップロードはモバイル回線で待つ', () {
    expect(wait(_mobile, policy: uploadOnly), NetWait.wifi);
    expect(wait(_mobile, policy: downloadOnly, leg: TransferLeg.download),
        NetWait.wifi);
  });

  test('設定が無ければモバイル回線でも動く', () {
    expect(wait(_mobile), isNull);
    expect(wait(_mobile, leg: TransferLeg.download), isNull);
  });

  test('ダウンロードの設定はアップロードに効かない', () {
    expect(wait(_mobile, policy: downloadOnly), isNull);
    expect(wait(_mobile, policy: uploadOnly, leg: TransferLeg.download),
        isNull);
  });

  test('従量制の Wi‑Fi は Wi‑Fi として扱う', () {
    expect(wait(_meteredWifi, policy: both), isNull);
  });

  test('省データで従量制、裏にいる時は待つ', () {
    expect(wait(_saverMobile, foreground: false), NetWait.dataSaver);
  });

  // 前面サービス（dataSync）を張っている間は、省データでも OS が裏の通信を通す（#27 の emulator で確かめた）
  test('省データでも、サービスを張っている間は裏でも待たない', () {
    expect(wait(_saverServed, foreground: false), isNull);
    // Wi‑Fi 限定はサービスがあっても変わらない
    expect(wait(_saverServed, policy: uploadOnly, foreground: false),
        NetWait.wifi);
  });

  test('省データでも前面なら待たない', () {
    expect(wait(_saverMobile), isNull);
  });

  test('省データでも従量制でなければ待たない', () {
    const net =
        NetState(online: true, wifi: true, metered: false, dataSaver: true);
    expect(wait(net, foreground: false), isNull);
  });

  test('優先の順は offline、wifi、dataSaver', () {
    const gone =
        NetState(online: false, wifi: false, metered: true, dataSaver: true);
    expect(wait(gone, policy: both, foreground: false), NetWait.offline);
    expect(
        wait(_saverMobile, policy: both, foreground: false), NetWait.wifi);
  });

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
    expect(
      NetState.fromEvent(<Object?, Object?>{
        'online': true,
        'wifi': false,
        'metered': true,
        'dataSaver': true,
        'serviceRunning': true,
      }),
      _saverServed,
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
