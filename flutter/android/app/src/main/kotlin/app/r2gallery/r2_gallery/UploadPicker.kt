package app.r2gallery.r2_gallery

import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import android.os.Handler
import android.os.Looper

private fun Handler_main() = Handler(Looper.getMainLooper())

// file_picker は選んだ全件を cacheDir/file_picker へ写し、写せない1件は黙って返さない。
// 5000件級では写しだけで端末の空きが尽きるので、写真・動画の選択はこの口に替える。
// こちらは content:// の URI と表示名・大きさ・種類だけを返し、写しを作らない。
// 権利は通常は画面が生きている間だけ。持続権利は積む行だけが Dart 側から取り、
// 返す時も Dart 側の台帳状態に合わせる。
class UploadPicker(private val activity: MainActivity) {
    private var pending: MethodChannel.Result? = null

    private val launcher =
        activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { res ->
            val out = pending ?: return@registerForActivityResult
            pending = null
            if (res.resultCode != android.app.Activity.RESULT_OK || res.data == null) {
                out.success(emptyList<Any>())
                return@registerForActivityResult
            }
            val uris = mutableListOf<Uri>()
            res.data?.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
            }
            res.data?.data?.let { uris.add(it) }
            val items = uris.map { describe(it) }
            Handler_main().post { out.success(items) }
        }

    fun register(exec: DartExecutor) {
        MethodChannel(exec.binaryMessenger, "app.r2gallery/upload_picker")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pick" -> pick(call, result)
                    "copyToFile" -> copyToFile(call, result)
                    "takeUriPermission" -> takeUriPermission(call, result)
                    "releaseUriPermission" -> releaseUriPermission(call, result)
                    "freeBytes" -> freeBytes(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun pick(call: MethodCall, result: MethodChannel.Result) {
        // 2つの選択を重ねない。開いている間に呼ばれたら空で返す
        if (pending != null) {
            result.success(emptyList<Any>())
            return
        }
        // Intent の形は PickSpec に集約して javac で検査できるようにした（Android 依存を
        // ここに残すと probe から見えない）。action を変える時は PickSpec 側を変える。
        // GET_CONTENT でも返す選び先があるので、読む権利と一緒に持続権利も求める。
        // 対応しない選び先はこの旗を見ても持続権利を返さず、その行は従来どおり退避後に確定する
        val intent = Intent(PickSpec.action()).apply {
            addCategory(PickSpec.openableCategory())
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, PickSpec.mimeTypes())
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, PickSpec.allowMultiple())
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        pending = result
        try {
            launcher.launch(intent)
        } catch (e: Exception) {
            pending = null
            result.error("failed", "ピッカーを開けませんでした", e.toString())
        }
    }

    // content:// の URI から退避先へ直に写す。途中で権利が切れた・消された時は例外を返す
    private fun copyToFile(call: MethodCall, result: MethodChannel.Result) {
        val uriStr = call.argument<String>("uri")
        val destPath = call.argument<String>("dest")
        if (uriStr == null || destPath == null) {
            result.error("bad_args", "uri/dest is required", null)
            return
        }
        Thread {
            val err = try {
                val dest = File(destPath)
                dest.parentFile?.mkdirs()
                activity.contentResolver.openInputStream(Uri.parse(uriStr)).use { input ->
                    requireNotNull(input) { "input stream unavailable" }
                    FileOutputStream(dest).use { output -> input.copyTo(output, 1 shl 20) }
                }
                null
            } catch (e: Exception) {
                e
            }
            Handler_main().post {
                if (err == null) {
                    result.success(null)
                } else {
                    // 半端に書けた分は呼び出し側の失敗行が残る。欠けた file を掃除しておく
                    try { File(destPath).delete() } catch (_: Exception) {}
                    result.error("copy_failed", "ファイルを端末に退避できませんでした", err.toString())
                }
            }
        }.start()
    }

    // 積む行になった URI だけ持続権利を取る。確認前に取ると、送らない選択まで枠を食う
    private fun takeUriPermission(call: MethodCall, result: MethodChannel.Result) {
        val uriStr = call.argument<String>("uri")
        if (uriStr == null) {
            result.error("bad_args", "uri is required", null)
            return
        }
        val taken = try {
            activity.contentResolver.takePersistableUriPermission(
                Uri.parse(uriStr),
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
            true
        } catch (_: Exception) {
            false
        }
        result.success(taken)
    }

    // 退避が済んだ URI の持続権利は返す。返さないと選択し続けた端末で 5000 件の上限に当たる
    private fun releaseUriPermission(call: MethodCall, result: MethodChannel.Result) {
        val uriStr = call.argument<String>("uri")
        if (uriStr == null) {
            result.error("bad_args", "uri is required", null)
            return
        }
        val uri = Uri.parse(uriStr)
        val released = try {
            activity.contentResolver.releasePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
            true
        } catch (_: Exception) {
            // 返却直後に落ちた時は、次の起動では既に無い。無い物は返せた扱いにしないと
            // 台帳の権利表示だけがいつまでも残る
            activity.contentResolver.persistedUriPermissions.none {
                it.uri == uri && it.isReadPermission
            }
        }
        result.success(released)
    }

    private fun freeBytes(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path") ?: activity.filesDir.absolutePath
        result.success(File(path).usableSpace)
    }

    private fun mediaStoreInfo(uri: Uri): Pair<String?, Long> {
        val id = uri.lastPathSegment?.toLongOrNull() ?: return Pair(null, -1)
        var c: Cursor? = null
        try {
            c = activity.contentResolver.query(
                android.content.ContentUris.withAppendedId(
                    android.provider.MediaStore.Files.getContentUri("external"), id,
                ),
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null, null, null,
            )
            if (c != null && c.moveToFirst()) {
                val n = if (c.isNull(0)) null else c.getString(0)
                val s = if (c.isNull(1)) -1L else c.getLong(1)
                return Pair(n, s)
            }
        } catch (_: Exception) {
        } finally {
            c?.close()
        }
        return Pair(null, -1)
    }

    private fun describe(uri: Uri): Map<String, Any?> {
        var name: String? = null
        var size: Long = -1
        var mime: String? = activity.contentResolver.getType(uri)
        var c: Cursor? = null
        try {
            c = activity.contentResolver.query(uri, null, null, null, null)
            if (c != null && c.moveToFirst()) {
                val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (ni >= 0) name = c.getString(ni)
                val si = c.getColumnIndex(OpenableColumns.SIZE)
                if (si >= 0 && !c.isNull(si)) size = c.getLong(si)
            }
        } catch (_: Exception) {
        } finally {
            c?.close()
        }
        // picker URI は DISPLAY_NAME/SIZE を持たず末尾が media 番号になる機種がある。
        // その時は Files 側へ問い直して実ファイル名と大きさを拾う（番号だけでは名も量も分からない）
        if (name == null || size < 0) {
            val info = mediaStoreInfo(uri)
            if (name == null) name = info.first
            if (size < 0) size = info.second
        }
        // GET_CONTENT 系の URI は表示名を持たず末尾が番号や通しのIDになることがある。
        // 拡張子の無い名のままでは一覧に出ないので、MIME から拡張子を借りて名を整える
        name = PickNaming.resolve(name ?: uri.lastPathSegment, mime)
        return mapOf(
            "uri" to uri.toString(),
            "name" to name,
            "size" to size,
            "mime" to (mime ?: "application/octet-stream"),
        )
    }
}
