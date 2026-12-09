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
import bisect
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
PRE_CLOSE_TAG = re.compile(r"</pre\s*>", re.I)
HREF_VALUE_MARK = "\ue000"
IMAGE_VALUE_MARK = "\ue001"
HTML_ATTR = re.compile(
    r"\s+([A-Za-z_:][A-Za-z0-9_.:-]*)"
    r"(?:\s*=\s*(\"[^\"]*\"|'[^']*'|[^\s\"'=<>`]+))?",
    re.I | re.S,
)


def html_attributes(tag_text):
    """有効な HTML タグから属性名と値だけを取り出す。属性値の中の `href=` を属性と取り違えない。"""
    tag_name = re.match(r"</?[A-Za-z][A-Za-z0-9-]*", tag_text)
    if not tag_name:
        return {}
    attrs = {}
    pos = tag_name.end()
    while pos < len(tag_text):
        match = HTML_ATTR.match(tag_text, pos)
        if not match:
            pos += 1
            continue
        value = match.group(2)
        if value is None:
            value = ""
        elif len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        attrs[match.group(1).lower()] = value
        pos = match.end()
    return attrs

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
    raw_html_tag = None
    raw_html_container = 0
    raw_html_saw_blank = False
    html_block_container = None
    html_block_comment = False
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

        # script/pre/style/textarea の中身は HTML ブロックの生文字列で、Markdown の
        # フェンスではない。開始行だけは後段で構造を確かめ、閉じタグまでは構造を変えない。
        if raw_html_tag is not None:
            opening_after_blank = (
                raw_html_saw_blank
                and not blank
                and raw_html_container > 0
                and valid_fence_opening(parsed)
                and indent <= raw_html_container + 3
            )
            if opening_after_blank or (not blank and indent < raw_html_container):
                # リストの項目を出た所では HTML ブロックを続けない。リストの中でも
                # 空行の後のフェンスは、pre の例としてではなく Markdown のコード例として始まる。
                raw_html_tag = None
                raw_html_container = 0
                raw_html_saw_blank = False
            else:
                line_containers[line_no] = current_container()
                if blank:
                    raw_html_saw_blank = True
                if re.search(r"</" + raw_html_tag + r"\s*>", stripped, re.I):
                    raw_html_tag = None
                    raw_html_container = 0
                    raw_html_saw_blank = False
                can_lazy_continue = False
                continue

        if html_block_container is not None:
            if html_block_comment:
                line_containers[line_no] = current_container()
                if "-->" in stripped:
                    html_block_comment = False
                can_lazy_continue = False
                continue
            if blank:
                line_containers[line_no] = current_container()
                html_block_container = None
                can_lazy_continue = False
                continue
            if indent < html_block_container:
                html_block_container = None
                html_block_comment = False
            else:
                line_containers[line_no] = current_container()
                comment_start = stripped.find("<!--")
                if comment_start != -1 and stripped.find("-->", comment_start + 4) == -1:
                    html_block_comment = True
                can_lazy_continue = False
                continue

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
        raw_open = re.match(r"<(script|pre|style|textarea)(?=[\s/>])", stripped, re.I)
        html_open = HTML_BLOCK_START.match(stripped)
        block_comment = relative_indent <= 3 and stripped.startswith("<!--")
        blockquote = relative_indent <= 3 and stripped.startswith(">")
        structural = bool(
            relative_indent <= 3
            and (item or opening or heading or raw_open or html_open or blockquote or THEMATIC_BREAK.match(line) or block_comment)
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

        if raw_open and relative_indent <= 3:
            tag = raw_open.group(1).lower()
            if not re.search(r"</" + tag + r"\s*>", stripped, re.I):
                raw_html_tag = tag
                raw_html_container = parent
            can_lazy_continue = False
            continue

        if html_open and relative_indent <= 3:
            html_block_container = parent
            can_lazy_continue = False
            continue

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


def is_list_item_heading(line):
    """その行自体が箇条書き項目の先頭にある見出しなら True。"""
    item = LIST_ITEM.match(line)
    return bool(item and HEADING.match(list_item_content(line, item)))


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


def anchor_has_visible_content(text, start):
    """開始タグの後ろに、読者へ見える文字か画像があるか返す。"""
    # 閉じたコメントを外してから閉じタグを探す。コメント内の </a> は実際の閉じタグではない。
    # 閉じていない <!-- は inline HTML では表示される文字なので消さない。
    visible_part = re.sub(r"<!--.*?-->", "", text[start:], flags=re.S)
    close = re.search(r"</a\s*>", visible_part, re.I)
    blank = re.search(r"\n[ \t]*\n", visible_part)
    end = len(visible_part)
    if close:
        end = close.start()
    elif blank:
        end = blank.start()
    inner = visible_part[:end]
    without_tags = re.sub(r"</?[A-Za-z][^>]*>", "", inner)
    has_image = re.search(r"<img(?=[\s/>])", inner, re.I) is not None
    return bool(without_tags.strip() or has_image)


def strip_html_comments(text, pre_lines_out=None, html_block_lines_out=None):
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
    details_stack = []
    visible_summary_depth = 0
    summary_visibility_stack = []
    html_block_active = False
    html_block_container = 0
    pre_html_block = False
    pre_close_line = False
    pre_segments = []
    pre_start = None
    code_ticks = 0
    fence = None
    at_line_start = True
    line_blank = True
    end_of_text = len(text)
    line_starts = [0] + [pos + 1 for pos, ch in enumerate(text) if ch == "\n"]
    html_block_lines = set()

    def line_number(pos):
        return bisect.bisect_right(line_starts, pos) - 1

    def visible_html_content():
        return details_depth == 0 or visible_summary_depth > 0

    def emit_chunk(chunk):
        if not visible_html_content():
            out.append("".join(ch for ch in chunk if ch == "\n"))
        else:
            out.append(chunk)

    def top_level_heading_start(pos):
        line_start = text.rfind("\n", 0, pos) + 1
        leading = text[line_start:pos]
        return (
            line_container_starts.get(line_start, 0) == 0
            and not leading.strip()
            and visual_width(leading) <= 3
            and re.match(r"#{1,6}(?:[ \t]|$)", text[pos:]) is not None
        )

    while i < end_of_text:
        if at_line_start and not in_comment and code_ticks == 0 and html_block_active and i in code_line_starts:
            # 字下げや空行で HTML ブロックを出た後のフェンスは、生 HTML ではなく Markdown のコード。
            html_block_active = False
            if pre_html_block and pre_start is not None:
                pre_segments.append((pre_start, i))
            pre_html_block = False
            pre_close_line = False
            pre_start = None
        if at_line_start and not in_comment and code_ticks == 0 and not html_block_active and i in code_line_starts:
            line_end = text.find("\n", i)
            end = end_of_text if line_end == -1 else line_end + 1
            emit_chunk(text[i:end])
            i = end
            at_line_start = True
            continue
        if at_line_start and not in_comment and code_ticks == 0 and not html_block_active:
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
                if visible_html_content():
                    out.append(text[i:i + run])
                line_blank = False
                if run == code_ticks:
                    code_ticks = 0
                i += run
            else:
                if ch == "\n" or visible_html_content():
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
        if html_block_active and at_line_start:
            block_line_start = text.rfind("\n", 0, i) + 1
            block_line_end = text.find("\n", i)
            block_line_end = end_of_text if block_line_end == -1 else block_line_end
            blank_block_line = not text[block_line_start:block_line_end].strip()
            if line_container_starts.get(block_line_start, 0) < html_block_container and not blank_block_line:
                # リストの項目を出た所では HTML ブロックを続けない。次の項目のコード例を実タグと取り違えないため。
                # 空行はリストの continuation になりうるので終えず、字下げの無い次の非空行で終える。
                html_block_active = False
                if pre_html_block and pre_start is not None:
                    pre_segments.append((pre_start, i))
                pre_html_block = False
                pre_close_line = False
                pre_start = None
        if html_block_active and html_block_container > 0 and not details_depth and top_level_heading_start(i):
            html_block_active = False
        if not html_block_active and html_block_line_start(text, i):
            html_block_lines.add(line_number(i))
            html_block_active = True
            html_block_container = line_container_starts.get(text.rfind("\n", 0, i) + 1, 0)
            pre_html_block = re.match(r"<pre(?=[\s/>])", text[i:], re.I) is not None
            if pre_html_block:
                pre_start = i
            pre_close_line = False
            code_ticks = 0
        elif html_block_active and not pre_html_block and at_line_start:
            line_start = text.rfind("\n", 0, i) + 1
            leading = text[line_start:i]
            container = line_container_starts.get(line_start, 0)
            if (
                not leading.strip()
                and visual_width(leading) - container <= 3
                and re.match(r"<pre(?=[\s/>])", text[i:], re.I)
            ):
                # details などの HTML ブロックの内側でも、pre の中身は本文ではなく例として扱う。
                pre_html_block = True
                pre_start = i
                pre_close_line = False
        if pre_html_block and PRE_CLOSE_TAG.match(text, i):
            # pre は空行では終わらず、閉じタグを含む行の終わりで HTML ブロックが終わる。
            pre_close_line = True
        details_close = DETAILS_CLOSE_TAG.match(text, i)
        if details_close and backslashes % 2 == 0 and not angle_link_destination(text, i):
            if details_stack:
                hidden = details_stack.pop()
                if hidden:
                    details_depth = max(0, details_depth - 1)
            else:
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
                hidden = "open" not in html_attributes(tag_text)
                details_stack.append(hidden)
                if hidden:
                    details_depth += 1
            out.append("\n" * tag_text.count("\n"))
            i = details_open_end_pos
            at_line_start = False
            line_blank = False
            continue
        tag_end = html_tag_end(text, i)
        if tag_end is not None and backslashes % 2 == 0 and not angle_link_destination(text, i):
            tag_text = text[i:tag_end]
            if re.match(r"</summary(?=[\s/>])", tag_text, re.I):
                if summary_visibility_stack:
                    if summary_visibility_stack.pop():
                        visible_summary_depth = max(0, visible_summary_depth - 1)
            elif re.match(r"<summary(?=[\s/>])", tag_text, re.I) and not tag_text.rstrip().endswith("/>"):
                # summary だけは閉じた自分の details からは見える。ただし外側の details が
                # 閉じている時は、その中の入れ子 details の summary まで見えない。
                if details_stack:
                    hidden_outside = details_depth - (1 if details_stack[-1] else 0)
                else:
                    hidden_outside = details_depth
                summary_visible = hidden_outside == 0
                summary_visibility_stack.append(summary_visible)
                if summary_visible:
                    visible_summary_depth += 1
            if visible_html_content() and re.match(r"<br(?=[\s/>])", tag_text, re.I):
                out.append(" ")
            attrs = html_attributes(tag_text)
            href = re.match(r"<a(?=[\s/>])", tag_text, re.I) and attrs.get("href")
            if href and visible_html_content() and anchor_has_visible_content(text, tag_end):
                href_text = re.sub(r"[\r\n]+", " ", href)
                out.append(" " + HREF_VALUE_MARK + href_text + HREF_VALUE_MARK + " ")
            image = re.match(r"<img(?=[\s/>])", tag_text, re.I) and (attrs.get("src") or attrs.get("srcset"))
            if image and visible_html_content():
                # 画像そのものは読者に見える本文なので、空欄判定へだけ存在を伝える。
                # URL は関連Issueの参照へ混入させない。
                out.append(IMAGE_VALUE_MARK)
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
            if visible_html_content():
                out.append(text[i:i + run])
            line_blank = False
            i += run
            at_line_start = False
            continue

        if ch == "\n" or visible_html_content():
            out.append(ch)
        at_line_start = ch == "\n"
        if ch == "\n":
            if html_block_active:
                html_block_lines.add(line_number(i))
            if line_blank and not pre_html_block:
                html_block_active = False
            if pre_close_line:
                html_block_active = False
                pre_html_block = False
                pre_close_line = False
                if pre_start is not None:
                    pre_segments.append((pre_start, i))
                    pre_start = None
            line_blank = True
        elif not ch.isspace():
            line_blank = False
        i += 1
    if html_block_active and end_of_text:
        html_block_lines.add(line_number(end_of_text - 1))
    if html_block_lines_out is not None:
        html_block_lines_out.update(html_block_lines)
    if pre_html_block and pre_start is not None:
        pre_segments.append((pre_start, end_of_text))
    if pre_lines_out is not None:
        for start, end in pre_segments:
            first = bisect.bisect_right(line_starts, start) - 1
            last = bisect.bisect_right(line_starts, max(start, end - 1)) - 1
            pre_lines_out.update(range(first, last + 1))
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
WIDTH.update(str.maketrans("０１２３４５６７８９", "0123456789"))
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
    def merge(title, body_entries, direct_entries):
        direct = "\n".join(line for _, line in direct_entries)
        body_segments.setdefault(title, []).append(body_entries)
        direct_out.setdefault(title, []).append(direct)
        direct_lines_out.setdefault(title, []).append([line_no for line_no, _ in direct_entries])

    def close(level):
        while open_sections and open_sections[-1][1] >= level:
            title, _, buf, direct_buf, _ = open_sections.pop()
            merge(title, buf, direct_buf)

    def close_deeper(container):
        while open_sections and open_sections[-1][4] > container:
            title, _, buf, direct_buf, _ = open_sections.pop()
            merge(title, buf, direct_buf)

    def close_for_heading(level, container):
        close_deeper(container)
        while (
            open_sections
            and open_sections[-1][1] >= level
            and open_sections[-1][4] == container
        ):
            title, _, buf, direct_buf, _ = open_sections.pop()
            merge(title, buf, direct_buf)

    # HTMLコメントの中の見出しは表示されないので、欄の判定へ入れない。
    # 行番号を保ったまま外すので、フェンスと字下げコードの判定は除去前の本文で行う。
    # コメントを空白へ置き換えた後に読み直すと、空行でリストや字下げコードが
    # 本来より早く終わって見えるため。
    text = markdown_newlines(text)
    list_indented, line_containers, markdown_code_lines, line_section_containers = scan_list_fences(text)
    original_lines = markdown_lines(text)
    pre_content_lines = set()
    html_block_lines = set()
    text = strip_html_comments(text, pre_content_lines, html_block_lines)
    stripped_lines = markdown_lines(text)
    code_lines = set(markdown_code_lines) | pre_content_lines
    out = {}
    direct_out = {}
    direct_lines_out = {}
    aggregate_lines_out = {}
    body_segments = {}
    open_sections = []
    for line_no, line in enumerate(stripped_lines):
        original_line = original_lines[line_no]
        # ブロック構造はコメント除去前の行で決める。コメントを消した後の文字の
        # 連結で見出しを新設せず、見出しの中のコメントだけは表示名から外す。
        raw_match = (
            match_heading(original_line, line_containers.get(line_no, 0))
            if line_no not in code_lines and line_no not in html_block_lines and line.strip()
            else None
        )
        if raw_match:
            stripped_match = match_heading(line, line_containers.get(line_no, 0))
            if not stripped_match:
                raw_match = None
        if raw_match:
            title = stripped_match.group(2).replace(IMAGE_VALUE_MARK, "").strip()
            level = len(raw_match.group(1))
            container = heading_container(original_line, line_section_containers.get(line_no, line_containers.get(line_no, 0)))
            if is_list_item_heading(original_line):
                # 箇条書きの項目は、見出しレベルが深くても前の項目の小見出しではない。
                # 兄弟項目へ移った時に前の必須欄へ本文を入れ続けないよう、同じ項目幅で開いた欄を先に閉じる。
                while open_sections and open_sections[-1][4] == container:
                    old_title, _, buf, direct_buf, _ = open_sections.pop()
                    merge(old_title, buf, direct_buf)
            close_for_heading(level, container)
            open_sections.append((title, level, [], [], container))
        else:
            if line.strip():
                close_deeper(line_section_containers.get(line_no, line_containers.get(line_no, 0)))
            for _, _, buf, _, _ in open_sections:
                buf.append((line_no, line))
            if open_sections:
                open_sections[-1][3].append((line_no, line))
    close(0)
    for title, segments in body_segments.items():
        entries = []
        for segment in segments:
            if entries:
                # 同名欄の境界では段落を途切れさせ、後の欄の字下げコードを前の段落の続きにしない。
                entries.append((None, ""))
            entries.extend(segment)
        while entries and entries[0][1] == "":
            entries.pop(0)
        while entries and entries[-1][1] == "":
            entries.pop()
        out[title] = "\n".join(line for _, line in entries)
        aggregate_lines_out[title] = [line_no for line_no, _ in entries]
    return out, direct_out, direct_lines_out, code_lines, aggregate_lines_out


def sections(text):
    """見出しごとに本文を分ける。返り値は {見出しの文字: 中身}。"""
    return section_maps(text)[0]


HEADING_NUMBER_PREFIX = re.compile(r"^(?:[①-⑳]\s*|\d{1,2}(?:[、,，)）]\s*|\.(?=\s|$)\s*|\s+)|\s+)")


def normalize_title_text(title):
    """照合用に、空白と全角半角の括弧・記号をそろえる。番号は残す。"""
    return (title or "").strip().translate(WIDTH).lower()


def has_heading_number_prefix(title):
    """見出しの先頭が順番を示す番号か。"""
    return HEADING_NUMBER_PREFIX.match(normalize_title_text(title)) is not None


def starts_numeric_name(title):
    """欄名が、意味を持つ数字で始まるか。"""
    return re.match(r"^[0-9①-⑳]", normalize_title_text(title)) is not None


def normalize_title(title, strip_number=True):
    """照合用に、空白と全角半角の括弧・記号をそろえる。"""
    t = normalize_title_text(title)
    if strip_number:
        # 見出しの先頭の番号は順番を示す印なので、装飾の番号としても照合できるようにする。
        # 丸数字は空白がなくても番号と分かる。算用数字は小数点や年号と取り違えないよう、
        # 区切りか空白が続く時だけ外す。
        t = HEADING_NUMBER_PREFIX.sub("", t, count=1)
    t = re.sub(r"\s+", " ", t)
    t = re.sub(r"\s*\(\s*", "(", t)
    t = re.sub(r"\s*\)\s*", ")", t)
    return t


ORDINAL_BEFORE_NUMERIC_NAME = re.compile(r"(?:\d{1,2}|[①-⑳])\s*[、,，)）.]?\s*$")


def contains_numeric_section_name(title, name):
    """数字入りの欄名が、別の数字や順番の番号の一部でなく現れるか。"""
    pos = title.find(name)
    while pos >= 0:
        if not ORDINAL_BEFORE_NUMERIC_NAME.search(title[:pos]):
            return True
        pos = title.find(name, pos + 1)
    return False


def title_keys_for_name(title, raw_name):
    """欄名ごとの規則で、見出しの照合候補を返す。"""
    keys = [normalize_title(title, strip_number=False)]
    if not starts_numeric_name(raw_name):
        stripped = normalize_title(title)
        if stripped not in keys:
            keys.append(stripped)
    return keys


def heading_matches(title, names):
    """見出しに、欄の名前または別名が合えば True。

    文字列の別名は従来どおり部分一致。設定で {"text": "変更", "match": "exact"}
    または "prefix" を渡した別名だけ、完全一致か前方一致で見る。
    """
    for name in names:
        if isinstance(name, dict):
            raw_name = name.get("text", "")
            mode = name.get("match")
        else:
            raw_name = name
            mode = "contains"
        n = normalize_title(raw_name, strip_number=False)
        if not n:
            continue
        # 設定名に数字が入っている時は、その数字が欄を区別する意味を持つ。
        # 一方で `1)変更` のような順番の印は、設定名に数字がない時だけ外して照合する。
        titles = title_keys_for_name(title, raw_name)
        for t in titles:
            if not t:
                continue
            if mode == "exact" and t == n:
                return True
            if mode == "prefix" and t.startswith(n):
                return True
            if mode == "contains":
                # 数字で始まる欄名をそのまま部分一致で拾うと、`12 系` が `2 系` に見える。
                # 数字は欄の区別なので、直前が別の数字や順番の番号で終わる時だけ外す。
                if starts_numeric_name(raw_name):
                    if contains_numeric_section_name(t, n):
                        return True
                elif n in t:
                    return True
    return False


def is_empty(body, original_code_lines=None, body_line_numbers=None):
    # 表示されない HTML コメントは、欄へ分ける前の本文全体ですでに外してある。
    # ここで抜き出した本文へもう一度 strip_html_comments を掛けると、リストの
    # 入れ子や字下げの文脈が失われ、字下げコードとして表示される例まで消える。
    # チェックボックスの印（[ ]・[x]）は中身の有無に関係ないので外す。
    rest = []
    _, _, local_code_lines, _ = scan_list_fences(body)
    lines = markdown_lines(body)
    for line_no, ln in enumerate(lines):
        stripped = ln.strip()
        if body_line_numbers is None:
            in_code = line_no in local_code_lines
        else:
            original_line_no = body_line_numbers[line_no] if line_no < len(body_line_numbers) else None
            in_code = original_line_no in (original_code_lines or ()) if original_line_no is not None else False
        if in_code and stripped:
            # 字下げコードの出力例は表示される本文なので、中身が N/A や [x] だけでも空欄にしない。
            return False
        line = re.sub(HREF_VALUE_MARK + r"[^" + HREF_VALUE_MARK + r"]*" + HREF_VALUE_MARK, "", ln)
        line = re.sub(r"^\[\s*[xX]?\]\s*", "", line.strip().lstrip("-*• ")).strip()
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
    found, direct_found, direct_line_numbers, code_lines, aggregate_line_numbers = section_maps(text)
    problems = []
    for label, names, optional in section_plan(kind, cfg):
        matching_titles = [t for t in found if heading_matches(t, names)]
        exact_titles = []
        for t in matching_titles:
            for n in names:
                raw_name = n.get("text", "") if isinstance(n, dict) else n
                exact_name = normalize_title(raw_name, strip_number=False)
                if exact_name and exact_name in title_keys_for_name(t, raw_name):
                    exact_titles.append(t)
                    break
        exact_pairs = [(t, found[t]) for t in exact_titles]
        exact_title_set = set(exact_titles)
        other_pairs = [(t, found[t]) for t in matching_titles if t not in exact_title_set]
        # 完全一致の空欄だけでは部分一致の記入済み欄を隠さない。完全一致に中身が
        # ある時だけ、その欄を優先して部分一致の欄を見ない。
        def pair_is_empty(pair):
            title, pair_body = pair
            return is_empty(pair_body, code_lines, aggregate_line_numbers.get(title))

        if any(not pair_is_empty(pair) for pair in exact_pairs):
            candidate_pairs = exact_pairs
        else:
            candidate_pairs = exact_pairs + other_pairs
        candidate_titles = [title for title, _ in candidate_pairs]
        candidate = next(
            (pair for pair in candidate_pairs if not pair_is_empty(pair)),
            candidate_pairs[0] if candidate_pairs else None,
        )
        body = candidate[1] if candidate else None
        body_is_empty = pair_is_empty(candidate) if candidate else False
        if body is None:
            if optional:
                continue
            problems.append(f"見出し「{label}」がありません")
        elif kind == "pr" and label == "関連Issue":
            strict = bool(((cfg or {}).get("pr") or {}).get("require_issue_link_keyword"))
            reference_title_set = set(candidate_titles)
            reference_entries = []
            for title in candidate_titles:
                for direct_body, line_numbers in zip(direct_found.get(title, []), direct_line_numbers.get(title, [])):
                    reference_entries.append((direct_body, line_numbers))
            candidate_line_sets = {
                title: {line_no for line_no in aggregate_line_numbers.get(title, []) if line_no is not None}
                for title in candidate_titles
            }
            for title in matching_titles:
                if title in reference_title_set:
                    continue
                for direct_body, line_numbers in zip(direct_found.get(title, []), direct_line_numbers.get(title, [])):
                    direct_lines = set()
                    # 行番号はコメント除去後の行へ付いている。末尾の空行は親の集約本文から落ちるため、
                    # 所属の比較では空ではない行だけを使う。
                    for line, line_no in zip(direct_body.split("\n"), line_numbers):
                        if line_no is not None and line.strip():
                            direct_lines.add(line_no)
                    # 同名の小見出しが別欄にもある時は、欄ごとに所属を見る。別欄の行を
                    # まとめてしまうと、親欄の中にある正しい参照まで外れ扱いになる。
                    if direct_lines and any(direct_lines <= lines for lines in candidate_line_sets.values()):
                        reference_entries.append((direct_body, line_numbers))
            ref_bodies = []
            for direct_body, line_numbers in reference_entries:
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
            if body_is_empty and not has_ref:
                problems.append(f"「{label}」が未記入です")
            elif not body_is_empty and not has_ref:
                problems.append("「関連Issue」に #番号 か issue の URL がありません")
        elif body_is_empty:
            problems.append(f"「{label}」が未記入です")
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
