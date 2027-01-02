import 'dart:async';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../diag/error_details.dart';
import '../duplicates/duplicates_screen.dart';
import '../offline/offline_screen.dart';
import '../state/app_state.dart';
import '../state/pairing.dart';
import '../store/capture_access.dart';
import '../store/lock_policy.dart';
import '../store/pin.dart';
import 'connect_edit_screen.dart';
import 'lock_gate.dart';
import 'theme.dart';

// 接続中の印。KMP 版 SuccessGreen と同じ色
const _connectedGreen = AppColors.success;

/// 設定タブ: 接続情報・ロック（画面ロック/再ロック/今すぐ/PIN）・切断。
class SettingsTab extends StatefulWidget {
  final AppState app;
  const SettingsTab({super.key, required this.app});

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.app.loadNetPolicy());
  }

  Future<void> _saveNet(Future<bool> Function(bool) save, bool v) async {
    if (await save(v) || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('設定を保存できませんでした。アプリを開き直すと元に戻ります')));
  }

  Widget _netTile(IconData icon, String title, String subtitle, bool value,
      Future<bool> Function(bool) save) {
    return SwitchListTile(
      secondary: Icon(icon, color: AppColors.accent),
      title: Text(title),
      subtitle: Text(subtitle,
          style: AppText.caption.copyWith(color: AppColors.textDim)),
      value: value,
      onChanged: (v) => _saveNet(save, v),
    );
  }

  Future<void> _editPin({required bool isNew}) async {
    final app = widget.app;
    final c1 = TextEditingController();
    final c2 = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(isNew ? 'PINを設定' : 'PINを変更'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: c1,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 8,
              decoration: const InputDecoration(labelText: '新しいPIN'),
            ),
            TextField(
              controller: c2,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 8,
              decoration: const InputDecoration(labelText: '確認用'),
            ),
            if (err != null)
              Text(err!, style: const TextStyle(color: AppColors.danger)),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('キャンセル')),
            FilledButton(
              onPressed: () async {
                if (c1.text.length < 4) {
                  setS(() => err = '4桁以上にしてください');
                  return;
                }
                if (c1.text != c2.text) {
                  setS(() => err = '一致しません');
                  return;
                }
                await PinLock.setPin(c1.text);
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('設定'),
            ),
          ],
        ),
      ),
    );
    c1.dispose();
    c2.dispose();
    if (ok == true) {
      await app.refreshPinState();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('PINを設定しました')));
      }
    }
  }

  Future<void> _removePin() async {
    final app = widget.app;
    await PinLock.removePin();
    await app.refreshPinState();
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('PINを解除しました')));
    }
  }

  Future<void> _pickGrace() async {
    final app = widget.app;
    final ms = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('再ロックまでの時間'),
        children: [
          for (final o in graceOptions)
            ListTile(
              title: Text(o.$2),
              trailing: app.relockGraceMs == o.$1
                  ? const Icon(Icons.check, color: AppColors.accent)
                  : null,
              onTap: () => Navigator.pop(ctx, o.$1),
            ),
        ],
      ),
    );
    if (ms != null) await app.setRelockGraceMs(ms);
  }

  Future<void> _openCaptureAccess() async {
    final app = widget.app;
    final opened = await app.openCaptureAccess();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(opened
            ? 'ブラウザで Cloudflare Access にサインインしてください'
            : 'ブラウザを開けませんでした')));
  }

  Widget _disconnectTile(AppState app) {
    return ListTile(
            leading: const Icon(Icons.link_off, color: AppColors.danger),
            title: const Text('切断',
                style: TextStyle(color: AppColors.danger)),
            subtitle: Text('保存した接続情報を消去します',
                style: AppText.caption.copyWith(color: AppColors.textDim)),
            onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('切断しますか？'),
                  content:
                      const Text('エンドポイントとトークンがこの端末から消えます。'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('キャンセル')),
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('切断')),
                  ],
                ),
              );
              if (ok == true) await app.disconnect();
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    // KMP版と同じく、画面ロックが使えない端末/ブラウザでは切り替えられない
    final canToggleDeviceLock = app.deviceLockAvailable;
    // 長い URL をそのまま出さず、ホスト名だけにする。トークンは決して出さない
    final conn = app.api.conn;
    final host = app.connected && conn != null ? hostOf(conn.endpoint) : null;
    var activeLibTitle = app.activeLib ?? '';
    for (final l in app.libraries) {
      if (l.id == app.activeLib) activeLibTitle = l.title;
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const SettingsHeading('接続', first: true),
        SettingsGroup(children: [
          ListTile(
            leading: Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: host != null ? _connectedGreen : AppColors.textDim,
              ),
            ),
            title: Text(host != null ? '接続中' : '未接続'),
            subtitle: host != null
                ? Text('$host · ライブラリ ${app.libraries.length}',
                    style: AppText.caption.copyWith(
                        color: AppColors.textDim))
                : Text('タップして接続先を設定',
                    style: AppText.caption.copyWith(color: AppColors.textDim)),
            // 接続中は接続先の変更へ。切断せずに直せる道を作る
            trailing: host != null
                ? const Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('変更', style: TextStyle(color: AppColors.textDim)),
                    Icon(Icons.chevron_right, color: AppColors.textDim),
                  ])
                : null,
            onTap: host != null
                ? () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => ConnectEditScreen(app: app)))
                : app.leaveBrowseOnly,
          ),
          // 切断の置き場はデザインでは別画面だが、#66 で接続先の変更が入るまで今の場所に残す
          if (app.connected) _disconnectTile(app),
        ]),
        const SettingsHeading('ロック'),
        SettingsGroup(children: [
          SwitchListTile(
            secondary: const Icon(Icons.fingerprint, color: AppColors.accent),
            title: Text('画面ロックで保護'),
            subtitle: Text(
                canToggleDeviceLock || app.deviceLockEnabled
                    ? '開くとき指紋・顔・PINを求めます'
                    : app.isWeb
                        ? 'この端末では画面ロックを使えません。PINで保護できます'
                        : '端末の設定で画面ロックを有効にしてください',
                style: AppText.caption.copyWith(
                    color: AppColors.textDim)),
            value: app.deviceLockEnabled && canToggleDeviceLock,
            onChanged: canToggleDeviceLock
                ? (on) => app.setDeviceLockEnabled(on)
                : null,
          ),
          if (supportsCaptureAccess) ...[
            if (app.captureAccessActive)
              SwitchListTile(
                key: const ValueKey('capture-protection-switch'),
                secondary: const Icon(Icons.screenshot_outlined,
                    color: AppColors.accent),
                title: const Text('スクリーンショット保護'),
                subtitle: Text('OFFにすると画面キャプチャと最近使ったアプリの一覧への表示を許可します',
                    style: AppText.caption.copyWith(color: AppColors.textDim)),
                value: app.captureProtectionEnabled,
                onChanged: app.setCaptureProtectionEnabled,
              )
            else if (app.connected)
              ListTile(
                key: const ValueKey('capture-access-manage'),
                leading: const Icon(Icons.screenshot_outlined,
                    color: AppColors.accent),
                title: const Text('スクリーンショット保護の管理'),
                subtitle: Text(
                    app.captureAccessError ??
                        'Cloudflare Access で許可を確認します',
                    style: AppText.caption.copyWith(
                        color: app.captureAccessError == null
                            ? AppColors.textDim
                            : AppColors.danger)),
                trailing: app.captureAccessChecking
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.open_in_new,
                        color: AppColors.textDim),
                onTap: app.captureAccessChecking ? null : _openCaptureAccess,
              ),
          ],
          ListTile(
            leading:
                const Icon(Icons.timer_outlined, color: AppColors.accent),
            title: const Text('再ロックまでの時間'),
            subtitle: Text('アプリを離れてからロックするまで',
                style: AppText.caption.copyWith(color: AppColors.textDim)),
            trailing: Text(graceLabel(app.relockGraceMs),
                style: const TextStyle(color: AppColors.textDim)),
            onTap: _pickGrace,
          ),
          ListTile(
            leading: const Icon(Icons.lock_outline, color: AppColors.accent),
            title: const Text('今すぐロック'),
            onTap: () => lockNowOrExplain(context, app),
          ),
          // アプリ独自PINは web だけに残す（#29）。端末側は画面ロックへ移行済み
          if (app.isWeb)
            ListTile(
              leading:
                  const Icon(Icons.pin_outlined, color: AppColors.accent),
              title: Text(app.hasPin ? 'PINを変更' : 'PINを設定'),
              subtitle: Text('画面ロックの代わりに、PINでも解除できます',
                  style:
                      AppText.caption.copyWith(color: AppColors.textDim)),
              trailing: app.hasPin
                  ? TextButton(
                      onPressed: _removePin, child: const Text('解除'))
                  : null,
              onTap: () => _editPin(isNew: !app.hasPin),
            ),
        ]),
        // web はブラウザから回線の種類が分からず、切り替えても効かないので出さない
        if (!app.isWeb) ...[
          const SettingsHeading('転送'),
          SettingsGroup(children: [
            _netTile(
                Icons.upload_outlined,
                'アップロード：Wi‑Fi接続時のみ',
                '写真・動画のアップロードと、取り込んだ物の保存。モバイル回線では待機します',
                app.netPolicy.uploadWifiOnly,
                app.setUploadWifiOnly),
            _netTile(
                Icons.download_outlined,
                'ダウンロード：Wi‑Fi接続時のみ',
                'ネットからの取り込みとオフライン保存。一覧の表示と再生は制限しません',
                app.netPolicy.downloadWifiOnly,
                app.setDownloadWifiOnly),
          ]),
        ],
        // オフライン保存は接続なしでも見る・消すので、接続の有無に関わらず出す。
        // Web など非対応の環境では中身が空になるので見出しごと出さない
        if (app.offlineSupported) ...[
          const SettingsHeading('オフライン保存'),
          OfflineSettingsCard(app: app),
        ],
        // 重複の確認は今開いているライブラリの中だけで探す（#106）
        if (app.connected && app.activeLib != null) ...[
          const SettingsHeading('重複'),
          SettingsGroup(children: [
            ListTile(
              leading: const Icon(Icons.content_copy_outlined,
                  color: AppColors.accent),
              title: const Text('重複・似ている写真を探す'),
              subtitle: Text('今のライブラリ（$activeLibTitle）から、中身がまったく同じ物を探します',
                  style: AppText.caption.copyWith(color: AppColors.textDim)),
              onTap: () => openDuplicates(context, app, app.activeLib!),
            ),
          ]),
        ],
        // 決まった文だけのスクショでは原因を追えないので、詳しい理由を出せるようにする（#237）
        const SettingsHeading('不具合の調査'),
        SettingsGroup(children: [
          ValueListenableBuilder<bool>(
            valueListenable: ErrorDetails.enabled,
            builder: (context, on, _) => SwitchListTile(
              key: const ValueKey('error-details-switch'),
              secondary: const Icon(Icons.bug_report_outlined,
                  color: AppColors.accent),
              title: const Text('エラーの詳しい理由を表示'),
              subtitle: Text('失敗した時に、HTTPの番号や理由を画面に出します。鍵やトークンは伏せます',
                  style: AppText.caption.copyWith(color: AppColors.textDim)),
              value: on,
              onChanged: ErrorDetails.setEnabled,
            ),
          ),
        ]),
        const SettingsHeading('このアプリについて'),
        const AppVersionLabel(),
        const SizedBox(height: 24),
      ],
    );
  }
}

/// 版数の表示文字。ビルド番号が無い（空）ときは版だけにする
String formatAppVersion(String version, String build) =>
    build.isEmpty ? version : '$version（$build）';

/// 見出しごとの枠。行を1枚ずつ別カードにすると何が同じ設定かが分からないので、
/// 枠は1つにして行の間を細い線で区切る（ReviewSettings の .grp）。
class SettingsGroup extends StatelessWidget {
  final List<Widget> children;
  const SettingsGroup({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      // 行のタップ波紋が角丸からはみ出さないようにする
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              const Divider(height: 1, thickness: 1, color: AppColors.border),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// 設定の見出し。カードが同じ見た目で縦に並ぶだけだと、何の設定かが1枚ずつ読まないと
/// 分からないので、グループごとに名前を付ける（ReviewSettings）。
class SettingsHeading extends StatelessWidget {
  final String text;
  final bool first;
  const SettingsHeading(this.text, {super.key, this.first = false});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(4, first ? 0 : 12, 4, 6),
      child: Semantics(
        header: true,
        child: Text(
          text,
          style: AppText.label.copyWith(color: AppColors.textDim),
        ),
      ),
    );
  }
}

/// 「このアプリについて」の版数の行。固定の文字だと配布物とずれるので、実際に
/// インストールされた本体のメタデータ（pubspec の version+build）から読む。
class AppVersionLabel extends StatelessWidget {
  const AppVersionLabel({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsGroup(children: [
      FutureBuilder<PackageInfo>(
        future: PackageInfo.fromPlatform(),
        builder: (context, snap) {
          final info = snap.data;
          // 取得できない間・失敗時は嘘の番号を出さず、値を空にする
          final value = info == null || info.version.isEmpty
              ? '—'
              : formatAppVersion(info.version, info.buildNumber);
          return ListTile(
            title: Text('バージョン'),
            trailing: Text(
              value,
              style: AppText.body.copyWith(color: AppColors.textDim),
            ),
          );
        },
      ),
    ]);
  }
}
