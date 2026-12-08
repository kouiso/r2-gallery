package app.r2gallery.r2_gallery;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.Objects;

/**
 * ピッカーの Intent の仕様を検査する。OPEN_DOCUMENT は DocumentsProvider しか
 * 選び先に出さず Google フォトが出ない（#219 の退行）ため、action は GET_CONTENT を要求する。
 */
public final class PickSpecProbe {
    private static void is(String name, Object got, Object want) {
        if (!Objects.equals(got, want)) throw new AssertionError(name + ": " + got + " != " + want);
    }

    private static void has(String name, String src, String needle) {
        if (!src.contains(needle)) throw new AssertionError(name + ": missing " + needle);
    }

    private static void lacks(String name, String src, String needle) {
        if (src.contains(needle)) throw new AssertionError(name + ": must not contain " + needle);
    }

    /** Kotlin の行コメントと入れ子のブロックコメントを除く。文字列・文字リテラルの中の // や /* は残す */
    static String stripComments(String src) {
        StringBuilder out = new StringBuilder();
        int i = 0;
        int n = src.length();
        while (i < n) {
            char c = src.charAt(i);
            if (src.startsWith("\"\"\"", i)) {
                int end = src.indexOf("\"\"\"", i + 3);
                int stop = end < 0 ? n : end + 3;
                out.append(src, i, stop);
                i = stop;
            } else if (c == '"' || c == '\'') {
                int j = i + 1;
                while (j < n && src.charAt(j) != c) j += src.charAt(j) == '\\' ? 2 : 1;
                int stop = Math.min(j + 1, n);
                out.append(src, i, stop);
                i = stop;
            } else if (src.startsWith("//", i)) {
                while (i < n && src.charAt(i) != '\n') i++;
            } else if (src.startsWith("/*", i)) {
                int depth = 1;
                i += 2;
                while (i < n && depth > 0) {
                    if (src.startsWith("/*", i)) { depth++; i += 2; }
                    else if (src.startsWith("*/", i)) { depth--; i += 2; }
                    else i++;
                }
                out.append(' ');
            } else {
                out.append(c);
                i++;
            }
        }
        return out.toString();
    }

    public static void main(String[] args) throws Exception {
        // PickSpec だけ検査しても UploadPicker.kt が OPEN_DOCUMENT へ戻れば退行を見逃すので、
        // Intent を組む Kotlin 側の行も読んで、PickSpec 経由であることと持続権利の往路・返却があることを確かめる
        if (args.length < 1) throw new AssertionError("UploadPicker.kt のパスが要る");
        // コメントに needle や禁止語が書かれても判定が変わらないよう、コメントを除いてから検査する
        String kt = stripComments(
                new String(Files.readAllBytes(Paths.get(args[0])), StandardCharsets.UTF_8));
        has("intent from PickSpec", kt, "Intent(PickSpec.action())");
        has("category from PickSpec", kt, "addCategory(PickSpec.openableCategory())");
        has("mime from PickSpec", kt, "putExtra(Intent.EXTRA_MIME_TYPES, PickSpec.mimeTypes())");
        has("multiple from PickSpec", kt,
                "putExtra(Intent.EXTRA_ALLOW_MULTIPLE, PickSpec.allowMultiple())");
        has("name resolved by PickNaming", kt, "PickNaming.resolve(name ?: uri.lastPathSegment, mime)");
        has("read grant", kt, "addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)");
        has("persistable flag", kt, "addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)");
        has("take persistable", kt, "takePersistableUriPermission");
        has("release persistable", kt, "releasePersistableUriPermission");
        has("release is idempotent", kt, "persistedUriPermissions.none");
        has("take channel", kt, "\"takeUriPermission\" -> takeUriPermission(call, result)");
        lacks("no OPEN_DOCUMENT", kt, "ACTION_OPEN_DOCUMENT");

        // Google フォト等の DocumentsProvider 以外の選び先が要るので GET_CONTENT。
        // OPEN_DOCUMENT にすると Files（DocumentsUI）だけになり #219 の退行になる
        is("action", PickSpec.action(), "android.intent.action.GET_CONTENT");
        is("mimeTypes", Arrays.asList(PickSpec.mimeTypes()),
                Arrays.asList("image/*", "video/*"));
        is("allowMultiple", PickSpec.allowMultiple(), true);
        is("openableCategory", PickSpec.openableCategory(),
                "android.intent.category.OPENABLE");

        // 表示名を持たない URI には MIME から拡張子を借りる（無いと一覧に出ない）
        is("segment+jpeg", PickNaming.resolve("abc123", "image/jpeg"), "abc123.jpg");
        is("segment+mp4", PickNaming.resolve("abc123", "video/mp4"), "abc123.mp4");
        is("segment+heic", PickNaming.resolve("p", "image/heic"), "p.heic");
        is("segment+quicktime", PickNaming.resolve("p", "video/quicktime"), "p.mov");
        is("mime with params", PickNaming.resolve("p", "image/jpeg; charset=x"), "p.jpg");
        is("null name+jpeg", PickNaming.resolve(null, "image/jpeg"), "media.jpg");
        is("null name+unknown mime", PickNaming.resolve(null, "application/octet-stream"),
                "media");
        is("named file kept", PickNaming.resolve("IMG_1.jpg", "image/jpeg"), "IMG_1.jpg");
        // 点があっても既知のメディア拡張子でなければ拡張子を足す（CodeRabbit / Devin の指摘）
        is("opaque token+jpeg", PickNaming.resolve("opaque.v1", "image/jpeg"), "opaque.v1.jpg");
        is("trailing dot", PickNaming.resolve("p.", "image/jpeg"), "p.jpg");
        is("only dots", PickNaming.resolve("..", "image/png"), "media.png");
        is("m2ts kept", PickNaming.resolve("clip.m2ts", "video/mp2t"), "clip.m2ts");
        is("m2ts known", PickNaming.hasMediaExt("clip.M2TS"), true);
        // コメント除去: 本物のコードは残し、コメントと入れ子のコメントは落とす
        is("strip line", stripComments("a // ACTION_OPEN_DOCUMENT\nb"), "a \nb");
        is("strip block", stripComments("a /* x /* y */ z */ b"), "a   b");
        is("keep string", stripComments("v(\"http://x\") // c"), "v(\"http://x\") ");
        is("upper ext kept", PickNaming.resolve("IMG_1.JPG", "image/jpeg"), "IMG_1.JPG");
        is("jpeg ext kept", PickNaming.resolve("a.jpeg", "image/jpeg"), "a.jpeg");
        is("other ext+unknown mime kept", PickNaming.resolve("x.txt", "text/plain"), "x.txt");
        is("dotted+unknown mime kept", PickNaming.resolve("opaque.v1", null), "opaque.v1");
        // MIME 表の全分岐。足した拡張子が hasMediaExt に通ること（表と集合のずれを止める）
        String[][] table = {
            {"image/jpeg", ".jpg"}, {"image/png", ".png"}, {"image/webp", ".webp"},
            {"image/gif", ".gif"}, {"image/avif", ".avif"}, {"image/heic", ".heic"},
            {"image/heif", ".heif"}, {"image/bmp", ".bmp"}, {"video/mp4", ".mp4"},
            {"video/webm", ".webm"}, {"video/quicktime", ".mov"}, {"video/x-m4v", ".m4v"},
            {"video/x-matroska", ".mkv"}, {"video/mp2t", ".ts"}, {"video/mpeg", ".mpg"},
            {"video/x-msvideo", ".avi"}, {"video/x-flv", ".flv"}, {"video/3gpp", ".3gp"},
            {"video/x-ms-wmv", ".wmv"},
        };
        for (String[] row : table) {
            is("ext " + row[0], PickNaming.extForMime(row[0]), row[1]);
            is("known " + row[1], PickNaming.hasMediaExt("n" + row[1]), true);
            is("resolve " + row[0], PickNaming.resolve("n.v1", row[0]), "n.v1" + row[1]);
        }
        is("unknown mime", PickNaming.extForMime("application/pdf"), null);
        is("null mime", PickNaming.extForMime(null), null);
        is("blank name", PickNaming.resolve("  ", "image/png"), "media.png");
        System.out.println("PickSpecProbe ok");
    }
}
