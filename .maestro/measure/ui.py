"""`maestro hierarchy` の JSON を読み、画面の文字を調べる。

使い方: ui.py names | texts | has <正規表現> | center <正規表現>
"""
import json
import re
import sys

ITEM = re.compile(r'(seed-[\w-]+\.(?:jpg|mp4|heic)|b-\d+\.jpg)')


def walk(node):
    yield node.get('attributes', {})
    for child in node.get('children', []):
        yield from walk(child)


def labels(attrs):
    return [attrs[k] for k in ('text', 'accessibilityText', 'hintText') if attrs.get(k)]


raw = sys.stdin.read()
begin = raw.find('{')
nodes = list(walk(json.loads(raw[begin:]))) if begin >= 0 else []
mode = sys.argv[1]
if mode == 'names':
    found = {m.group(1) for a in nodes for t in labels(a) if (m := ITEM.match(t))}
    print(' '.join(sorted(found)))
elif mode == 'texts':
    print(' | '.join(t.replace('\n', ' ') for a in nodes for t in labels(a)))
elif mode in ('has', 'center'):
    pattern = re.compile(sys.argv[2], re.S)
    for a in nodes:
        if any(pattern.fullmatch(t) for t in labels(a)):
            if mode == 'center':
                x1, y1, x2, y2 = map(int, re.findall(r'-?\d+', a['bounds']))
                print((x1 + x2) // 2, (y1 + y2) // 2)
            sys.exit(0)
    sys.exit(1)
else:
    sys.exit(f'unknown mode: {mode}')
