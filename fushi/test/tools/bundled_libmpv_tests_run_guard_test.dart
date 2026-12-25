// 守卫：「真 libmpv」用例在 Windows 节点上一定真跑，不会退回「没设环境变量就跳过」。
//
// 2026-12-25（BUG-6868）：十几份实机测试各自抄了一段「FUSHI_TEST_LIBMPV 或 Windows Debug 构建，
// 都没有就跳过」，没有一台机器满足，六十来条用例从没在合并门里跑过；随包的 libmpv 明明每个
// 节点都有。现在统一经 helpers/bundled_libmpv.dart 取。
// tests-for-changes: fushi/test/**
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/dist_plan.dart';

const String _kHelper = 'helpers/bundled_libmpv.dart';

/// 还可以直接读 FUSHI_TEST_LIBMPV 的测试：另外还要一张真光盘 / 光盘镜像，随包二进制补不齐。
const Set<String> _kNeedsDisc = <String>{
  'test/media/music/disc/music_cdda_playback_real_test.dart',
  'test/media/music/disc/music_disc_playback_real_test.dart',
};

void main() {
  final Map<String, String> tests = <String, String>{
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true, followLinks: false))
      if (e is File && e.path.endsWith('_test.dart'))
        e.path.replaceAll(r'\', '/'): e.readAsStringSync(),
  }..remove('test/tools/bundled_libmpv_tests_run_guard_test.dart');

  test('只有要光盘的测试自己读 FUSHI_TEST_LIBMPV，其余都经公用入口', () {
    expect(<String>{
      for (final MapEntry<String, String> e in tests.entries)
        if (e.value.contains('FUSHI_TEST_LIBMPV') ||
            e.value.contains('runner/Debug/libmpv-2.dll'))
          e.key,
    }, _kNeedsDisc);
  });

  test('用公用入口的测试都排到 Windows 节点', () {
    final List<MapEntry<String, String>> users = tests.entries
        .where((MapEntry<String, String> e) => e.value.contains(_kHelper))
        .toList();
    expect(users.length, greaterThanOrEqualTo(17));
    for (final MapEntry<String, String> e in users) {
      expect(scanSuiteRequirement(e.value).platforms, <DistPlatform>{
        DistPlatform.windows,
      }, reason: e.key);
    }
  });
}
