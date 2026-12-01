import 'package:test/test.dart';

import 'support/v182_state_key_families.dart';

/// F5b 范围（设计 §3.5 清单，§10.1 第 3 条改为本批搬表）落到 v182 具体键族时，每一族都有
/// 明确去向：v182 登记过的动态键族里，凡落在设计范围（含通配项 `gal_*`）内的，要么在 F5b
/// 判据 [kV182StateKeyFamilies] 里（搬），要么在 [kV182F5bRetainedFamilies] 里写明为什么
/// 不搬。只拿 P0 表注释比对时，P0 与种子一起漏掉的一族不会红；这里按冻结的 v182 键族全集
/// 兜住。
void main() {
  final Set<String> moved = <String>{
    for (final V182StateKeyFamily f in kV182StateKeyFamilies) f.prefix,
  };

  test('v182 落在 F5b 设计范围内的键族都有去向（搬或写明不搬）', () {
    final List<String> unresolved = <String>[
      for (final String prefix in kV182KnownPreferenceKeyPrefixes)
        if (kF5bDesignScopePrefixes.any(prefix.startsWith) &&
            !moved.contains(prefix) &&
            !kV182F5bRetainedFamilies.containsKey(prefix))
          prefix,
    ];
    expect(unresolved, isEmpty);
  });

  test('不搬清单只收 v182 真实存在、落在设计范围内、且没被判据收走的键族', () {
    for (final String prefix in kV182F5bRetainedFamilies.keys) {
      expect(kV182KnownPreferenceKeyPrefixes, contains(prefix), reason: prefix);
      expect(
        kF5bDesignScopePrefixes.any(prefix.startsWith),
        isTrue,
        reason: '$prefix 不在设计范围内，用不着登记不搬',
      );
      expect(moved, isNot(contains(prefix)), reason: '$prefix 同时在搬与不搬里');
    }
  });

  test('F5b 判据的每一族都落在设计范围内，或是登记过的同类状态族补充', () {
    // §3.5 之外补收的同类逐条状态键族：视频方向（逐条）与视频观看覆盖（与
    // `music_lyric_coverage_` 同一存放形态），由 P0 F5b 表注释「取代 …」登记。
    const Set<String> beyondDesignList = <String>{
      'video_orientation::',
      'video_watch_coverage_',
    };
    for (final String prefix in moved) {
      expect(
        kF5bDesignScopePrefixes.any(prefix.startsWith) ||
            beyondDesignList.contains(prefix),
        isTrue,
        reason: '$prefix 既不在设计范围、也不在登记过的补充族里',
      );
    }
  });
}
