"""measure.sh の行を、版と場面ごとの中央値・最大にまとめる。"""
import collections
import statistics
import sys

groups = collections.defaultdict(lambda: collections.defaultdict(list))
for path in sys.argv[1:]:
    for line in open(path, encoding='utf-8'):
        cols = line.rstrip('\n').split('\t')
        version, scene = cols[0], cols[1]
        for name, value in zip(('TotalTime', 'ui.ready', 'grid.painted'), cols[4:7]):
            if value.isdigit():
                groups[(scene, name)][version].append(int(value))

print('scene\tmetric\tversion\tn\tmedian_ms\tmax_ms\tall_ms')
for (scene, name), versions in sorted(groups.items()):
    for version, values in sorted(versions.items(), reverse=True):
        print('\t'.join(map(str, [
            scene, name, version, len(values), round(statistics.median(values)), max(values),
            ' '.join(map(str, values)),
        ])))
