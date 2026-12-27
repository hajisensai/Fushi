import 'package:flutter_test/flutter_test.dart';

import '../../tool/ui_perf/ui_perf_compare.dart';
import '../../tool/ui_perf/ui_perf_pin.dart';

UiPerfLaunch _launch(double buildMax, {double idleFrames = 0}) =>
    <String, Map<String, double>>{
      'tab-revisit/video': <String, double>{'buildMax': buildMax, 'frames': 20},
      'idle/video': <String, double>{'frames': idleFrames},
    };

List<UiPerfLaunch> _launches(List<double> buildMax) => <UiPerfLaunch>[
  for (final double v in buildMax) _launch(v),
];

void main() {
  test('样本完全分开且超过下限才判变化', () {
    final List<UiPerfLaunch> base = _launches(<double>[20, 21, 22]);
    UiPerfVerdict verdictOf(List<double> head) => compareUiPerf(
      base,
      _launches(head),
    ).deltas.firstWhere((UiPerfDelta d) => d.metric == 'buildMax').verdict;

    expect(verdictOf(<double>[30, 31, 32]), UiPerfVerdict.worse);
    expect(verdictOf(<double>[10, 11, 12]), UiPerfVerdict.better);
    expect(
      verdictOf(<double>[21.5, 31, 32]),
      UiPerfVerdict.noise,
      reason: '与基线有重叠',
    );
    expect(
      verdictOf(<double>[23, 23, 23]),
      UiPerfVerdict.noise,
      reason: '分开了但差得太少',
    );
    expect(
      verdictOf(<double>[23, 34, 45]),
      UiPerfVerdict.noise,
      reason: '分开了但差值没超过自己的波动',
    );
  });

  test('启动次数不够不下判定', () {
    final UiPerfComparison c = compareUiPerf(
      _launches(<double>[10, 10]),
      _launches(<double>[90, 90]),
    );
    expect(c.of(UiPerfVerdict.worse), isEmpty);
  });

  test('静止时出帧算变差，操作期间的帧数不判', () {
    final UiPerfComparison c = compareUiPerf(
      <UiPerfLaunch>[for (int i = 0; i < 3; i++) _launch(10)],
      <UiPerfLaunch>[for (int i = 0; i < 3; i++) _launch(10, idleFrames: 60)],
    );
    expect(c.of(UiPerfVerdict.worse).single.scenario, 'idle/video');
    expect(
      c.deltas.where(
        (UiPerfDelta d) =>
            d.metric == 'frames' && !d.scenario.startsWith('idle/'),
      ),
      isEmpty,
    );
  });

  test('出帧数差得多时不判按帧的分位数', () {
    List<UiPerfLaunch> side(double frames, double p90) => <UiPerfLaunch>[
      for (int i = 0; i < 3; i++)
        <String, Map<String, double>>{
          'startup': <String, double>{'frames': frames, 'buildP90': p90},
        },
    ];
    expect(
      compareUiPerf(side(150, 1), side(110, 4)).of(UiPerfVerdict.worse),
      isEmpty,
    );
    expect(
      compareUiPerf(side(150, 1), side(145, 4)).of(UiPerfVerdict.worse),
      hasLength(1),
    );
  });

  test('现在有一次没量到的场景按失败处理', () {
    final List<UiPerfLaunch> head = _launches(<double>[10, 10, 10]);
    head[1].remove('tab-revisit/video');
    final UiPerfComparison c = compareUiPerf(
      _launches(<double>[10, 10, 10]),
      head,
    );
    expect(c.missing, <String>['tab-revisit/video']);
    expect(c.hasRegression, isTrue);
  });

  test('钉核取最靠后的物理核，带上全部超线程', () {
    expect(
      uiPerfAffinityMask(cores: 4, physicalCores: 8, logicalProcessors: 16),
      0xff00,
    );
    expect(
      uiPerfAffinityMask(cores: 2, physicalCores: 4, logicalProcessors: 4),
      0xc,
    );
    expect(
      () =>
          uiPerfAffinityMask(cores: 9, physicalCores: 8, logicalProcessors: 16),
      throwsArgumentError,
    );
  });
}
