#!/usr/bin/env python3
"""issue と PR の本文の書き方を調べる（brain #110 の 2）。AI は使わず、文字の規則だけで判定する。

issue: 次の5つの見出しがあり、中身が書いてあること。
  背景 / 今どこまで（今の状態 も可）/ 次にやること / 誰の判断待ち / 完了条件（完了の条件 も可）
PR:    概要 / 変更内容 / 関連Issue（中に #番号 か issue の URL があること。`Closes` / `Refs` でも可）
見出しだけ、「-」だけ、HTMLコメントだけ、「なし」「未記入」だけは未記入として扱う。
見出しの深さ（# の数）と、前の「①」などの番号は問わない。
前後の空白、全角と半角の括弧、絵文字、「(Why?)」のような括弧つきでも、見出しに名前や別名が含まれていれば同じ欄と見る。

使う側は設定ファイルで別名を足せる（既定の名前は、設定があってもそのまま通る）。
  {"issue": {"aliases": {"背景": ["(Why?)"]}, "optional": []},
   "pr": {"aliases": {"関連Issue": ["Issue リンク"]}, "extra_sections": ["見て欲しいポイント"]}}
CLI は --config パス。無ければ環境変数 TEXT_CHECKS_CONFIG。関数は check(text, kind, config=None)。

使い方:
  python3 script/checks/format_check.py --kind issue 本文.md
  python3 script/checks/format_check.py --kind issue --config 設定.json 本文.md
  printf '%s' "$BODY" | python3 script/checks/format_check.py --kind pr --json
終了コード: 0=そろっている、1=足りない、2=使い方または設定の誤り。
"""
import json
import os
import re
import sys
from pathlib import Path

ISSUE_SECTIONS = [
    ("背景", ("背景",)),
    ("今どこまで", ("今どこまで", "今の状態")),
    ("次にやること", ("次にやること",)),
    ("誰の判断待ち", ("誰の判断待ち",)),
    ("完了条件", ("完了条件", "完了の条件")),
]
PR_SECTIONS = [
    ("概要", ("概要",)),
    ("変更内容", ("変更内容",)),
    ("関連Issue", ("関連issue", "関連 issue")),
]
LINK = re.compile(r"(?i)\b(close[sd]?|fix(e[sd])?|resolve[sd]?|refs?)\s+([\w.\-]+/[\w.\-]+)?#\d+")
ISSUE_URL = re.compile(r"https?://github\.com/[\w.\-]+/[\w.\-]+/issues/\d+", re.I)
HASH_ISSUE = re.compile(r"(^|[^A-Za-z0-9_])#\d+\b")
HEADING = re.compile(r"^[ \t]*(#{1,6})[ \t]+(.*?)[ \t]*#*[ \t]*$")
LIST_ITEM = re.compile(r"^(?P<indent>[ \t]*)(?P<marker>[-+*]|\d{1,9}[.)])(?P<space>[ \t]+|$)")
FENCE_START = re.compile(r"^[^\S\n]*(`{3,}|~{3,})")
THEMATIC_BREAK = re.compile(r"^[ \t]*(?:(?:\*[ \t]*){3,}|(?:_[ \t]*){3,}|(?:-[ \t]*){3,})$")
DETAILS_OPEN_TAG = re.compile(r"<details(?=[\s>/])(?:[^<>]*)?>", re.I)
DETAILS_CLOSE_TAG = re.compile(r"</details\s*>", re.I)
HTML_TAG_START = re.compile(r"</?[A-Za-z][A-Za-z0-9-]*(?=[\s/>])")
HTML_TAG = re.compile(
    r"</?[A-Za-z][A-Za-z0-9-]*"
    r"(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*"
    "(?:\\s*=\\s*(?:[^\\s\"'=<>`]+|'[^']*'|\"[^\"]*\"))?)*"
    r"\s*/?>"
)
HTML_BLOCK_START = re.compile(
    r"</?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|pre|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?=[\s/>])",
    re.I,
)
EMPTY_WORDS = {"", "-", "ー", "なし", "未記入", "tbd", "todo", "n/a"}


def visual_width(text, start_col=0):
    """空白だけの文字列を読んだ後の表示桁を返す。タブは4桁ごとの位置まで進む。"""
    col = start_col
    for ch in text:
        if ch == " ":
            col += 1
        elif ch == "\t":
            col += 4 - col % 4
        else:
            break
    return col


def indent_width(line):
    """行頭の空白の表示桁を返す。"""
    return visual_width(line)


def list_content_indent(item):
    """リスト項目の本文が始まる表示桁を返す。"""
    indent_col = visual_width(item.group("indent"))
    marker_end = indent_col + len(item.group("marker"))
    space = item.group("space")
    if not space:
        return marker_end + 1
    content_indent = visual_width(space, marker_end)
    if content_indent - marker_end > 4:
        return marker_end + 1
    return content_indent


def list_item_content_parts(line, item):
    """リスト項目の本文と、元の行での開始位置を返す。"""
    content_indent = list_content_indent(item)
    indent_text = item.group("indent")
    idx = len(indent_text) + len(item.group("marker"))
    col = visual_width(indent_text) + len(item.group("marker"))
    while idx < len(line) and line[idx] in " \t" and col < content_indent:
        col = visual_width(line[idx], col)
        idx += 1
    if col > content_indent:
        return idx, " " * (col - content_indent) + line[idx:]
    return idx, line[idx:]


def list_item_content(line, item):
    """リスト項目の本文を返す。字下げが4桁を超える時は、超えた空白を本文へ残す。"""
    return list_item_content_parts(line, item)[1]


def valid_fence_opening(parsed):
    """開きフェンスとして使える行だけを返す。バッククートの info string に ` は入らない。"""
    if not parsed or (parsed[1][0] == "`" and "`" in parsed[2]):
        return None
    return parsed


def markdown_newlines(text):
    """CRLF と CR を LF へそろえる。Unicode の行区切りは Markdown の行末にしない。"""
    return text.replace("\r\n", "\n").replace("\r", "\n")


def markdown_lines(text, keepends=False):
    """Markdown の行だけへ分ける。Python の splitlines とは違い、U+2028 などで割らない。"""
    text = markdown_newlines(text)
    if not text:
        return []
    parts = text.split("\n")
    trailing = text.endswith("\n")
    if trailing:
        parts = parts[:-1]
    if not keepends:
        return parts
    last = len(parts) - 1
    return [part + ("\n" if trailing or index < last else "") for index, part in enumerate(parts)]


def scan_list_fences(text):
    """リスト内フェンスの位置、行ごとの字下げ、コード行を返す。

    逆順に親らしき箇条書きを探すと、直前のコード例の中の箇条書きを親と
    取り違える。フェンス・字下げコード・リストの容器はどれも前から終わりが
    決まるので、前向きに状態だけを読む。段落の遅延連結を考え、段落を
    継続できる行は字下げコードにしない。
    """
    text = markdown_newlines(text)
    lines = markdown_lines(text)
    out = {}
    line_containers = {}
    line_section_containers = {}
    code_lines = set()
    containers = []
    fence = None
    comment_owner = None
    in_indented_code = False
    can_lazy_continue = False

    def current_container(indent=None):
        if indent is None:
            return max((content_indent for content_indent, _ in containers), default=0)
        parent_indents = [content_indent for content_indent, _ in containers if content_indent <= indent]
        return max(parent_indents) if parent_indents else 0

    def current_section_container(indent=None):
        candidates = [
            (content_indent, section_indent)
            for content_indent, section_indent in containers
            if indent is None or content_indent <= indent
        ]
        if not candidates:
            return 0
        return max(candidates)[1]

    for line_no, line in enumerate(lines):
        indent = indent_width(line)
        parsed = parse_fence_line(line)
        stripped = line.lstrip(" \t")
        blank = not line.strip()

        if fence is not None:
            open_marker, low, high = fence
            is_closer = (
                parsed
                and low <= indent <= high
                and parsed[1][0] == open_marker[0]
                and len(parsed[1]) >= len(open_marker)
                and not parsed[2].strip()
            )
            if is_closer:
                line_containers[line_no] = low
                code_lines.add(line_no)
                fence = None
                can_lazy_continue = False
                continue
            if not blank and indent < low:
                fence = None
                containers = [entry for entry in containers if entry[0] <= indent]
            else:
                line_containers[line_no] = low
                code_lines.add(line_no)
                continue

        if comment_owner is not None:
            line_containers[line_no] = current_container()
            if "-->" in line:
                comment_owner = None
                can_lazy_continue = False
                continue
            if not blank and indent < comment_owner:
                comment_owner = None
                containers = [entry for entry in containers if entry[0] <= indent]
            else:
                continue

        parent_candidate = current_container(indent)
        relative_indent = indent - parent_candidate
        item = LIST_ITEM.match(line)
        heading = HEADING.match(line)
        opening = valid_fence_opening(parsed)
        block_comment = relative_indent <= 3 and stripped.startswith("<!--")
        blockquote = relative_indent <= 3 and stripped.startswith(">")
        structural = bool(
            relative_indent <= 3
            and (item or opening or heading or blockquote or THEMATIC_BREAK.match(line) or block_comment)
        )

        if in_indented_code:
            if blank:
                line_containers[line_no] = parent_candidate
                code_lines.add(line_no)
                continue
            if relative_indent >= 4:
                line_containers[line_no] = parent_candidate
                code_lines.add(line_no)
                continue
            in_indented_code = False

        if blank:
            line_containers[line_no] = parent_candidate
            can_lazy_continue = False
            continue

        if can_lazy_continue and not structural and (relative_indent < 4 or not heading):
            # 段落の遅延連結はリストの外側の字下げでも同じ項目へ残る。
            # 字下げコードは段落を中断できないが、見出しらしい行は容器外の字下げコードになりうる。
            line_containers[line_no] = current_container()
            continue

        containers = [entry for entry in containers if entry[0] <= indent]
        parent = current_container(indent)
        relative_indent = indent - parent
        line_containers[line_no] = parent
        line_section_containers[line_no] = current_section_container(indent)

        if block_comment:
            if stripped.find("-->", 4) == -1:
                comment_owner = parent
            can_lazy_continue = False
            continue

        if THEMATIC_BREAK.match(line) and relative_indent <= 3:
            can_lazy_continue = False
            continue

        if item and relative_indent <= 3:
            content_indent = list_content_indent(item)
            marker = item.group("marker")
            ordered = marker[:-1].isdigit() and marker[-1:] in ".)"
            section_indent = visual_width(item.group("indent")) + 3 if ordered else content_indent
            if all(content_indent != existing for existing, _ in containers):
                containers.append((content_indent, section_indent))
            item_content = list_item_content(line, item)
            item_fence = valid_fence_opening(parse_fence_line(item_content))
            if item_fence and item_fence[0] <= 3:
                low = content_indent
                high = low + 3
                out[line_no] = (low, high)
                fence = (item_fence[1], low, high)
                code_lines.add(line_no)
                can_lazy_continue = False
            else:
                item_leading = item_content[: len(item_content) - len(item_content.lstrip())]
                item_stripped = item_content.lstrip()
                item_heading = HEADING.match(item_content) if visual_width(item_leading) <= 3 else None
                if item_heading:
                    can_lazy_continue = False
                elif visual_width(item_leading) <= 3 and item_stripped.startswith("<!--"):
                    if item_stripped.find("-->", 4) == -1:
                        comment_owner = content_indent
                    can_lazy_continue = False
                elif visual_width(item_leading) >= 4:
                    in_indented_code = True
                    code_lines.add(line_no)
                    can_lazy_continue = False
                else:
                    can_lazy_continue = True
            continue

        if opening and relative_indent <= 3:
            low = parent
            high = low + 3
            if containers:
                out[line_no] = (low, high)
            fence = (opening[1], low, high)
            code_lines.add(line_no)
            can_lazy_continue = False
            continue

        if relative_indent >= 4:
            in_indented_code = True
            code_lines.add(line_no)
            can_lazy_continue = False
            continue

        if blockquote and relative_indent <= 3:
            # 空の引用は段落を始めない。中身のある引用だけ、続き行を段落へ繋げる。
            can_lazy_continue = bool(stripped[1:].strip())
            continue

        can_lazy_continue = not (heading or THEMATIC_BREAK.match(line))

    return out, line_containers, code_lines, line_section_containers

def list_indented_fence_lines(text):
    """リストの中で開くフェンスの行ごとに、親リストの字下げ範囲を返す。"""
    return scan_list_fences(text)[0]


def fence_closed_by_container(line, fence):
    """開いているフェンスのリストより浅い行なら、フェンスがそこで終わる。"""
    return fence is not None and bool(line.strip()) and indent_width(line) < fence[1]


def heading_container(line, container_indent=0):
    """見出しが属する容器の字下げを返す。箇条書きの行で始まる見出しは項目の本文に属する。"""
    item = LIST_ITEM.match(line)
    if item:
        content = list_item_content(line, item)
        if HEADING.match(content):
            marker = item.group("marker")
            if marker[:-1].isdigit() and marker[-1:] in ".)":
                return visual_width(item.group("indent")) + 3
            return list_content_indent(item)
    return container_indent


def match_heading(line, container_indent=0):
    """Markdown の見出しだけを返す。リストの中では親の本文からの字下げで判定する。"""
    m = HEADING.match(line)
    if m:
        relative_indent = max(0, indent_width(line[:m.start(1)]) - container_indent)
        if relative_indent <= 3:
            return m
        return None
    item = LIST_ITEM.match(line)
    if not item:
        return None
    content = list_item_content(line, item)
    m = HEADING.match(content)
    if not m:
        return None
    if visual_width(content[:m.start(1)]) > 3:
        return None
    return m


def html_tag_end(text, start):
    """CommonMark の inline HTML として成立するタグの終端を返す。"""
    match = HTML_TAG.match(text, start)
    if not match or re.search(r"\n[ \t]*\n", match.group(0)):
        return None
    return match.end()


def details_open_end(text, start):
    """有効な details 開始タグの終端を返す。属性値の < や > をタグの端と取り違えない。"""
    end = html_tag_end(text, start)
    if end is None or not re.match(r"<details(?=[\s/>])", text[start:], re.I):
        return None
    return end



def html_block_line_start(text, start):
    """CommonMark の type 1-6 の HTML ブロックを始める位置なら True。"""
    line_start = text.rfind("\n", 0, start) + 1
    leading = text[line_start:start]
    if leading.strip() or visual_width(leading) > 3:
        return False
    return HTML_BLOCK_START.match(text, start) is not None


def angle_link_destination(text, start):
    """[x](<...>) のリンク先の <...> の中なら True。"""
    line_start = text.rfind("\n", 0, start) + 1
    opener = text.rfind("](", line_start, start)
    if opener == -1:
        return False
    between = text[opener + 2:start]
    return bool(re.fullmatch(r"\s*", between)) and ")" not in between


def strip_html_comments(text):
    """Markdown で表示されない HTML コメントだけを外す。

    インラインコードやフェンスの中の `<!--` はコメントではなく表示される文字なので、
    そこから後続の本文まで消さない。Markdown パーサを持ち込まず、コメント・
    バッククートのコードスパン・フェンスだけを状態機械で読む。
    """
    text = markdown_newlines(text)
    list_indented, line_containers, code_lines, _ = scan_list_fences(text)
    list_indented_starts = {}
    line_container_starts = {}
    code_line_starts = set()
    list_comment_starts = {}
    position = 0
    for line_no, line in enumerate(markdown_lines(text, keepends=True)):
        if line_no in list_indented:
            list_indented_starts[position] = list_indented[line_no]
        line_container_starts[position] = line_containers.get(line_no, 0)
        if line_no in code_lines:
            code_line_starts.add(position)
        item = LIST_ITEM.match(line)
        if item:
            content_index, content = list_item_content_parts(line, item)
            leading = content[: len(content) - len(content.lstrip())]
            stripped = content.lstrip()
            if visual_width(leading) <= 3 and stripped.startswith("<!--"):
                comment_index = content_index + len(content) - len(stripped)
                list_comment_starts[position + comment_index] = list_content_indent(item)
        position += len(line)
    def heading_starts_block(pos):
        if pos >= end_of_text:
            return False
        line_end = text.find("\n", pos)
        line_end = end_of_text if line_end == -1 else line_end
        line = text[pos:line_end]
        if not HEADING.match(line):
            return False
        container = line_container_starts.get(pos, 0)
        return indent_width(line) - container <= 3

    out = []
    i = 0
    in_comment = False
    in_comment_owner = None
    details_depth = 0
    html_block_active = False
    code_ticks = 0
    fence = None
    at_line_start = True
    line_blank = True
    end_of_text = len(text)

    def emit_chunk(chunk):
        if details_depth:
            out.append("".join(ch for ch in chunk if ch == "\n"))
        else:
            out.append(chunk)

    def top_level_heading_start(pos):
        line_start = text.rfind("\n", 0, pos) + 1
        leading = text[line_start:pos]
        return (
            line_container_starts.get(line_start, 0) == 0
            and visual_width(leading) <= 3
            and re.match(r"#{1,6}(?:[ \t]|$)", text[pos:]) is not None
        )

    while i < end_of_text:
        if at_line_start and not in_comment and code_ticks == 0 and i in code_line_starts:
            line_end = text.find("\n", i)
            end = end_of_text if line_end == -1 else line_end + 1
            emit_chunk(text[i:end])
            i = end
            at_line_start = True
            continue
        if at_line_start and not in_comment and code_ticks == 0:
            line_end = text.find("\n", i)
            line_end = end_of_text if line_end == -1 else line_end
            line = text[i:line_end]
            if fence_closed_by_container(line, fence):
                fence = None
            parsed = parse_fence_line(line)
            is_fence_line = False
            if parsed:
                indent, marker, rest = parsed
                if fence is None:
                    # バッククートの開きフェンスの info string に ` は入らない。
                    if marker[0] != "`" or "`" not in rest:
                        bounds = list_indented_starts.get(i)
                        if bounds and bounds[0] <= indent <= bounds[1]:
                            fence = (marker, bounds[0], bounds[1])
                            is_fence_line = True
                        elif indent <= 3:
                            fence = (marker, 0, 3)
                            is_fence_line = True
                else:
                    _, low, high = fence
                    # 閉じフェンスに説明文字は付かない。付いた行はコードの中身。
                    if low <= indent <= high and marker[0] == fence[0][0] and len(marker) >= len(fence[0]):
                        if not rest.strip():
                            fence = None
                        is_fence_line = True
            if is_fence_line:
                end = end_of_text if line_end == end_of_text else line_end + 1
                emit_chunk(text[i:end])
                i = end
                at_line_start = True
                continue
        if fence is not None:
            newline = text.find("\n", i)
            end = end_of_text if newline == -1 else newline + 1
            emit_chunk(text[i:end])
            i = end
            at_line_start = True
            continue

        ch = text[i]
        if in_comment:
            if at_line_start and in_comment_owner is None and heading_starts_block(i):
                # 段落の中で始まったコメントは、見出しなど次のブロックをまたがない。
                # 閉じ記号が見出しの中にあっても、見出しの印は表示される本文として残す。
                in_comment = False
                in_comment_owner = None
                continue
            if text.startswith("-->", i):
                in_comment = False
                in_comment_owner = None
                i = i + 3
                at_line_start = False
                continue
            if at_line_start and in_comment_owner is not None:
                line_end = text.find("\n", i)
                line_end = end_of_text if line_end == -1 else line_end
                if text[i:line_end].strip():
                    container = line_container_starts.get(i, 0)
                    if container < in_comment_owner:
                        in_comment = False
                        in_comment_owner = None
                        continue
            if ch == "\n":
                out.append(ch)
                at_line_start = True
            else:
                at_line_start = False
            i += 1
            continue

        if code_ticks:
            if ch == "`":
                run = 1
                while i + run < end_of_text and text[i + run] == "`":
                    run += 1
                if not details_depth:
                    out.append(text[i:i + run])
                line_blank = False
                if run == code_ticks:
                    code_ticks = 0
                i += run
            else:
                if ch == "\n" or not details_depth:
                    out.append(ch)
                at_line_start = ch == "\n"
                if ch == "\n":
                    # コードスパンは段落をまたがない。見出しは空行がなくても段落を切る。
                    if line_blank or heading_starts_block(i + 1):
                        code_ticks = 0
                    line_blank = True
                elif ch not in (" ", "\t"):
                    line_blank = False
                i += 1
            continue

        backslashes = 0
        j = i - 1
        while j >= 0 and text[j] == "\\":
            backslashes += 1
            j -= 1
        line_start = text.rfind("\n", 0, i) + 1
        comment_prefix = text[line_start:i]
        container = line_container_starts.get(line_start, 0)
        block_comment_start = (
            not comment_prefix.strip()
            and visual_width(comment_prefix) - container <= 3
        )
        if text.startswith("<!--", i) and backslashes % 2 == 0 and i in list_comment_starts:
            in_comment = True
            in_comment_owner = list_comment_starts[i]
            i += 4
            at_line_start = False
            continue
        if text.startswith("<!--", i) and backslashes % 2 == 0 and (
            text.find("-->", i + 4) != -1 or block_comment_start
        ):
            in_comment = True
            in_comment_owner = container if block_comment_start else None
            i += 4
            at_line_start = False
            continue
        if html_block_active and top_level_heading_start(i):
            html_block_active = False
        if not html_block_active and html_block_line_start(text, i):
            html_block_active = True
            code_ticks = 0
        details_close = DETAILS_CLOSE_TAG.match(text, i)
        if details_close and backslashes % 2 == 0 and not angle_link_destination(text, i):
            details_depth = max(0, details_depth - 1)
            tag_text = details_close.group(0)
            out.append("\n" * tag_text.count("\n"))
            i = details_close.end()
            at_line_start = False
            line_blank = False
            continue
        details_open_end_pos = details_open_end(text, i)
        if details_open_end_pos is not None and backslashes % 2 == 0 and not angle_link_destination(text, i):
            tag_text = text[i:details_open_end_pos]
            if not tag_text.rstrip().endswith("/>"):
                details_depth += 1
            out.append("\n" * tag_text.count("\n"))
            i = details_open_end_pos
            at_line_start = False
            line_blank = False
            continue
        tag_end = html_tag_end(text, i)
        if tag_end is not None and backslashes % 2 == 0 and not angle_link_destination(text, i):
            tag_text = text[i:tag_end]
            if not details_depth and re.match(r"<br(?=[\s/>])", tag_text, re.I):
                out.append(" ")
            href = re.match(r"<a(?=[\s/>])", tag_text, re.I) and re.search(
                "href\\s*=\\s*([\"'])(.*?)\\1", tag_text, re.I
            )
            if href and not details_depth:
                out.append(" " + href.group(2) + " ")
            out.append("\n" * tag_text.count("\n"))
            i = tag_end
            at_line_start = False
            line_blank = False
            continue
        if ch == "`" and backslashes % 2 == 0 and not html_block_active:
            line_start = text.rfind("\n", 0, i) + 1
            leading = text[line_start:i]
            container = line_container_starts.get(line_start, 0)
            indented_code_start = (
                not leading.strip()
                and visual_width(leading) - container >= 4
            )
            run = 1
            while i + run < end_of_text and text[i + run] == "`":
                run += 1
            closing = re.search(r"(?<!`)" + "`" * run + r"(?!`)", text[i + run:])
            code_ticks = run if closing and not indented_code_start else 0
            if not details_depth:
                out.append(text[i:i + run])
            line_blank = False
            i += run
            at_line_start = False
            continue

        if ch == "\n" or not details_depth:
            out.append(ch)
        at_line_start = ch == "\n"
        if ch == "\n":
            if line_blank:
                html_block_active = False
            line_blank = True
        elif not ch.isspace():
            line_blank = False
        i += 1
    return "".join(out)


def parse_fence_line(line):
    """行の字下げ・フェンス印・残りを返す。フェンスでない行は None。"""
    match = re.match(r"^([^\S\n]*)(`{3,}|~{3,})(.*)$", line)
    if not match:
        return None
    return visual_width(match.group(1)), match.group(2), match.group(3)


def fence_after_line(line, fence, indent_bounds=None):
    """1行読んだ後のフェンス状態を返す。閉じフェンスに説明文字は付かない。"""
    parsed = parse_fence_line(line)
    if not parsed:
        return fence
    indent, marker, rest = parsed
    if fence is None:
        # バッククートの開きフェンスの info string に ` は入らない。
        if marker[0] == "`" and "`" in rest:
            return fence
        if indent_bounds:
            low, high = indent_bounds
            if low <= indent <= high:
                return (marker, low, high)
        if indent <= 3:
            return (marker, 0, 3)
        return fence
    _, low, high = fence
    if low <= indent <= high and marker[0] == fence[0][0] and len(marker) >= len(fence[0]) and not rest.strip():
        return None
    return fence


def strip_fenced_code(text):
    """フェンスの中身を外す。コード例の `#123` を本文の参照と取り違えないため。"""
    text = markdown_newlines(text)
    out = []
    fence = None
    list_indented = list_indented_fence_lines(text)
    for line_no, line in enumerate(markdown_lines(text)):
        if fence_closed_by_container(line, fence):
            fence = None
        before = fence
        fence = fence_after_line(line, fence, list_indented.get(line_no))
        if before is not None or fence is not None:
            continue
        out.append(line)
    return "\n".join(out)


WIDTH = str.maketrans({
    "（": "(", "）": ")", "［": "[", "］": "]", "｛": "{", "｝": "}",
    "？": "?", "！": "!", "：": ":", "；": ";", "　": " ",
})
KIND_KEYS = {"aliases", "extra_sections", "optional", "require_issue_link_keyword"}


class ConfigError(ValueError):
    """設定ファイルの中身や指定が正しくない。"""


def section_maps(text):
    """見出しごとの本文を、(集約した本文, 直接書いた本文) の2種類で返す。

    小見出しの中身は、開いている親の欄の集約本文にも入れる。欄の中身を小見出し以下に
    書く形で、親の欄が空扱いになるのを防ぐため。直接本文には一番内側の欄の行だけを入れ、
    関連Issueの参照が後続の小見出しから混入しないようにする。
    フェンス（``` または ~~~）の中の # 始まりの行はコードなので見出しにしない。
    同じ名前の見出しが2回出たら集約本文はつなげる。直接本文は欄ごとに分け、
    別々の欄の語を1つの参照へ組み合わせない。
    """
    def merge(title, body, direct_entries):
        direct = "\n".join(line for _, line in direct_entries)
        out[title] = (out[title] + "\n" + body).strip("\n") if title in out else body
        direct_out.setdefault(title, []).append(direct)
        direct_lines_out.setdefault(title, []).append([line_no for line_no, _ in direct_entries])

    def close(level):
        while open_sections and open_sections[-1][1] >= level:
            title, _, buf, direct_buf, _ = open_sections.pop()
            merge(title, "\n".join(buf), direct_buf)

    def close_deeper(container):
        while open_sections and open_sections[-1][4] > container:
            title, _, buf, direct_buf, _ = open_sections.pop()
            merge(title, "\n".join(buf), direct_buf)

    def close_for_heading(level, container):
        close_deeper(container)
        while (
            open_sections
            and open_sections[-1][1] >= level
            and open_sections[-1][4] == container
        ):
            title, _, buf, direct_buf, _ = open_sections.pop()
            merge(title, "\n".join(buf), direct_buf)

    # HTMLコメントの中の見出しは表示されないので、欄の判定へ入れない。
    # 行番号を保ったまま外すので、フェンスと字下げコードの判定は除去前の本文で行う。
    # コメントを空白へ置き換えた後に読み直すと、空行でリストや字下げコードが
    # 本来より早く終わって見えるため。
    text = markdown_newlines(text)
    list_indented, line_containers, code_lines, line_section_containers = scan_list_fences(text)
    original_lines = markdown_lines(text)
    text = strip_html_comments(text)
    stripped_lines = markdown_lines(text)
    out = {}
    direct_out = {}
    direct_lines_out = {}
    open_sections = []
    for line_no, line in enumerate(stripped_lines):
        original_line = original_lines[line_no]
        # ブロック構造はコメント除去前の行で決める。コメントを消した後の文字の
        # 連結で見出しを新設せず、見出しの中のコメントだけは表示名から外す。
        raw_match = (
            match_heading(original_line, line_containers.get(line_no, 0))
            if line_no not in code_lines and line.strip()
            else None
        )
        if raw_match:
            stripped_match = match_heading(line, line_containers.get(line_no, 0))
            if not stripped_match:
                raw_match = None
        if raw_match:
            title = stripped_match.group(2).strip()
            level = len(raw_match.group(1))
            container = heading_container(original_line, line_section_containers.get(line_no, line_containers.get(line_no, 0)))
            close_for_heading(level, container)
            open_sections.append((title, level, [], [], container))
        else:
            if line.strip():
                close_deeper(line_section_containers.get(line_no, line_containers.get(line_no, 0)))
            for _, _, buf, _, _ in open_sections:
                buf.append(line)
            if open_sections:
                open_sections[-1][3].append((line_no, line))
    close(0)
    return out, direct_out, direct_lines_out, code_lines


def sections(text):
    """見出しごとに本文を分ける。返り値は {見出しの文字: 中身}。"""
    return section_maps(text)[0]


def normalize_title(title):
    """照合用に、空白と全角半角の括弧・記号をそろえる。"""
    t = (title or "").strip().translate(WIDTH).lower()
    t = re.sub(r"\s+", " ", t)
    t = re.sub(r"\s*\(\s*", "(", t)
    t = re.sub(r"\s*\)\s*", ")", t)
    return t


def heading_matches(title, names):
    """見出しに、欄の名前または別名が合えば True。

    文字列の別名は従来どおり部分一致。設定で {"text": "変更", "match": "exact"}
    または "prefix" を渡した別名だけ、完全一致か前方一致で見る。
    """
    t = normalize_title(title)
    if not t:
        return False
    for name in names:
        if isinstance(name, dict):
            n = normalize_title(name.get("text", ""))
            mode = name.get("match")
        else:
            n = normalize_title(name)
            mode = "contains"
        if not n:
            continue
        if mode == "exact" and t == n:
            return True
        if mode == "prefix" and t.startswith(n):
            return True
        if mode == "contains" and n in t:
            return True
    return False


def is_empty(body):
    # 表示されない HTML コメントは、欄へ分ける前の本文全体ですでに外してある。
    # ここで抜き出した本文へもう一度 strip_html_comments を掛けると、リストの
    # 入れ子や字下げの文脈が失われ、字下げコードとして表示される例まで消える。
    # チェックボックスの印（[ ]・[x]）は中身の有無に関係ないので外す。
    rest = []
    _, _, code_lines, _ = scan_list_fences(body)
    for line_no, ln in enumerate(markdown_lines(body)):
        if line_no in code_lines and ln.strip():
            # 字下げコードの出力例は表示される本文なので、中身が N/A や [x] だけでも空欄にしない。
            return False
        line = re.sub(r"^\[\s*[xX]?\]\s*", "", ln.strip().lstrip("-*• ")).strip()
        rest.extend(part.strip() for part in re.split(r"\s+", line))
    return all(r.lower() in EMPTY_WORDS for r in rest)


def has_issue_ref(body):
    """#番号、issue の URL、または Closes / Refs #番号 があれば True。

    HTMLコメントの中の番号は画面に出ないので数えない。フォームの初期値に
    例だけが残った本文を、関連付け済みと取り違えないため。
    """
    visible = strip_html_comments(body)
    return bool(LINK.search(visible) or ISSUE_URL.search(visible) or HASH_ISSUE.search(visible))


def has_linking_issue_ref(body):
    """Closes / Refs などの結ぶ語付きの参照だけを数える。"""
    visible = strip_html_comments(body)
    return bool(LINK.search(visible))


def _known_labels(kind):
    base = ISSUE_SECTIONS if kind == "issue" else PR_SECTIONS
    return [label for label, _ in base]


def _resolve_label(key, known):
    for label in known:
        if key == label or key.lower() == label.lower():
            return label
    return None


def _string_list(value, where):
    if value is None:
        return []
    if not isinstance(value, list) or not all(isinstance(x, str) and x.strip() for x in value):
        raise ConfigError(f"「{where}」は空でない文字列の配列にしてください")
    return [x.strip() for x in value]


def _alias_list(value, where):
    if value is None:
        return []
    if not isinstance(value, list):
        raise ConfigError(f"「{where}」は空でない文字列か別名オブジェクトの配列にしてください")
    out = []
    for item in value:
        if isinstance(item, str) and item.strip():
            out.append(item.strip())
            continue
        if isinstance(item, dict) and isinstance(item.get("text"), str) and item["text"].strip():
            match = item.get("match", "contains")
            if match not in ("contains", "exact", "prefix"):
                raise ConfigError(f"「{where}」の match は contains・exact・prefix のどれかにしてください")
            out.append({"text": item["text"].strip(), "match": match})
            continue
        raise ConfigError(f"「{where}」は空でない文字列か別名オブジェクトの配列にしてください")
    return out


def validate_config(data):
    """設定の dict を検査して正規化する。未指定は None。"""
    if data is None:
        return None
    if not isinstance(data, dict):
        raise ConfigError("設定のトップはオブジェクトにしてください")
    unknown = set(data) - {"issue", "pr"}
    if unknown:
        raise ConfigError("設定のキーが違います: " + ", ".join(sorted(unknown)))
    out = {}
    for kind in ("issue", "pr"):
        if kind not in data:
            continue
        block = data[kind]
        if not isinstance(block, dict):
            raise ConfigError(f"「{kind}」はオブジェクトにしてください")
        bad = set(block) - KIND_KEYS
        if bad:
            raise ConfigError(f"「{kind}」のキーが違います: " + ", ".join(sorted(bad)))
        extras = _string_list(block.get("extra_sections"), f"{kind}.extra_sections")
        defaults = _known_labels(kind)
        for name in extras:
            if _resolve_label(name, defaults):
                raise ConfigError(
                    f"「{kind}.extra_sections」の「{name}」は既定の見出しです。aliases に書いてください"
                )
        known = defaults + extras
        aliases_in = block.get("aliases", {})
        if aliases_in is None:
            aliases_in = {}
        if not isinstance(aliases_in, dict):
            raise ConfigError(f"「{kind}.aliases」はオブジェクトにしてください")
        aliases = {}
        for key, val in aliases_in.items():
            if not isinstance(key, str) or not key.strip():
                raise ConfigError(f"「{kind}.aliases」のキーは空でない文字列にしてください")
            label = _resolve_label(key.strip(), known)
            if label is None:
                raise ConfigError(f"「{kind}.aliases」のキー「{key}」は見出しにありません")
            aliases[label] = _alias_list(val, f"{kind}.aliases.{key}")
        optional = _string_list(block.get("optional"), f"{kind}.optional")
        resolved_optional = []
        for name in optional:
            label = _resolve_label(name, known)
            if label is None:
                raise ConfigError(f"「{kind}.optional」の「{name}」は見出しにありません")
            resolved_optional.append(label)
        require_link = block.get("require_issue_link_keyword", False)
        if not isinstance(require_link, bool):
            raise ConfigError(f"「{kind}.require_issue_link_keyword」は true か false にしてください")
        out[kind] = {"aliases": aliases, "extra_sections": extras, "optional": resolved_optional,
                     "require_issue_link_keyword": require_link}
    return out


def load_config(source):
    """パスまたは dict を読んで検査する。未指定は None。失敗は ConfigError。"""
    if source is None or source == "":
        return None
    if isinstance(source, dict):
        return validate_config(source)
    path = Path(source)
    try:
        raw = path.read_text(encoding="utf-8")
    except OSError as exc:
        raise ConfigError(f"設定ファイルが読めません: {exc}")
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ConfigError(f"設定がJSONではありません: {exc}")
    return validate_config(data)


def section_plan(kind, config=None):
    """検査する見出しの一覧を返す。各要素は (正式名, 名前と別名, 任意か)。"""
    if kind not in ("issue", "pr"):
        raise ConfigError("--kind は issue か pr です")
    cfg = (config or {}).get(kind) or {}
    aliases = cfg.get("aliases") or {}
    extras = cfg.get("extra_sections") or []
    optional = set(cfg.get("optional") or [])
    base = ISSUE_SECTIONS if kind == "issue" else PR_SECTIONS
    plan = []
    for label, names in base:
        plan.append((label, tuple(names) + tuple(aliases.get(label, ())), label in optional))
    for label in extras:
        names = (label,) + tuple(aliases.get(label, ()))
        plan.append((label, names, label in optional))
    return plan


def check(text, kind, config=None):
    """足りないものの一覧を返す。空ならそろっている。

    config は検査済みの dict、ファイルのパス、または None。
    設定が不正なときは ConfigError を送る。
    """
    if kind not in ("issue", "pr"):
        raise ConfigError("--kind は issue か pr です")
    cfg = load_config(config) if not isinstance(config, dict) else validate_config(config)
    found, direct_found, direct_line_numbers, code_lines = section_maps(text)
    problems = []
    for label, names, optional in section_plan(kind, cfg):
        matching_titles = [t for t in found if heading_matches(t, names)]
        exact_names = {normalize_title(n.get("text", "") if isinstance(n, dict) else n) for n in names}
        exact_titles = [t for t in matching_titles if normalize_title(t) in exact_names]
        exact_pairs = [(t, found[t]) for t in exact_titles]
        exact_title_set = set(exact_titles)
        other_pairs = [(t, found[t]) for t in matching_titles if t not in exact_title_set]
        # 完全一致の空欄だけでは部分一致の記入済み欄を隠さない。完全一致に中身が
        # ある時だけ、その欄を優先して部分一致の欄を見ない。
        if any(not is_empty(body) for _, body in exact_pairs):
            candidate_pairs = exact_pairs
        else:
            candidate_pairs = exact_pairs + other_pairs
        candidates = [body for _, body in candidate_pairs]
        candidate_titles = [title for title, _ in candidate_pairs]
        body = next((candidate for candidate in candidates if not is_empty(candidate)), candidates[0] if candidates else None)
        if body is None:
            if optional:
                continue
            problems.append(f"見出し「{label}」がありません")
        elif is_empty(body):
            problems.append(f"「{label}」が未記入です")
        elif kind == "pr" and label == "関連Issue":
            strict = bool(((cfg or {}).get("pr") or {}).get("require_issue_link_keyword"))
            ref_bodies = []
            for title in candidate_titles:
                direct_bodies = direct_found.get(title, [])
                line_number_groups = direct_line_numbers.get(title, [])
                for direct_body, line_numbers in zip(direct_bodies, line_number_groups):
                    ref_bodies.append(
                        "\n".join(
                            line
                            for line, line_no in zip(markdown_lines(direct_body), line_numbers)
                            if line_no not in code_lines
                        )
                    )
            has_ref = any(
                has_linking_issue_ref(ref_body) if strict else has_issue_ref(ref_body)
                for ref_body in ref_bodies
            )
            if not has_ref:
                problems.append("「関連Issue」に #番号 か issue の URL がありません")
    return problems


def main(argv=None):
    args = list(sys.argv[1:] if argv is None else argv)
    kind, as_json, config_path, files = "issue", False, None, []
    i = 0
    while i < len(args):
        if args[i] in ("-h", "--help"):
            print(__doc__.strip())
            return 0
        if args[i] == "--kind":
            if i + 1 >= len(args):
                print("--kind には issue か pr を付けてください", file=sys.stderr)
                return 2
            kind = args[i + 1]
            i += 2
        elif args[i] == "--config":
            if i + 1 >= len(args):
                print("--config には設定ファイルのパスを付けてください", file=sys.stderr)
                return 2
            config_path = args[i + 1]
            i += 2
        elif args[i] == "--json":
            as_json = True
            i += 1
        elif args[i].startswith("-"):
            print("使える引数は --kind --config --json とファイルです", file=sys.stderr)
            return 2
        else:
            files.append(args[i])
            i += 1
    if kind not in ("issue", "pr"):
        print("--kind は issue か pr です", file=sys.stderr)
        return 2
    if len(files) > 1:
        print("ファイルは1つだけ指定してください", file=sys.stderr)
        return 2
    if config_path is None:
        config_path = os.environ.get("TEXT_CHECKS_CONFIG") or None
    try:
        config = load_config(config_path)
        if files:
            text = Path(files[0]).read_text(encoding="utf-8")
        else:
            text = sys.stdin.read()
        problems = check(text, kind, config)
    except ConfigError as exc:
        print(str(exc), file=sys.stderr)
        if as_json:
            print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        return 2
    except OSError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    if as_json:
        print(json.dumps({"ok": not problems, "kind": kind, "problems": problems}, ensure_ascii=False))
    elif problems:
        print(f"足りない: {len(problems)} 件（{kind}）")
        print("\n".join("  - " + p for p in problems))
    else:
        print(f"OK: 書き方がそろっています（{kind}）")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
