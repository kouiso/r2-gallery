"""maestro hierarchy の JSON から、正規表現に合う1件の中心座標と checked を出す。
使い方: maestro hierarchy | python3 ui.py <正規表現> [何番目]。無ければ終了コード 1。"""
import json
import re
import sys

pattern = re.compile(sys.argv[1], re.S)
index = int(sys.argv[2]) if len(sys.argv) > 2 else 0
raw = sys.stdin.read()
found = []


def walk(node):
    a = node.get("attributes", {})
    if any(pattern.fullmatch(a.get(k, "")) for k in ("text", "accessibilityText", "hintText", "resource-id")):
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", a.get("bounds", ""))
        if m:
            x1, y1, x2, y2 = map(int, m.groups())
            found.append(((x1 + x2) // 2, (y1 + y2) // 2, a.get("checked", "false")))
    for c in node.get("children", []):
        walk(c)


start = raw.find("{")
if start >= 0:
    walk(json.loads(raw[start:]))
if len(found) <= index:
    sys.exit(1)
print(*found[index])
