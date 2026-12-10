import 'dart:io';

import 'package:test/test.dart';

/// 源码守卫（BUG-6032）：`main.dart` 根 widget 的 initState 不得同步读偏好仓库。
///
/// 隐藏测试模式（FUSHI_TEST_HIDDEN）不压首帧，initState 早于 AppModel 装载偏好执行；
/// 此处若写成 `ref.read(preferencesRepositoryProvider).xxx` 的方法撕取（tear-off），
/// 会当场取 prefsRepo 抛 PrefsNotLoadedError，app 起不来，所有 Windows 集成测试全挂。
/// 只能装「用到时再读」的闭包（`(…) => ref.read(preferencesRepositoryProvider)…`）。
/// initState 要 pump 整个 App + 真 DB 才能驱动，故用源码扫描守卫。
void main() {
  test('initState 装的回调里偏好仓库只在闭包里懒读', () {
    final File file = <String>[
      'lib/main.dart',
      'fushi/lib/main.dart',
    ].map(File.new).firstWhere((File f) => f.existsSync());
    final String source = file.readAsStringSync();

    expect(
      source,
      contains('FushiToast.mineNoticeFilter = (status) =>'),
      reason: 'mineNoticeFilter 必须是懒读偏好的闭包',
    );
    // 方法撕取：`ref.read(preferencesRepositoryProvider).foo;`（后面不跟调用括号）。
    final RegExp eagerTearOff = RegExp(
      r'=\s*ref\s*\.read\(\s*preferencesRepositoryProvider\s*\)\s*\.\s*\w+\s*;',
    );
    expect(
      eagerTearOff.allMatches(source).map((Match m) => m.group(0)).toList(),
      isEmpty,
      reason: 'initState 里同步撕取 prefsRepo 方法会在偏好装载前抛 PrefsNotLoadedError',
    );
  });
}
