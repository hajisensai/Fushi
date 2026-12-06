import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi_core/fushi_core.dart';

/// 第 3 批 F5b 盘点守卫：偏好键登记表里每个 `PrefKind.state` 键族在 v183 之后都有去向。
///
/// 去向只有两种：搬表退役（`kV183RetiredPrefKeyFamilies`，F5b 的从 `kF5bStateFamilies`
/// 派生，其它项各自追加），或在 fushi_core 的 [kV183StatePrefFamilyDispositions] 写明
/// 「其它项搬」/「留在偏好表」及理由。新加一个状态键族却没写去向，这里红——「不发版就只有
/// 一次迁移」，没定下来的族不能悄悄留到下个周期再开一次迁移。
///
/// fushi_core 的 `f5b_scope_test.dart` 只能核对冻结的 v182 键族清单（它 import 不到 app 的
/// 登记表），登记表全量这一层由本守卫负责。
void main() {
  String descriptorOf(PrefKeyFamily<Object?> f) => statePrefFamilyDescriptor(
    prefix: f.prefix,
    suffix: f.suffix,
    marker: f.marker,
  );

  final List<PrefKeyFamily<Object?>> stateFamilies = <PrefKeyFamily<Object?>>[
    for (final PrefKeyFamily<Object?> f in kFushiPrefRegistry.families)
      if (f.kind == PrefKind.state && f.retiredMovedTo == null) f,
  ];
  final Set<String> retired = <String>{
    for (final PrefKeyFamily<Object?> f in kV183RetiredPrefKeyFamilies)
      descriptorOf(f),
  };

  test('登记表里每个未退役的 state 键族都写了去向', () {
    expect(stateFamilies, isNotEmpty, reason: '登记表读塌了守卫就是假绿');
    final List<String> missing = <String>[
      for (final PrefKeyFamily<Object?> f in stateFamilies)
        if (!kV183StatePrefFamilyDispositions.containsKey(descriptorOf(f)))
          descriptorOf(f),
    ]..sort();
    expect(
      missing,
      isEmpty,
      reason:
          '这些 PrefKind.state 键族既没退役也没写去向。按 F5b 判据决定：按内容实体逐条'
          '增长的状态搬进专用表（kF5bStateFamilies 加一族、v183 段里搬）；按本机 / '
          'Profile / 提供方计数的标记写进 kV183StatePrefFamilyDispositions 并给理由：'
          '$missing',
    );
  });

  test('去向表没有陈旧条目：已退役的族删掉，「留在偏好表」的族必须还在登记表里', () {
    final Set<String> live = stateFamilies.map(descriptorOf).toSet();
    final List<String> stale = <String>[];
    kV183StatePrefFamilyDispositions.forEach((
      String descriptor,
      StatePrefFamilyDisposition d,
    ) {
      if (retired.contains(descriptor)) {
        stale.add('$descriptor（已退役，从去向表删掉）');
      } else if (!live.contains(descriptor)) {
        stale.add('$descriptor（登记表里已没有这个 state 键族）');
      }
    });
    expect(stale..sort(), isEmpty);
  });

  test('每条去向都有理由', () {
    kV183StatePrefFamilyDispositions.forEach((
      String descriptor,
      StatePrefFamilyDisposition d,
    ) {
      expect(d.reason.trim(), isNotEmpty, reason: descriptor);
    });
  });
}
