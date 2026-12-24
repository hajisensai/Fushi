// UI 性能结果的对比与判定（纯函数，`tool/ui_perf.dart` 用；单测
// test/tools/ui_perf_compare_test.dart）。

import 'dart:math' as math;

/// 一次启动量到的结果：场景 → 指标 → 值。
typedef UiPerfLaunch = Map<String, Map<String, double>>;

/// 单侧至少几次启动才下判定；不够时一律 [UiPerfVerdict.noise]。
const int kUiPerfMinLaunches = 3;

/// 中位数至少变化这个比例才算数。
const double kUiPerfRelativeFloor = 0.15;

/// 参与判定的指标 → 中位数至少变化多少才算数（毫秒或帧数）。全部是越小越好。
/// 不在表里的指标不判：操作期间出帧多（`frames`）不是坏事；`rasterTotal` 随出帧数走，
/// UI 线程变慢、少出了帧，它反而变小。
const Map<String, double> kUiPerfAbsoluteFloor = <String, double>{
  'homeMs': 150,
  'settleMs': 50,
  'jankFrames': 2,
  'buildP90': 1,
  'buildMax': 4,
  'buildTotal': 10,
  'rasterP90': 1,
  'rasterMax': 4,
  'stallMax': 20,
  'peakMb': 100,
  'decodeP90': 10,
  'imagesMs': 80,
};

/// 按帧取的分位数。两侧出帧数差得多时不可比：少出一批空帧，分位数就被抬高，活一点没多
/// （总量看 `buildTotal`，最坏一帧看 `*Max` / `jankFrames`）。
const Set<String> _framePercentiles = <String>{'buildP90', 'rasterP90'};

/// 静止场景里 `frames` 也参与判定：没有操作却在出帧就是白耗电。
const double kUiPerfIdleFramesFloor = 5;

enum UiPerfVerdict { better, worse, noise }

class UiPerfDelta {
  const UiPerfDelta({
    required this.scenario,
    required this.metric,
    required this.base,
    required this.head,
    required this.verdict,
  });

  final String scenario;
  final String metric;

  /// 各次启动的中位数。
  final double base;
  final double head;
  final UiPerfVerdict verdict;
}

class UiPerfComparison {
  const UiPerfComparison({required this.deltas, required this.missing});

  final List<UiPerfDelta> deltas;

  /// 基线有、现在量不到的场景：不能当成「没变差」。
  final List<String> missing;

  List<UiPerfDelta> of(UiPerfVerdict verdict) => <UiPerfDelta>[
    for (final UiPerfDelta d in deltas)
      if (d.verdict == verdict) d,
  ];

  bool get hasRegression =>
      missing.isNotEmpty || of(UiPerfVerdict.worse).isNotEmpty;
}

double uiPerfMedian(List<double> values) {
  final List<double> v = <double>[...values]..sort();
  final int mid = v.length ~/ 2;
  return v.length.isOdd ? v[mid] : (v[mid - 1] + v[mid]) / 2;
}

double? _absoluteFloor(String scenario, String metric) =>
    metric == 'frames' && scenario.startsWith('idle/')
    ? kUiPerfIdleFramesFloor
    : kUiPerfAbsoluteFloor[metric];

/// 判定一个指标。四个条件同时成立才算变化：两侧样本完全不重叠（最差的一次也比对面
/// 最好的一次好）、中位数差超过绝对下限、超过相对下限、超过任一侧自己的波动范围。
/// 一次要判几百项，只看「不重叠」总有几项碰巧分开。
UiPerfVerdict uiPerfVerdict(
  List<double> base,
  List<double> head, {
  required double absoluteFloor,
}) {
  if (base.length < kUiPerfMinLaunches || head.length < kUiPerfMinLaunches) {
    return UiPerfVerdict.noise;
  }
  final double b = uiPerfMedian(base);
  final double h = uiPerfMedian(head);
  final double change = (h - b).abs();
  if (change < absoluteFloor || change < b * kUiPerfRelativeFloor) {
    return UiPerfVerdict.noise;
  }
  double min(List<double> v) => v.reduce((double x, double y) => x < y ? x : y);
  double max(List<double> v) => v.reduce((double x, double y) => x > y ? x : y);
  if (change <= math.max(max(base) - min(base), max(head) - min(head))) {
    return UiPerfVerdict.noise;
  }
  if (min(head) > max(base)) return UiPerfVerdict.worse;
  if (max(head) < min(base)) return UiPerfVerdict.better;
  return UiPerfVerdict.noise;
}

UiPerfComparison compareUiPerf(
  List<UiPerfLaunch> base,
  List<UiPerfLaunch> head,
) {
  final List<UiPerfDelta> deltas = <UiPerfDelta>[];
  final List<String> missing = <String>[];
  for (final String scenario in _scenarios(base)) {
    final List<Map<String, double>> b = _of(base, scenario);
    final List<Map<String, double>> h = _of(head, scenario);
    // 任一次启动缺这个场景都算缺：只比量到的那几次会掩盖间歇性失败。
    if (h.length < head.length) {
      missing.add(scenario);
      continue;
    }
    double frames(List<Map<String, double>> side) =>
        uiPerfMedian(<double>[for (final s in side) s['frames'] ?? 0]);
    final bool sameFrames =
        (frames(h) - frames(b)).abs() <= frames(b) * kUiPerfRelativeFloor;
    for (final String metric in b.first.keys) {
      if (!sameFrames && _framePercentiles.contains(metric)) continue;
      final double? floor = _absoluteFloor(scenario, metric);
      if (floor == null) continue;
      final List<double> bv = <double>[for (final s in b) ?s[metric]];
      final List<double> hv = <double>[for (final s in h) ?s[metric]];
      if (hv.isEmpty) {
        missing.add('$scenario $metric');
        continue;
      }
      deltas.add(
        UiPerfDelta(
          scenario: scenario,
          metric: metric,
          base: uiPerfMedian(bv),
          head: uiPerfMedian(hv),
          verdict: uiPerfVerdict(bv, hv, absoluteFloor: floor),
        ),
      );
    }
  }
  return UiPerfComparison(deltas: deltas, missing: missing);
}

Set<String> _scenarios(List<UiPerfLaunch> launches) => <String>{
  for (final UiPerfLaunch l in launches) ...l.keys,
};

List<Map<String, double>> _of(List<UiPerfLaunch> launches, String scenario) =>
    <Map<String, double>>[for (final UiPerfLaunch l in launches) ?l[scenario]];

String _n(double v) => v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

/// 一份结果的总表（各次启动取中位数），按掉帧数、最长一帧从重到轻排。
String uiPerfTable(List<UiPerfLaunch> launches) {
  const List<String> columns = <String>[
    'frames',
    'jankFrames',
    'buildP90',
    'buildMax',
    'rasterP90',
    'rasterMax',
    'stallMax',
    'settleMs',
    'decodes',
    'decodeP90',
    'imagesMs',
    'homeMs',
    'peakMb',
  ];
  final Map<String, Map<String, double>> rows = <String, Map<String, double>>{};
  for (final String scenario in _scenarios(launches)) {
    final List<Map<String, double>> all = _of(launches, scenario);
    rows[scenario] = <String, double>{
      for (final String m in all.first.keys)
        m: uiPerfMedian(<double>[for (final s in all) ?s[m]]),
    };
  }
  double worst(Map<String, double> r) =>
      math.max(r['buildMax'] ?? 0, r['rasterMax'] ?? 0);
  final List<String> order = rows.keys.toList()
    ..sort((String a, String b) {
      final int byJank = (rows[b]!['jankFrames'] ?? 0).compareTo(
        rows[a]!['jankFrames'] ?? 0,
      );
      return byJank != 0 ? byJank : worst(rows[b]!).compareTo(worst(rows[a]!));
    });
  final StringBuffer out = StringBuffer()
    ..writeln('| 场景 | ${columns.join(' | ')} |')
    ..writeln('|---|${'---:|' * columns.length}');
  for (final String s in order) {
    out.writeln(
      '| $s | ${columns.map((String c) => rows[s]![c] == null ? '' : _n(rows[s]![c]!)).join(' | ')} |',
    );
  }
  return out.toString();
}

/// 静止时出帧的来源（一次启动的 `idleFrameSources`：页面 → 调用栈 → 次数），同一个
/// 调用栈跨页面合并，按总次数排。没有来源时为空串。
String uiPerfIdleSources(Map<String, Map<String, int>> byTab) {
  final Map<String, Map<String, int>> byStack = <String, Map<String, int>>{};
  byTab.forEach((String tab, Map<String, int> stacks) {
    stacks.forEach((String stack, int n) {
      (byStack[stack] ??= <String, int>{})[tab] = n;
    });
  });
  if (byStack.isEmpty) return '';
  int total(String s) => byStack[s]!.values.fold(0, (int a, int b) => a + b);
  final List<String> order = byStack.keys.toList()
    ..sort((String a, String b) => total(b).compareTo(total(a)));
  final StringBuffer out = StringBuffer('## 静止时是谁在要帧\n');
  for (final String stack in order.take(5)) {
    final String tabs = byStack[stack]!.entries
        .map((MapEntry<String, int> e) => '${e.key} ${e.value}')
        .join('、');
    out.writeln('\n${total(stack)} 次（$tabs）\n\n```\n$stack\n```');
  }
  return out.toString();
}

/// 对比报告正文（Markdown）。
String uiPerfComparisonReport(UiPerfComparison c) {
  final StringBuffer out = StringBuffer();
  void section(String title, List<UiPerfDelta> list) {
    out.writeln('## $title（${list.length}）\n');
    if (list.isEmpty) return;
    out
      ..writeln('| 场景 | 指标 | 基线 | 现在 | 变化 |')
      ..writeln('|---|---|---:|---:|---:|');
    for (final UiPerfDelta d in list) {
      final String pct = d.base == 0
          ? '—'
          : '${d.head > d.base ? '+' : ''}'
                '${((d.head - d.base) / d.base * 100).toStringAsFixed(0)}%';
      out.writeln(
        '| ${d.scenario} | ${d.metric} | ${_n(d.base)} | ${_n(d.head)} | $pct |',
      );
    }
    out.writeln();
  }

  if (c.missing.isNotEmpty) {
    out.writeln('## 现在量不到的场景（${c.missing.length}）\n');
    for (final String m in c.missing) {
      out.writeln('- $m');
    }
    out.writeln();
  }
  section('变差', c.of(UiPerfVerdict.worse));
  section('变好', c.of(UiPerfVerdict.better));
  out.writeln('噪声范围内：${c.of(UiPerfVerdict.noise).length} 项');
  return out.toString();
}
