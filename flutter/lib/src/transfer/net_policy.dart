import 'net_state.dart';

/// 利用者が選ぶ回線の条件。既定は今まで通りモバイル回線でも動く。
class TransferNetPolicy {
  const TransferNetPolicy(
      {this.uploadWifiOnly = false, this.downloadWifiOnly = false});

  final bool uploadWifiOnly, downloadWifiOnly;
}

enum TransferLeg { upload, download }

enum NetWait { offline, wifi, dataSaver }

/// 動いてよければ null。待つなら理由
NetWait? transferWait(
  NetState net,
  TransferNetPolicy policy,
  TransferLeg leg, {
  required bool foreground,
}) {
  if (!net.online) return NetWait.offline;
  final wifiOnly = switch (leg) {
    TransferLeg.upload => policy.uploadWifiOnly,
    TransferLeg.download => policy.downloadWifiOnly,
  };
  // 従量制は見ない。設定の名前（Wi‑Fi接続時のみ）と違う止め方をしないため
  if (wifiOnly && !net.wifi) return NetWait.wifi;
  // OS が裏の通信を止めるので、始めても失敗するだけ。ただし前面サービスを張っている間は通る
  final restricted = net.dataSaver && net.metered && !net.serviceRunning;
  if (restricted && !foreground) return NetWait.dataSaver;
  return null;
}
