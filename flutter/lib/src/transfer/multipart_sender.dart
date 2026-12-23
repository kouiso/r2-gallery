import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../api/client.dart' show unverifiedUpload;
import '../api/models.dart';
import 'transfer_api.dart';

/// 確定済みのパートが占めるバイト数。最後の短いパートがあるので大きさで頭打ちにする。
int confirmedBytes(List<UploadPart> parts, int partSize, int size) {
  final v = parts.length * partSize;
  return v > size ? size : v;
}

/// multipart を続きから送る。確定したパートのたびに [onCheckpoint] を待ってから次へ進む。
///
/// [uploadId] が null なら作る。続きを送って 409 以外の 4xx・5xx が返れば uploadId が
/// 失効しているので、[abandon] で呼び手に畳ませてから作り直して最初から送る。
/// 畳むのを呼び手に任せるのは、送り先の接続（#149）と台帳の書き方が行ごとに違うため。
/// 409 は呼び手へ投げ直す（名前を付け直すのは呼び手の仕事）。
/// [complete] は完了の応答まで確かめたい呼び手が差し替える。
Future<void> sendMultipart({
  required TransferApi api,
  required String lib,
  required String key,
  required String mime,
  required int size,
  required int partSize,
  required Future<Uint8List> Function(int offset, int length) read,
  required String? uploadId,
  required List<UploadPart> parts,
  required Future<void> Function(String uploadId, List<UploadPart> parts) onCheckpoint,
  required void Function(int loaded) onProgress,
  required Future<void> Function() abandon,
  required CancelToken cancelToken,
  Future<void> Function(String uploadId, List<UploadPart> parts)? complete,
}) async {
  void checkCancelled() {
    if (cancelToken.isCancelled) {
      throw DioException.requestCancelled(
          requestOptions: RequestOptions(), reason: 'cancelled');
    }
  }

  Future<void> send(String id, List<UploadPart> done) async {
    final total = (size + partSize - 1) ~/ partSize;
    for (var n = 1; n <= total; n++) {
      checkCancelled();
      if (done.any((p) => p.partNumber == n)) continue;
      final offset = (n - 1) * partSize;
      final len = offset + partSize > size ? size - offset : partSize;
      final chunk = await read(offset, len);
      final confirmed = confirmedBytes(done, partSize, size);
      final part = await api.putPart(lib, key, id, n, chunk,
          cancelToken: cancelToken, onProgress: (s) {
        final v = confirmed + s;
        onProgress(v > size ? size : v);
      });
      // 確定したパートは止めても残す。再開ではここから先だけ送る
      done = [...done.where((p) => p.partNumber != part.partNumber), part];
      await onCheckpoint(id, done);
    }
    checkCancelled();
    final sorted = [...done]..sort((a, b) => a.partNumber.compareTo(b.partNumber));
    await (complete?.call(id, sorted) ??
        api.multipartComplete(lib, key, id, sorted));
  }

  if (uploadId != null) {
    try {
      await send(uploadId, parts);
      return;
    } on ApiError catch (e) {
      // 照合の失敗は失効ではない。送り直すと同じ物が別名で2つになる
      if (e.status == 409 || e.status < 400 || e.code == unverifiedUpload) {
        rethrow;
      }
      await abandon();
    }
  }
  checkCancelled();
  final id = await api.multipartCreate(lib, key, mime);
  // uploadId の確定は区切り。残さんと再開時に2つ目のセッションを作り、1つ目がサーバーに残る
  await onCheckpoint(id, const []);
  await send(id, const []);
}
