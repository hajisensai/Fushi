/// 把一段有起止时刻的学习切成 `study_segments` 的行（段不跨本地整点）。文件导入与手动补记
/// 共用；计时器自己在整点换段，不经这里。
library;

/// 一段落在单个本地整点小时之内的阅读片。
class StudySpanPiece {
  const StudySpanPiece({
    required this.startAt,
    required this.endAt,
    required this.durationMs,
    required this.chars,
  });

  final int startAt;
  final int endAt;
  final int durationMs;
  final int chars;
}

/// 把 `[startAt, endAt)` 这段阅读按**本地整点**切片（`study_segments` 的不变式：
/// 段不跨小时，`hour` 列才精确）。时长按每片墙钟重叠比例分摊、字数按时长比例分摊
/// （时长为 0 时按墙钟），都用累计取整，末片自然吃掉余数、总和精确不漂。
///
/// 调用方保证 `endAt - startAt >= durationMs`，于是每片 `durationMs` 恒不超过
/// 该片墙钟跨度（累计 floor：`floor(D·c_i/S) - floor(D·c_{i-1}/S) <= ceil(D·s_i/S)
/// <= s_i`）。零跨度（纯字数）返回一片零宽段。
List<StudySpanPiece> splitStudySpanByLocalHour({
  required int startAt,
  required int endAt,
  required int durationMs,
  required int chars,
}) {
  assert(endAt - startAt >= durationMs);
  final int span = endAt - startAt;
  if (span <= 0) {
    return <StudySpanPiece>[
      StudySpanPiece(
        startAt: startAt,
        endAt: startAt,
        durationMs: 0,
        chars: chars,
      ),
    ];
  }
  final List<(int, int)> windows = <(int, int)>[];
  int cursor = startAt;
  while (cursor < endAt) {
    final DateTime local = DateTime.fromMillisecondsSinceEpoch(cursor);
    final int nextHour = DateTime(
      local.year,
      local.month,
      local.day,
      local.hour + 1,
    ).millisecondsSinceEpoch;
    final int pieceEnd = nextHour < endAt ? nextHour : endAt;
    windows.add((cursor, pieceEnd));
    cursor = pieceEnd;
  }

  final List<int> durations = _distribute(
    total: durationMs,
    weights: <int>[for (final (int a, int b) in windows) b - a],
  );
  final List<int> charShares = _distribute(
    total: chars,
    weights: durationMs > 0
        ? durations
        : <int>[for (final (int a, int b) in windows) b - a],
  );
  return <StudySpanPiece>[
    for (int i = 0; i < windows.length; i++)
      StudySpanPiece(
        startAt: windows[i].$1,
        endAt: windows[i].$2,
        durationMs: durations[i],
        chars: charShares[i],
      ),
  ];
}

/// 累计 floor 分摊：第 i 份 = floor(total·W_i/W) − floor(total·W_{i−1}/W)，
/// 总和恰为 [total]。权重全 0 时整份给最后一片。
List<int> _distribute({required int total, required List<int> weights}) {
  final int weightSum = weights.fold(0, (int a, int b) => a + b);
  if (weightSum <= 0) {
    return <int>[
      for (int i = 0; i < weights.length; i++)
        i == weights.length - 1 ? total : 0,
    ];
  }
  final List<int> shares = <int>[];
  int cumulativeWeight = 0;
  int previous = 0;
  for (final int w in weights) {
    cumulativeWeight += w;
    final int upTo = (total * cumulativeWeight) ~/ weightSum;
    shares.add(upTo - previous);
    previous = upTo;
  }
  return shares;
}
