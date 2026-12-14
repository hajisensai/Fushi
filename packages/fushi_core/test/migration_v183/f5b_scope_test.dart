import 'package:fushi_core/fushi_core.dart'
    show StatePrefFamilyDisposition, kV183StatePrefFamilyDispositions;
import 'package:fushi_core/src/database/migrations/v183/f5b_state.dart'
    show F5bStateFamily, kF5bStateFamilies;
import 'package:test/test.dart';

import 'support/v182_state_key_families.dart';

/// F5b 范围（设计 §3.5 清单，§10.1 第 3 条改为本批搬表）落到 v182 具体键族时，每一族都有
/// 明确去向。
///
/// 只拿 P0 表注释比对时，P0 与种子一起漏掉的一族不会红；只按 v182 登记过的前缀全集兜底也
/// 不够（`video_volume_` / `video_speed_` / `airing_calendar_cache` / `spread_match:` 在 v182
/// 是裸键 / 精确键，从没登记）。所以这里以冻结的逐项展开 [kF5bDesignScopeV182Families] 为
/// 准：设计范围每一项 → 具体键族 → 搬或写明不搬，三层逐条对上。
///
/// 设计范围之外、登记表里**全部** `PrefKind.state` 键族的去向（搬表退役 / 其它项搬 /
/// 留在偏好表，[kV183StatePrefFamilyDispositions]）由 app 侧
/// `fushi/test/prefs/state_pref_family_disposition_guard_test.dart` 核对：登记表在 app 包，
/// 本包测试 import 不到。这里只核对去向表自身的形状。
void main() {
  test('去向表：理由非空，「其它项搬」与「留在偏好表」都不与 F5b 自己搬的族重叠', () {
    final Set<String> f5b = <String>{
      for (final F5bStateFamily f in kF5bStateFamilies) f.prefix,
    };
    kV183StatePrefFamilyDispositions.forEach((
      String descriptor,
      StatePrefFamilyDisposition d,
    ) {
      expect(d.reason.trim(), isNotEmpty, reason: descriptor);
      expect(f5b, isNot(contains(descriptor)), reason: '$descriptor 已由 F5b 搬走');
    });
  });

  final Set<String> moved = <String>{
    for (final V182StateKeyFamily f in kV182StateKeyFamilies) f.prefix,
  };
  final Set<String> expanded = <String>{
    for (final List<String> families in kF5bDesignScopeV182Families.values)
      ...families,
  };

  test('展开表逐项对应设计范围，每项都落到以它开头的具体键族', () {
    expect(
      kF5bDesignScopeV182Families.keys.toList(),
      orderedEquals(kF5bDesignScopePrefixes),
    );
    kF5bDesignScopeV182Families.forEach((String scope, List<String> families) {
      expect(families, isNotEmpty, reason: '$scope 没落到任何具体键族');
      for (final String family in families) {
        expect(family.startsWith(scope), isTrue, reason: '$family 不属于 $scope');
      }
    });
  });

  test('设计范围展开出的每个具体键族都有去向（搬或写明不搬）', () {
    final List<String> unresolved = <String>[
      for (final String family in expanded)
        if (!moved.contains(family) &&
            !kV182F5bRetainedFamilies.containsKey(family))
          family,
    ];
    expect(unresolved, isEmpty);
  });

  test('v182 登记过、落在设计范围内的键族都在展开表里', () {
    final List<String> missing = <String>[
      for (final String prefix in kV182KnownPreferenceKeyPrefixes)
        if (kF5bDesignScopePrefixes.any(prefix.startsWith) &&
            !expanded.contains(prefix))
          prefix,
    ];
    expect(missing, isEmpty);
  });

  test('不搬清单只收设计范围展开出、且没被判据收走的键族', () {
    for (final String prefix in kV182F5bRetainedFamilies.keys) {
      expect(expanded, contains(prefix), reason: '$prefix 不在设计范围展开里');
      expect(moved, isNot(contains(prefix)), reason: '$prefix 同时在搬与不搬里');
    }
  });

  test('F5b 判据的每一族都来自设计范围展开，或是登记过的同类状态族补充', () {
    // §3.5 之外补收的同类逐条状态键族：视频方向（逐条）与视频观看覆盖（与
    // `music_lyric_coverage_` 同一存放形态），由 P0 F5b 表注释「取代 …」登记。
    const Set<String> beyondDesignList = <String>{
      'video_orientation::',
      'video_watch_coverage_',
    };
    for (final String prefix in moved) {
      expect(
        expanded.contains(prefix) != beyondDesignList.contains(prefix),
        isTrue,
        reason: '$prefix 要么来自设计范围展开、要么是登记过的补充族，二者必居且只居其一',
      );
    }
  });
}
