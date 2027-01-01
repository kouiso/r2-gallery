import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../albums/album_widgets.dart';
import '../api/models.dart';
import '../diag/error_label.dart';
import '../duplicates/content_hash.dart';
import '../duplicates/upload_check.dart';
import '../duplicates/upload_check_panel.dart';
import '../state/app_state.dart';
import '../store/kv.dart';
import '../ui/album_picker.dart';
import '../ui/theme.dart';
import '../webdl/media_name.dart';
import 'transfer_queue.dart';
import 'transfer_rows.dart';
import 'upload_picker.dart';

/// 確認シートに出す要約。名前は先頭から [previewCount] 件まで、残りは件数にまとめる（KMP 版 summarizeUpload）。
class UploadSummary {
  final String title;
  final String sizeText;
  final List<UploadSource> preview;
  final int more;
  const UploadSummary(this.title, this.sizeText, this.preview, this.more);
}

const previewCount = 3;

UploadSummary summarizeUpload(List<UploadSource> items) {
  final known = items.where((i) => i.size > 0).toList();
  final total = known.fold<int>(0, (a, i) => a + i.size);
  final sizeText = items.isEmpty || known.isEmpty
      ? 'サイズ不明'
      : known.length == items.length
          ? formatBytes(total)
          : '${formatBytes(total)}（一部サイズ不明）';
  return UploadSummary(
    '${items.length}件をアップロード',
    sizeText,
    items.take(previewCount).toList(),
    items.length > previewCount ? items.length - previewCount : 0,
  );
}

({List<UploadSource> listed, List<UploadSource> unlisted}) splitByListed(
    List<UploadSource> sources) {
  final listed = <UploadSource>[];
  final unlisted = <UploadSource>[];
  for (final s in sources) {
    (isListedUpload(s.name, s.mime) ? listed : unlisted).add(s);
  }
  return (listed: listed, unlisted: unlisted);
}

const unlistedBlockedTitle = 'アップロードできない形式です';

String unlistedBlockedBody(List<UploadSource> unlisted) {
  final n = unlisted.length;
  final first = unlisted.first.name;
  final lead = n == 1 ? '選んだ1件は' : '選んだ$n件は';
  final names = n == 1 ? first : '$first ほか';
  return '$lead、ギャラリーに表示できない形式です（$names）。'
      'JPEG・PNG・HEIC・MP4 ほか、表示できる形式で選び直してください。';
}

/// 一部を止めた時に確認シートへ出す1行。止めた物が無ければ null。
String? unlistedNotice(List<UploadSource> unlisted) {
  if (unlisted.isEmpty) return null;
  final n = unlisted.length;
  final first = unlisted.first.name;
  final names = n == 1 ? first : '$first ほか';
  return n == 1
      ? '1件はギャラリーに表示できない形式のため、アップロードしません（$names）'
      : '$n件はギャラリーに表示できない形式のため、アップロードしません（$names）';
}

/// アップロード確認シートの中身（KMP 版 UploadConfirmContent、design #37 画面06）。
class UploadConfirmContent extends StatelessWidget {
  final UploadSummary summary;
  final String libTitle;
  final bool readOnly;
  final bool noLibrary;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  /// 重複確認の欄（#101）。書き込めない保存先では照合しないので null。
  final Widget? duplicateCheck;

  /// アルバムの入れ先の欄（#102）。書き込めない保存先では選べないので null。
  final ValueListenable<String>? albumLabel;
  final VoidCallback? onPickAlbum;

  /// 止めた形式の案内（#180 SBI-3）。止めた物が無い時は null
  final String? unlistedText;
  const UploadConfirmContent({
    super.key,
    required this.summary,
    required this.libTitle,
    required this.readOnly,
    required this.noLibrary,
    required this.onConfirm,
    required this.onCancel,
    this.duplicateCheck,
    this.albumLabel,
    this.onPickAlbum,
    this.unlistedText,
  });

  @override
  Widget build(BuildContext context) {
    final blocked = readOnly || noLibrary;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(summary.title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            _Fact(label: '保存先', value: libTitle),
            _Fact(label: '合計サイズ', value: summary.sizeText),
            const SizedBox(height: 8),
            for (final s in summary.preview) _PreviewRow(source: s),
            if (summary.more > 0)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text('ほか ${summary.more}件',
                    style: AppText.caption.copyWith(
                        color: AppColors.textDim)),
              ),
            if (unlistedText != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(unlistedText!,
                    style: AppText.caption.copyWith(color: AppColors.textDim)),
              ),
            ?duplicateCheck,
            if (albumLabel != null && onPickAlbum != null)
              ValueListenableBuilder<String>(
                valueListenable: albumLabel!,
                builder: (_, label, _) => InkWell(
                  onTap: blocked ? null : onPickAlbum,
                  child: _Fact(
                    label: 'アルバム',
                    value: label,
                    trailing: const Icon(Icons.chevron_right,
                        color: AppColors.textDim, size: 20),
                  ),
                ),
              ),
            if (blocked)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  readOnly
                      ? 'このライブラリは読み取り専用なので、アップロードできません。'
                      : '保存先のライブラリが見つかりません。接続先を確認してください。',
                  style: AppText.caption.copyWith(color: AppColors.danger),
                ),
              ),
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: FilledButton(
                onPressed: blocked ? null : onConfirm,
                child: const Text('アップロード'),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: TextButton(
                  onPressed: onCancel, child: const Text('キャンセル')),
            ),
          ],
        ),
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  final String label;
  final String value;
  final Widget? trailing;
  const _Fact({required this.label, required this.value, this.trailing});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 16),
              child: Text(label,
                  style: AppText.caption.copyWith(
                      color: AppColors.textDim)),
            ),
            Expanded(child: Text(value, style: AppText.body)),
            ?trailing,
          ],
        ),
      );
}

class _PreviewRow extends StatelessWidget {
  final UploadSource source;
  const _PreviewRow({required this.source});

  Widget _thumb() {
    const box = 44.0;
    final isImage = source.mime.startsWith('image/');
    // 読めない形式（HEIC を読めない端末など）や絵の無い物は同じ箱にする
    final fallback = ColoredBox(
      color: AppColors.surfaceHigh,
      child: Icon(
        source.mime.startsWith('video/')
            ? Icons.play_circle_outline
            : Icons.image_outlined,
        color: AppColors.textDim,
        size: 22,
      ),
    );
    Widget? img;
    if (isImage) {
      final bytes = source.bytes;
      final path = source.path;
      // 縮小して読む。原寸の写真を何枚も展開すると確認シートだけでメモリを食う
      if (bytes != null) {
        img = Image.memory(bytes,
            width: box,
            height: box,
            fit: BoxFit.cover,
            cacheWidth: 132,
            errorBuilder: (_, _, _) => fallback);
      } else if (path != null && !kIsWeb) {
        img = Image.file(File(path),
            width: box,
            height: box,
            fit: BoxFit.cover,
            cacheWidth: 132,
            errorBuilder: (_, _, _) => fallback);
      }
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.small),
      child: SizedBox(
        width: box,
        height: box,
        child: img ?? fallback,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            _thumb(),
            const SizedBox(width: 12),
            Expanded(
              child: Text(source.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      );
}

/// シートで選んだアルバムの入れ先。既存の albumId か、作る名前のどちらか。
class _AlbumPick {
  String? albumId;
  String? newTitle;
  final label = ValueNotifier<String>('なし');
}

/// 確認シートを出し、「アップロード」を押された時だけ積む。積んだ件数を返す。
/// シートを開いた時点で重複の照合を裏で始め、同じ物はスキップを既定にする（#101）。
/// 「アルバム」の欄で入れ先を選べる（#102）。新規は確定時に1回だけ作る。
/// [hasher] はテストでどれを計算したか数えるための差し替え口。
Future<int> confirmAndUpload(
    BuildContext context, AppState app, String lib, List<UploadSource> sources,
    {UploadHasher? hasher}) async {
  if (sources.isEmpty) return 0;
  // 一覧に出ない形式だけを止めて理由を出す（#180 SBI-3。SnackBar の除く処理は #164 が消えた分）
  final split = splitByListed(sources);
  if (split.listed.isEmpty) {
    await showMessageDialog(
        context, unlistedBlockedTitle, unlistedBlockedBody(split.unlisted));
    return 0;
  }
  final unlistedText = unlistedNotice(split.unlisted);
  sources = split.listed;
  final libs = app.libraries;
  final found = libs.where((l) => l.id == lib).toList();
  final writable = found.isNotEmpty && !found.first.readOnly;
  final check = writable
      ? (UploadCheckController(
          sources,
          (cancelled) => runUploadCheck(
            check: app.api.checkObjects,
            lib: lib,
            sources: sources,
            hasher: hasher ?? hashUploadSource,
            cancelled: cancelled,
          ),
        )..start())
      : null;
  final pick = _AlbumPick();
  // 選択肢の一覧は1回だけ取り、欄の表示名の解決とダイアログで共用する
  final albums = writable ? writableAlbums(app.api, lib) : null;
  // シートを閉じた後に知らせるので、開く前の画面のものを掴んでおく
  final messenger = ScaffoldMessenger.maybeOf(context);
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceHigh,
    builder: (ctx) => UploadConfirmContent(
      unlistedText: unlistedText,
      summary: summarizeUpload(sources),
      libTitle: found.isEmpty ? lib : found.first.title,
      readOnly: found.isNotEmpty && found.first.readOnly,
      noLibrary: found.isEmpty,
      onConfirm: () => Navigator.pop(ctx, true),
      onCancel: () => Navigator.pop(ctx, false),
      duplicateCheck: check == null ? null : UploadCheckPanel(controller: check),
      albumLabel: albums == null ? null : pick.label,
      onPickAlbum: albums == null
          ? null
          : () async {
              await showAlbumPicker(
                ctx,
                api: app.api,
                lib: lib,
                onPick: (albumId, newTitle) async {
                  pick.albumId = albumId;
                  pick.newTitle = newTitle;
                  pick.label.value = newTitle ??
                      (await albums)
                          .firstWhere((a) => a.id == albumId,
                              orElse: () =>
                                  const Album(id: '', title: '？', count: 0))
                          .title;
                },
              );
            },
    ),
  );
  try {
    if (ok == true) {
      // 新しいアルバムは「アップロード」を押した時に1回だけ作る
      var albumId = pick.albumId;
      if (albumId == null && pick.newTitle != null) {
        try {
          albumId = await app.api.albumCreate(lib, pick.newTitle!);
        } on Exception catch (e) {
          debugPrint('album create failed: ${errorLabel(e)}');
          messenger?.showSnackBar(
              const SnackBar(content: Text('アルバムを作れませんでした。入れ先なしでアップロードします')));
        }
      }
      if (check == null) {
        return app.upload(lib, sources, albumId: albumId);
      }
      final picked = check.toUpload();
      final skipped = sources.length - picked.length;
      // 照合の途中で押された時は止めずに上げる。確かめていないことだけは伝える
      final msg = check.checking
          ? '重複の確認ができませんでした'
          : skipped > 0
              ? '同じ物 $skipped件をスキップしました'
              : null;
      if (msg != null) messenger?.showSnackBar(SnackBar(content: Text(msg)));
      if (picked.isEmpty) return 0;
      return app.upload(lib, picked, albumId: albumId);
    }
    return 0;
  } finally {
    check?.dispose();
    pick.label.dispose();
  }
}

/// 端末のピッカーで写真・動画を選ばせ、確認シートを経てアップロードに積む。
Future<int> pickAndConfirmUpload(
    BuildContext context, AppState app, String lib) async {
  // ピッカーを開いている間にアプリが落ちると選択は戻らない。開く前にライブラリを控え、
  // 次の起動でこのシートから選び直させる（#182 決めた事 13）。KV の無い環境では控えない
  try {
    await Kv.set(Keys.pendingPickLib, lib);
  } catch (_) {}
  try {
    // Android は file_picker の全件写しをやめ、content:// の URI だけを返す口を使う
    final androidPicked =
        (!kIsWeb && Platform.isAndroid) ? await UploadPickerChannel.instance.pick() : null;
    if (androidPicked != null) {
      if (androidPicked.isEmpty || !context.mounted) return 0;
      final sources = <UploadSource>[];
      for (final m in androidPicked) {
        final name = m['name'] as String? ?? 'media';
        final size = m['size'];
        sources.add(UploadSource(
          name: name,
          size: size is num ? size.toInt() : 0,
          mime: mimeForDeviceName(name),
          uri: m['uri'] as String?,
        ));
      }
      // 退避先の空き − 512MB を超える一括は途中で尽きるので、積まずに理由を出す（決めた事 10）
      final free = await UploadPickerChannel.instance
          .freeBytes((await getApplicationSupportDirectory()).path);
      if (free != null) {
        final total = sources.fold<int>(0, (s, x) => s + (x.size > 0 ? x.size : 0));
        if (total > free - 512 * 1024 * 1024) {
          if (context.mounted) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
                content: Text('端末の空きが足りないため積めませんでした。空きを増やしてから選び直してください')));
          }
          return 0;
        }
      }
      if (!context.mounted) return 0;
      return confirmAndUpload(context, app, lib, sources);
    }
    // ピッカーから戻るのは端末上は「裏から復帰」なので、包まんと「毎回ロック」で選ぶたびにロックされる
    final files = await app
        .runExternal(() => FilePicker.pickFiles(type: FileType.media));
    if (files.isEmpty || !context.mounted) return 0;
    final sources = <UploadSource>[];
    for (final f in files) {
      final mime = mimeForDeviceName(f.name);
      if (kIsWeb) {
        // Web は端末のファイル置き場が無いので、選んだ中身をそのまま持つ
        final bytes = await f.readAsBytes();
        sources.add(UploadSource(
            name: f.name, size: bytes.length, mime: mime, bytes: bytes));
        continue;
      }
      final path = f.path;
      sources.add(UploadSource(
        name: f.name,
        size: f.lengthSync() ?? await f.length() ?? 0,
        mime: mime,
        path: path,
        reader: path == null ? f.readAsByteStream : null,
      ));
    }
    if (!context.mounted) return 0;
    return confirmAndUpload(context, app, lib, sources);
  } finally {
    try {
      await Kv.remove(Keys.pendingPickLib);
    } catch (_) {}
  }
}
