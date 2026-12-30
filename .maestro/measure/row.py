"""logcat（-v epoch）と `am start -W` の出力から、1 回分の行を作る。

時間は ActivityTaskManager が起動の要求を受けた行（START）を 0 とする。版によって
アプリ内の目印の起点が違わないように、端末のログの時刻どうしを引く。
"""
import json
import re
import sys

am_path, log_path = sys.argv[1:3]
am = dict(
    line.split(': ', 1) for line in open(am_path, encoding='utf-8').read().splitlines() if ': ' in line
)

start = None
events = []
for line in open(log_path, encoding='utf-8', errors='replace'):
    m = re.match(r'\s*(\d+\.\d+)\s', line)
    if not m:
        continue
    at = float(m.group(1))
    if start is None and 'START u0' in line and 'app.r2gallery.verify/' in line:
        start = at
    p = re.search(r'r2g\.perf (\{.*\})', line)
    if p:
        ev = json.loads(p.group(1))
        if ev['ev'] != 'frames':
            events.append((at, ev))


def since(at):
    return round((at - start) * 1000) if start is not None else None


def first(name):
    for at, ev in events:
        if ev['ev'] == name and start is not None and at >= start:
            return str(since(at))
    return '-'


trail = []
for at, ev in events:
    extra = ','.join(f'{k}={v}' for k, v in ev.items() if k not in ('t', 'ev'))
    trail.append(f"{ev['ev']}@{since(at)}" + (f'({extra})' if extra else ''))

print('\t'.join([
    am.get('LaunchState', '-'),
    am.get('TotalTime', '-'),
    first('ui.ready'),
    first('grid.painted'),
    ' '.join(trail) or '-',
]))
