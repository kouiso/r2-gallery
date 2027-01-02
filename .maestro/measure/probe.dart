// 計測専用。配る版には入れず、patch.sh が前後の両方の版へ同じ物を差し込む
// （版ごとに目印の出る所が違うと比べられないため）。
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../ui/home_shell.dart';
import 'perf_log.dart';

/// 下タブの画面が組み上がった時に `ui.ready`、一覧の最初のサムネに絵が載った時に
/// `grid.painted` を 1 回ずつ出す。描画のたびに木を調べ、両方出したら止める。
void measureProbe() {
  var ready = false;
  var painted = false;

  void visit(Element e, bool inSliver) {
    if (painted) return;
    final w = e.widget;
    if (!ready && w is HomeShell) {
      ready = true;
      PerfLog.mark('ui.ready');
    }
    final sliver = inSliver || (e is RenderObjectElement && e.renderObject is RenderSliver);
    if (sliver && w is RawImage && w.image != null) {
      painted = true;
      PerfLog.mark('grid.painted');
      return;
    }
    e.visitChildren((c) => visit(c, sliver));
  }

  void check(Duration _) {
    WidgetsBinding.instance.rootElement?.visitChildren((c) => visit(c, false));
    if (!painted) WidgetsBinding.instance.addPostFrameCallback(check);
  }

  WidgetsBinding.instance.addPostFrameCallback(check);
}
