import 'package:flutter/material.dart';

import '../api/client.dart';
import '../api/models.dart';
import '../diag/error_details.dart';
import 'theme.dart';

/// 保存した結果。[title] が null なら名前を外した（key の末尾の名前に戻る）。
class TitleEditResult {
  final String? title;
  const TitleEditResult(this.title);
}

/// 写真・動画の名前を付ける・直すダイアログ。
///
/// 手動で入力して保存できる。「AIで案を出す」は、利用者が送ってよいと答えた時だけ
/// 縮小した画像を DeepSeek へ送り、案を入力欄へ入れる。案は入力欄に入るだけで、
/// 「保存」を押すまで保存されない（直してから保存もできる）。
/// 案の取得に失敗しても入力欄はそのまま使える。
Future<TitleEditResult?> showTitleEditDialog(
  BuildContext context, {
  required ApiClient api,
  required String lib,
  required MediaItem item,
  String? currentTitle,
}) {
  return showDialog<TitleEditResult>(
    context: context,
    builder: (_) => _TitleEditDialog(
      api: api,
      lib: lib,
      item: item,
      currentTitle: currentTitle,
    ),
  );
}

/// 案・保存の失敗を、次にできる事が分かる文にする。
String titleErrorText(Object e) {
  if (e is ApiError) {
    switch (e.code) {
      case 'ai_not_configured':
        return 'AIの案はまだ使えません（サーバーにキーが設定されていません）。手で入力できます。';
      case 'ai_rate_limited':
        return 'AIの利用が上限に達しました。しばらくしてから試すか、手で入力してください。';
      case 'thumb_missing':
        return 'この動画は代表のコマがまだ無いため、案を出せません。手で入力できます。';
      case 'image_not_convertible':
      case 'image_format_unsupported':
      case 'image_too_large':
      case 'image_dimensions_too_large':
        return 'この画像は案を出す形に変換できませんでした。手で入力できます。';
      case 'consent_required':
        return '送信の許可が確認できませんでした。';
      case 'read_only_library':
        return 'このライブラリは読み取り専用です。';
      case 'bad_title':
        return '名前が空か、使えない文字を含んでいます。';
      case 'title_too_long':
        return '名前が長すぎます（200文字まで）。';
    }
    return ErrorDetails.compose('名前の処理に失敗しました', e);
  }
  return ErrorDetails.compose('名前の処理に失敗しました', e);
}

class _TitleEditDialog extends StatefulWidget {
  final ApiClient api;
  final String lib;
  final MediaItem item;
  final String? currentTitle;
  const _TitleEditDialog({
    required this.api,
    required this.lib,
    required this.item,
    required this.currentTitle,
  });

  @override
  State<_TitleEditDialog> createState() => _TitleEditDialogState();
}

class _TitleEditDialogState extends State<_TitleEditDialog> {
  late final TextEditingController _c = TextEditingController(
    text: widget.currentTitle ?? '',
  );
  bool _busy = false;
  bool _suggested = false;
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<bool> _askConsent() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('この写真をAIに送ります'),
        content: Text(
          widget.item.isVideo
              ? '代表の1コマを縮小して、外部サービス（DeepSeek）へ送り、名前の案を作ります。送ってよいですか？'
              : '写真は縮小した画像を、外部サービス（DeepSeek）へ送り、名前の案を作ります。縮小した画像がまだ無い写真は、縮小せず原本を送ります。原本には撮影した場所などの情報（Exif）が入っている場合があります。送ってよいですか？',
        ),
        actions: [
          TextButton(
            key: const ValueKey('title-consent-no'),
            onPressed: () => Navigator.of(c).pop(false),
            child: const Text('送らない'),
          ),
          TextButton(
            key: const ValueKey('title-consent-yes'),
            onPressed: () => Navigator.of(c).pop(true),
            child: const Text('送る'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _suggest() async {
    if (_busy) return;
    // 許可が無ければ送らない（API も呼ばない）
    if (!await _askConsent() || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final t = await widget.api.suggestTitle(
        widget.lib,
        widget.item.key,
        consent: true,
      );
      if (!mounted) return;
      setState(() {
        _c.text = t;
        _c.selection = TextSelection.collapsed(offset: t.length);
        _suggested = true;
        _busy = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = titleErrorText(e);
        _busy = false;
      });
    }
  }

  Future<void> _save(String? title) async {
    if (_busy) return;
    final t = title?.trim();
    if (title != null && (t == null || t.isEmpty)) {
      setState(() => _error = '名前を入力してください。外す時は「名前を外す」を押してください。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await widget.api.setTitle(widget.lib, widget.item.key, t);
      if (!mounted) return;
      Navigator.of(context).pop(TitleEditResult(saved));
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = titleErrorText(e);
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // 保存の最中は閉じさせない（閉じると、保存できたのに画面が古い名前のままになる）
    return PopScope(
      canPop: !_busy,
      child: _dialog(context),
    );
  }

  Widget _dialog(BuildContext context) {
    return AlertDialog(
      title: const Text('名前を付ける'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const ValueKey('title-field'),
              controller: _c,
              enabled: !_busy,
              autofocus: true,
              maxLength: 200,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                hintText: widget.item.key.split('/').last,
              ),
              onSubmitted: (v) => _save(v),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('title-suggest'),
                onPressed: _busy ? null : _suggest,
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome),
                label: const Text('AIで案を出す'),
              ),
            ),
            if (_suggested)
              const Text(
                'AIの案です。保存を押すまで保存されません。直してから保存もできます。',
                key: ValueKey('title-suggested-note'),
                style: AppText.caption,
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  key: const ValueKey('title-error'),
                  style: AppText.caption.copyWith(color: AppColors.danger),
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (widget.currentTitle != null)
          TextButton(
            key: const ValueKey('title-clear'),
            onPressed: _busy ? null : () => _save(null),
            child: const Text('名前を外す'),
          ),
        TextButton(
          key: const ValueKey('title-cancel'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('やめる'),
        ),
        TextButton(
          key: const ValueKey('title-save'),
          onPressed: _busy ? null : () => _save(_c.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
