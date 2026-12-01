package app.r2gallery.r2_gallery;

import java.util.Arrays;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

/**
 * 選んだ URI の見せる名前の整え方。GET_CONTENT が返す URI は表示名を持たないことがあり、
 * 拡張子の無い名前のままだと一覧に出ず種類も拾えないので、MIME から拡張子を借りて足す。
 */
public final class PickNaming {
    private PickNaming() {}

    /** MIME（contentResolver.getType）から借りる拡張子。一覧に出る系統だけを返す。 */
    public static String extForMime(String mime) {
        if (mime == null) return null;
        switch (mime.toLowerCase(Locale.ROOT).split(";")[0].trim()) {
            case "image/jpeg": return ".jpg";
            case "image/png": return ".png";
            case "image/webp": return ".webp";
            case "image/gif": return ".gif";
            case "image/avif": return ".avif";
            case "image/heic": return ".heic";
            case "image/heif": return ".heif";
            case "image/bmp": return ".bmp";
            case "video/mp4": return ".mp4";
            case "video/webm": return ".webm";
            case "video/quicktime": return ".mov";
            case "video/x-m4v": return ".m4v";
            case "video/x-matroska": return ".mkv";
            case "video/mp2t": return ".ts";
            case "video/mpeg": return ".mpg";
            case "video/x-msvideo": return ".avi";
            case "video/x-flv": return ".flv";
            case "video/3gpp": return ".3gp";
            case "video/x-ms-wmv": return ".wmv";
            default: return null;
        }
    }

    /** 一覧に出る系統の拡張子（点なし・小文字）。extForMime が返す物と、別名の jpeg・mpeg と、MIME が video/mp2t に潰れる m2ts を足した集合 */
    private static final Set<String> MEDIA_EXTS = new HashSet<>(Arrays.asList(
            "jpg", "jpeg", "png", "webp", "gif", "avif", "heic", "heif", "bmp",
            "mp4", "webm", "mov", "m4v", "mkv", "ts", "m2ts", "mpg", "mpeg", "avi", "flv", "3gp", "wmv"));

    /** 名前が既知のメディア拡張子で終わるか。"opaque.v1" や末尾が点の "p." は終わらない */
    public static boolean hasMediaExt(String name) {
        int dot = name.lastIndexOf('.');
        if (dot < 0 || dot == name.length() - 1) return false;
        return MEDIA_EXTS.contains(name.substring(dot + 1).toLowerCase(Locale.ROOT));
    }

    /**
     * 既知のメディア拡張子で終わらない名前にだけ MIME から拡張子を足す。点があるだけでは拡張子と
     * みなさない（"opaque.v1" のような URI の末尾の通し ID が、拡張子なしで一覧から落ちるため）。
     * 既知の拡張子を持つ名前はそのまま通す（借りた拡張子で付け替えると選んだ側の名が変わって見える）。
     * 名が無い時は "media" を名乗る。
     */
    public static String resolve(String name, String mime) {
        String base = (name == null || name.trim().isEmpty()) ? "media" : name.trim();
        if (hasMediaExt(base)) return base;
        String ext = extForMime(mime);
        if (ext == null) return base;
        // 末尾が点の名に足すと "p..jpg" になるので点を落とす
        while (base.endsWith(".")) base = base.substring(0, base.length() - 1);
        return (base.isEmpty() ? "media" : base) + ext;
    }
}
