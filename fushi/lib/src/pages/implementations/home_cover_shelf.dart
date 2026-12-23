/// 首页封面架的排版：竖封面（书、海报）与 16:9 剧照（每集截图）混排，同一行等高，
/// 每行撑满整宽。横竖按图片真实宽高比定，与「继续」区同一个探测（[CoverAspectProbe]）。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/video/cover_ui/cover_aspect_probe.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 横版剧照的槽比例。
const double kHomeStillAspect = 16 / 9;

/// 探测 [image] 的横竖后建子树；null（书、游戏）或还没解码时按竖版。
class HomeCoverOrientation extends StatelessWidget {
  const HomeCoverOrientation({
    required this.image,
    required this.builder,
    super.key,
  });

  final ImageProvider? image;
  final Widget Function(BuildContext context, bool landscape) builder;

  @override
  Widget build(BuildContext context) => switch (image) {
    null => builder(context, false),
    final ImageProvider probe => _Probe(image: probe, builder: builder),
  };
}

class _Probe extends StatefulWidget {
  const _Probe({required this.image, required this.builder});

  final ImageProvider image;
  final Widget Function(BuildContext context, bool landscape) builder;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe>
    with StateResourceScope<_Probe>, CoverAspectProbe<_Probe> {
  @override
  ImageProvider probedImageOf(_Probe widget) => widget.image;

  @override
  bool needsBackdropSeed(double aspect) => false;

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, !coverFailed && (coverAspect ?? 0) > 1);
}

/// 一次探测一组封面，全部横竖一起交给 [builder]（排一整行要先知道每张多宽）。
class HomeCoverOrientations extends StatelessWidget {
  const HomeCoverOrientations({
    required this.images,
    required this.builder,
    super.key,
  });

  final List<ImageProvider?> images;
  final Widget Function(BuildContext context, List<bool> landscape) builder;

  @override
  Widget build(BuildContext context) => _collect(context, const <bool>[]);

  Widget _collect(BuildContext context, List<bool> known) {
    if (known.length == images.length) return builder(context, known);
    return HomeCoverOrientation(
      image: images[known.length],
      builder: (BuildContext context, bool landscape) =>
          _collect(context, <bool>[...known, landscape]),
    );
  }
}

/// 一行封面：从第 [start] 张起共 [count] 张，封面高 [coverHeight]，每张宽 =
/// 高 × 宽高比 × [stretch]。
@immutable
class HomeShelfRow {
  const HomeShelfRow(
    this.start,
    this.count,
    this.coverHeight, {
    this.stretch = 1,
  });

  final int start;
  final int count;
  final double coverHeight;

  /// 差一点点就撑满整行时每张略微加宽（图片按 cover 裁），不为此多塞一张压矮整行。
  final double stretch;
}

/// 把 [aspects]（宽 / 高）按顺序排成最多 [maxRows] 行：每行封面高不超过
/// [maxCoverHeight]，整行等高、恰好撑满 [width]。多收一张要缩到
/// [minScale] 以下时不收它（行尾留白，不把封面压得太小）；最后一行不足一行时按
/// 原高靠起始侧。只差 [maxStretch] 以内就撑满时保持原高、每张加宽一点。
List<HomeShelfRow> packHomeShelf(
  List<double> aspects, {
  required double width,
  required double maxCoverHeight,
  required int maxRows,
  double gap = 16,
  double minScale = 0.72,
  double maxStretch = 1.18,
}) {
  final List<HomeShelfRow> rows = <HomeShelfRow>[];
  int start = 0;
  while (start < aspects.length && rows.length < maxRows) {
    double sum = 0;
    double height = maxCoverHeight;
    double stretch = 1;
    int count = 0;
    for (int i = start; i < aspects.length; i++) {
      final double nextSum = sum + aspects[i];
      final double fitted = (width - gap * count) / nextSum;
      if (count > 0 && fitted < maxCoverHeight * minScale) break;
      sum = nextSum;
      count++;
      height = math.min(maxCoverHeight, fitted);
      if (fitted <= maxCoverHeight) break;
      if (fitted <= maxCoverHeight * maxStretch) {
        stretch = fitted / maxCoverHeight;
        break;
      }
    }
    rows.add(HomeShelfRow(start, count, height, stretch: stretch));
    start += count;
  }
  return rows;
}

/// 行数从 [maxRows] 往下试：先保列出的条目最多，条数一样时取封面总面积最大的——条目
/// 少时用大封面排一两行，不在下面留一大片空，也不为了放大而少列。
List<HomeShelfRow> packHomeShelfToFill(
  List<double> aspects, {
  required double width,
  required double Function(int rows) coverHeightFor,
  required int maxRows,
  double gap = 16,
}) {
  List<HomeShelfRow> best = const <HomeShelfRow>[];
  int bestCount = 0;
  double bestArea = 0;
  void tryPack(int rows, double coverHeight) {
    final List<HomeShelfRow> packed = packHomeShelf(
      aspects,
      width: width,
      maxCoverHeight: coverHeight,
      maxRows: rows,
      gap: gap,
    );
    int count = 0;
    double area = 0;
    for (final HomeShelfRow row in packed) {
      count += row.count;
      for (int i = row.start; i < row.start + row.count; i++) {
        area += row.coverHeight * row.coverHeight * aspects[i] * row.stretch;
      }
    }
    if (count > bestCount || (count == bestCount && area > bestArea)) {
      best = packed;
      bestCount = count;
      bestArea = area;
    }
  }

  tryPack(maxRows, coverHeightFor(maxRows));
  for (int rows = maxRows - 1; rows >= 1; rows--) {
    // 行数少一行时封面可以在两档之间取值：正好让全部条目撑满宽度的那个高度最大。
    final double floor = coverHeightFor(rows + 1);
    for (double h = coverHeightFor(rows); h > floor; h *= 0.95) {
      tryPack(rows, h);
    }
  }
  return best;
}
