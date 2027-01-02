"""measure.sh の行をまとめる。

引数のファイルから、版と場面ごとの中央値・最大を出す。`--pairs` を付けると、同じ回の
変更前と今の版の差（今の版 − 変更前）の中央値と、今の版が早かった回数を出す。
実行機の速さは時間と共に変わるので、版どうしの比較はこの差で行う。

`main->grid.painted` は Dart の main から絵が載るまで。プロセスとエンジンの起動は
アプリのコードで変えられないので、それを除いた差も見る。

備考が ok でない回（プロセスが入れ替わった・止められなかった・一覧が出なかった）は、
その場面を測れていないので数値に入れず、外した件数を excluded の列に出す。
"""
import collections
import re
import statistics
import sys

METRICS = ('TotalTime', 'ui.ready', 'grid.painted', 'main->grid.painted')


def read(paths):
    """(版, 場面, (ファイル, 回), 有効か, {指標: 値}) を 1 行ずつ返す。"""
    for path in paths:
        for line in open(path, encoding='utf-8'):
            cols = line.rstrip('\n').split('\t')
            main = re.search(r'\bmain@(\d+)', cols[7])
            from_main = str(int(cols[6]) - int(main[1])) if main and cols[6].isdigit() else '-'
            values = dict(zip(METRICS, [*cols[4:7], from_main]))
            # 回の番号は測定ごとに 1 から振るので、ファイルも含めて 1 つの回とする
            yield cols[0], cols[1], (path, cols[2]), cols[-1] == 'ok', values


def summary(rows):
    groups = collections.defaultdict(lambda: collections.defaultdict(list))
    excluded = collections.Counter()
    for version, scene, _, valid, values in rows:
        if not valid:
            excluded[(scene, version)] += 1
        for name, value in values.items():
            # TotalTime の行は値が無くても作る。1 回も測れなかった場面が表から消えないように
            if value.isdigit() or name == 'TotalTime':
                found = groups[(scene, name)][version]
                if valid and value.isdigit():
                    found.append(int(value))

    print('scene\tmetric\tversion\tn\tmedian_ms\tmax_ms\tall_ms\texcluded')
    for (scene, name), versions in sorted(groups.items()):
        for version, found in sorted(versions.items(), reverse=True):
            print('\t'.join(map(str, [
                scene, name, version, len(found),
                round(statistics.median(found)) if found else '-',
                max(found, default='-'),
                ' '.join(map(str, found)) or '-',
                excluded[(scene, version)],
            ])))


def pairs(rows):
    by_round = collections.defaultdict(dict)
    for version, scene, run, valid, values in rows:
        if valid:
            for name, value in values.items():
                if value.isdigit():
                    by_round[(scene, name, run)][version] = int(value)
    diffs = collections.defaultdict(list)
    for (scene, name, _), found in by_round.items():
        if 'before' in found and 'after' in found:
            diffs[(scene, name)].append(found['after'] - found['before'])

    print('scene\tmetric\tpairs\tmedian_after_minus_before_ms\tafter_faster')
    for (scene, name), found in sorted(diffs.items()):
        print('\t'.join(map(str, [
            scene, name, len(found), round(statistics.median(found)), sum(d < 0 for d in found),
        ])))


args = sys.argv[1:]
if args[:1] == ['--pairs']:
    pairs(read(args[1:]))
else:
    summary(read(args))
