// BUG-6031：入口在偏好装载前就装「制卡提示」过滤器（主进程在根组件 initState、即首帧
// 初始化之前；弹窗进程在 initialiseForDictionaryPopup() 之前）。过滤器必须是每次现读的
// 闭包——当场读偏好仓库（`= ref.read(preferencesRepositoryProvider).mineNoticeShown` /
// `= appModel.prefsRepo.mineNoticeShown`）会抛 PrefsNotLoadedError，主进程根组件起不来
// （白屏），弹窗进程连初始化都不开始。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final String entry in <String>['lib/main.dart', 'lib/popup_main.dart']) {
    test('$entry 的 mineNoticeFilter 是现读偏好的闭包', () {
      final String src = File(
        entry,
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final List<RegExpMatch> assignments = RegExp(
        r'FushiToast\.mineNoticeFilter\s*=\s*([^;]*);',
      ).allMatches(src).toList();
      expect(assignments, hasLength(1), reason: '$entry 应恰好装一次过滤器');
      final String rhs = assignments.single.group(1)!;
      expect(
        rhs,
        matches(RegExp(r'^\(MineToastStatus \w+\)\s*=>')),
        reason: '过滤器必须是闭包，在调用时才读偏好；当场读会在偏好装载前抛',
      );
    });
  }
}
