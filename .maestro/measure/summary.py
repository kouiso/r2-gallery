"""measure.sh の行を、版と場面ごとの中央値・最大にまとめる。

`main->grid.painted` は Dart の main から絵が載るまで。プロセスとエンジンの起動は
アプリのコードで変えられないので、それを除いた差も見る。

備考が ok でない回（プロセスが入れ替わった・止められなかった・一覧が出なかった）は、
その場面を測れていないので数値に入れず、外した件数を excluded の列に出す。
"""
import collections
import re
import statistics
import sys

groups = collections.defaultdict(lambda: collections.defaultdict(list))
excluded = collections.Counter()
for path in sys.argv[1:]:
    for line in open(path, encoding='utf-8'):
        cols = line.rstrip('\n').split('\t')
        version, scene = cols[0], cols[1]
        valid = cols[-1] == 'ok'
        if not valid:
            excluded[(scene, version)] += 1
        main = re.search(r'\bmain@(\d+)', cols[7])
        from_main = str(int(cols[6]) - int(main[1])) if main and cols[6].isdigit() else '-'
        for name, value in zip(
            ('TotalTime', 'ui.ready', 'grid.painted', 'main->grid.painted'), [*cols[4:7], from_main]
        ):
            # TotalTime の行は値が無くても作る。1 回も測れなかった場面が表から消えないように
            if value.isdigit() or name == 'TotalTime':
                values = groups[(scene, name)][version]
                if valid and value.isdigit():
                    values.append(int(value))

print('scene\tmetric\tversion\tn\tmedian_ms\tmax_ms\tall_ms\texcluded')
for (scene, name), versions in sorted(groups.items()):
    for version, values in sorted(versions.items(), reverse=True):
        print('\t'.join(map(str, [
            scene, name, version, len(values),
            round(statistics.median(values)) if values else '-',
            max(values, default='-'),
            ' '.join(map(str, values)) or '-',
            excluded[(scene, version)],
        ])))
