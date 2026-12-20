#!/usr/bin/env python3
"""issue・PR・コメントの本文に、書いてはいけないものが入っていないかを調べる（brain #110 の 1）。

止めるもの: 秘密の値と名前、弱点や攻め方の手順、DBの名前と接続先、金額、メールアドレス、
追加の禁止語（顧客名など。リポには置かず --extra か環境変数 PUBLIC_TEXT_EXTRA_FILE のファイルで渡す）。
注意だけで通すもの: パス、機械の名前、16進の並び、UUID の形など。

結果は「規則の名前・行番号・件数」だけを出す。当たった文字そのものは出さない。
本文を書き換えたり消したりはしない（見つけて知らせるだけ）。

使い方:
  python3 script/checks/public_text_check.py 下書き.md
  printf '%s' "$BODY" | python3 script/checks/public_text_check.py --extra 禁止語.txt
  --json を付けると機械向けの JSON で出す（skillsheet #615 など、呼び出す側のため）。
終了コード: 0=引っかかりなし、1=引っかかりあり、2=本文が空。
"""
import argparse
import json
import os
import re
import sys

TOKEN_PREFIXES = ["figd_", "ghp_", "gho_", "ghs_", "ghu_", "ghr_", "github_pat_", "sk-ant-", "sk-", "AKIA", "xoxb-", "xoxp-",
                  "cog_", "glpat-", "AIza", "npm_"]
# npm の標準の環境変数名（npm_config_cache など）は鍵ではないので止めない。
NPM_ENV_NAME_EXCLUDE = r"(?!npm_(?:config_|package_|lifecycle_|node_|execpath|command(?:[^A-Za-z0-9_-]|$)))"
TOKEN_PREFIX_PATTERN = (r"(?<![A-Za-z0-9_])" + NPM_ENV_NAME_EXCLUDE + r"(?:"
                        + "|".join(re.escape(x) for x in TOKEN_PREFIXES)
                        + r")(?!(?<=sk-)ant-(?![A-Za-z0-9_\-]))(?:[A-Za-z0-9_\-]{4,}|\.\.\.|…)")

RULES = [
    ("秘密の名前(大文字_TOKEN等)", r"\b[A-Z0-9]+(?:_[A-Z0-9]+)*_(TOKEN|KEY|SECRET|PASSWORD|PASS|CREDENTIALS?)\b"),
    ("秘密の名前(サービスアカウント)", r"(?i)op_service_account"),
    ("秘密の値(key=/token=)", r"(?i)\b(key|token|secret|password)\s*="),
    ("秘密の値(ops_)", r"ops_"),
    # 頭は \b ではなく「前が英数字でない」で見る。\b だと TOKEN_ghp_… のように _ の直後の鍵が素通りする。
    # 頭だけの語や短い断片は下の規則が見るので、ここは 6 字以上続く値だけを止める。
    ("秘密の値(よくある鍵の形)", r"(?<![A-Za-z0-9])(gh[pousr]_|github_pat_|sk-|xox[abp]-|AKIA)[A-Za-z0-9_\-]{6,}"),
    # 鍵の種類の頭。頭の後ろに 4 字以上、または「...」「…」が続けば、途中で切った形でも止める（brain #281）。
    # 頭だけの語（「figd_ の PAT」など）は止めない。前に英数字・_ が付く語（task-list の sk- など）も止めない。
    ("秘密の値(鍵の頭＋短い断片/省略)", TOKEN_PREFIX_PATTERN),
    ("秘密の値(秘密の言葉のすぐ後ろの長い並び)",
     r"(?i)\b(token|key|secret|password|passwd|api[_\-]?key)[\"']?(\s*[:=：]\s*|\s+)[\"']?(?=[A-Za-z0-9_\-+/=.]*\d)[A-Za-z0-9_\-+/=.]{16,}"),

    ("弱点・攻撃の手順", r"(?i)(脆弱性|攻撃手順|攻撃の手順|exploit|payload|bypass|権限昇格|privilege escalation|injection)"),
    ("DBの名前・接続先",
     r"(?i)(postgres(ql)?://|mysql://|mongodb(\+srv)?://|neon\.tech|database_url|database_id|database_name|\bdb_?name\b|\bd1\b.*\bid\b)"),
    ("金額", r"(?i)([¥￥]\s*\d|\d[\d,]*\s*(円|万円)|\$\s*\d|\d[\d,.]*\s*(usd|jpy|ドル))"),
    ("メールアドレス", r"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"),
]

# YAML のように鍵の行と値の行が分かれた形。行ごとの照合では鍵名と値が離れて素通りするため、
# この1規則だけは本文全体へ当てる。当たった文字そのものは出さない。
MULTILINE_SECRET_VALUE = (
    "秘密の値(秘密の言葉のすぐ後ろの長い並び)",
    r"(?i)\b(token|key|secret|password|passwd|api[_\-]?key)[\"']?\s*[:=：][ \t]*(?:\r?\n[ \t]*)+[\"']?(?=[A-Za-z0-9_\-+/=.]*\d)(?:[A-Za-z0-9_\-+/=.]|:(?=[A-Za-z0-9_\-+/=.])){16,}(?![A-Za-z0-9_\-+/=.])(?![\"']?\s*[:=：])",
)

def count_money(line):
    """金額らしい並びを線形に数える。長い数字列で正規表現の逆戻りを起こさないため。"""
    count = len(re.findall(r"(?i)(?:[¥￥]|\$)\s*\d", line))
    suffix = re.compile(r"\s*(?:円|万円|usd|jpy|ドル)", re.I)
    for match in re.finditer(r"\d[\d,]*", line):
        if suffix.match(line, match.end()):
            count += 1
    return count


def count_email(line):
    """メールアドレスらしい並びを @ 起点で数える。長い英数字列で逆戻りしないため。"""
    local_chars = set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._%+-")
    domain_chars = set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-")
    count = 0
    for at in (i for i, ch in enumerate(line) if ch == "@"):
        left = at
        while left > 0 and line[left - 1] in local_chars:
            left -= 1
        right = at + 1
        while right < len(line) and line[right] in domain_chars:
            right += 1
        local = line[left:at]
        domain = line[at + 1:right].rstrip(".-")
        if local and "." in domain:
            tld = domain.rsplit(".", 1)[-1]
            # 国際化ドメインは Punycode（xn--...）に変わるので、英字だけでなく
            # 数字とハイフンを含む末尾もメールアドレスとして数える。
            # GitHub が公開用に振る noreply だけは個人の連絡先として数えない。
            # それ以外の noreply を名乗るドメインまでは外さない。
            is_tld = tld.isalpha() or (tld.lower().startswith("xn--") and re.fullmatch(r"[A-Za-z0-9-]+", tld) is not None)
            github_noreply = domain.lower() in {"users.noreply.github.com", "noreply.github.com"}
            if len(tld) >= 2 and is_tld and not github_noreply:
                count += 1
    return count


NOTICES = [
    ("注意: パス", r"(?i)(\b[A-Z]:\\|/workspace|/home/|/Users/|/private/tmp|~/|/mnt/|/cursor/stores|/opt/)"),
    ("注意: 機械の名前", r"(?i)(mac\s*-?mini|\bwsl\b)"),
    ("注意: 16進の並び(コミット番号などなら問題なし)", r"\b(?=[0-9a-fA-F]*[a-fA-F])[0-9a-fA-F]{7,63}\b"),
    ("注意: 64字以上の16進", r"\b[0-9a-fA-F]{64,}\b"),
    ("注意: 26字の並び", r"\b(?=[A-Za-z0-9]*[A-Za-z])(?=[A-Za-z0-9]*[0-9])[A-Za-z0-9]{26}\b"),
    ("注意: UUIDの形", r"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"),
    ("注意: opの呼び出し", r"(?i)\bop\s+(read|item|signin|whoami|vault|run|inject)\b"),
]

# 付けてよいリンク（Notion の PBI、GitHub の issue・PR・コミット）は、16進と ID の検査の前に外す
ALLOWED_URL = re.compile(
    r"https://(app\.notion\.com/p/[0-9a-f]{32}|www\.notion\.so/[^\s)]*|github\.com/[\w.\-]+/[\w.\-]+/"
    r"((issues|pull)/\d+(#issuecomment-\d+)?|(blob|tree|commit)/[^\s)]+))(\?pvs=\d+)?")
URL_SENSITIVE = {"注意: 26字の並び", "注意: 16進の並び(コミット番号などなら問題なし)"}
# スキャナーの深刻度の分類名だけの行は攻め方の手順ではない。手順が書かれた行は残す。
SCANNER_CATEGORY_ONLY = re.compile(r"^\((?:[A-Z][A-Za-z]+ )+\([A-Z]{2,}\d+\)\)$")
# この検査の結果を引用したレビューでは、規則名が判定の対象ではなく引用にすぎない。
CHECKER_ATTACK_RULE_REFERENCE = re.compile(r"公開内容チェック:\s*弱点・攻撃の手順")


def load_extra(path):
    if not path:
        return []
    with open(path, encoding="utf-8") as f:
        return [w.strip() for w in f if w.strip() and not w.startswith("#")]


def check(text, extra=()):
    """本文を調べて (止めるもの, 注意) を返す。どちらも (規則の名前, 行番号, 件数) の並び。"""
    hits, notes = [], []
    for n, line in enumerate(text.splitlines(), 1):
        stripped = ALLOWED_URL.sub(" ", line)
        rule_line = "" if SCANNER_CATEGORY_ONLY.fullmatch(line.strip()) else CHECKER_ATTACK_RULE_REFERENCE.sub("公開内容チェック", line)
        for name, pat in RULES:
            if name == "金額":
                c = count_money(rule_line)
            elif name == "メールアドレス":
                c = count_email(rule_line)
            else:
                c = len(re.findall(pat, stripped if name in URL_SENSITIVE else rule_line))
            if c:
                hits.append((name, n, c))
        for name, pat in NOTICES:
            c = len(re.findall(pat, stripped if name in URL_SENSITIVE else line))
            if c:
                notes.append((name, n, c))
        for i, w in enumerate(extra, 1):
            c = line.lower().count(w.lower())
            if c:
                hits.append((f"追加の禁止語 {i} 番目", n, c))
    name, pattern = MULTILINE_SECRET_VALUE
    matches = list(re.finditer(pattern, text))
    for match in matches:
        hits.append((name, text.count("\n", 0, match.start()) + 1, 1))
    return hits, notes


def report(hits, notes, lines):
    out = [f"  {n} 行目: {name} × {c}（止めない。書いてよいか自分で確かめる）" for name, n, c in notes]
    if hits:
        out.append(f"止める: {len(hits)} 件引っかかりました（当たった文字は表示しません）")
        out += [f"  {n} 行目: {name} × {c}" for name, n, c in hits]
    else:
        out.append(f"OK: 引っかかり 0 件（{lines} 行、{len(RULES)} 規則）")
    return "\n".join(out)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--extra", metavar="禁止語ファイル",
                        help="追加の禁止語ファイル（環境変数 PUBLIC_TEXT_EXTRA_FILE より優先。最後の指定が効く）")
    parser.add_argument("--json", action="store_true", help="機械向けの JSON で出す")
    parser.add_argument("files", nargs="*", metavar="ファイル", help="調べるファイル。無ければ標準入力")
    args = parser.parse_args(sys.argv[1:] if argv is None else argv)
    extra_path = args.extra or os.environ.get("PUBLIC_TEXT_EXTRA_FILE") or None
    as_json = args.json
    files = args.files
    if files:
        parts = []
        for fp in files:
            with open(fp, encoding="utf-8") as f:
                parts.append(f.read())
        text = "\n".join(parts)
    else:
        parts = [sys.stdin.read()]
        text = parts[0]
    if not text.strip():
        print("止める: 文が空です")
        return 2
    extra = load_extra(extra_path)
    hits, notes = [], []
    offset = 0
    for part in parts:
        part_hits, part_notes = check(part, extra)
        hits.extend((name, line + offset, count) for name, line, count in part_hits)
        notes.extend((name, line + offset, count) for name, line, count in part_notes)
        offset += part.count("\n") + 1
    hits.sort(key=lambda hit: hit[1])
    notes.sort(key=lambda note: note[1])
    if as_json:
        print(json.dumps({"ok": not hits,
                          "hits": [{"rule": r, "line": n, "count": c} for r, n, c in hits],
                          "notices": [{"rule": r, "line": n, "count": c} for r, n, c in notes]},
                         ensure_ascii=False))
    else:
        print(report(hits, notes, len(text.splitlines())))
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main())
