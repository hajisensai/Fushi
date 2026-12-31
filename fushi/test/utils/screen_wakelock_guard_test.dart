// tests-for-changes: fushi/lib/**
// tests-for-changes: third_party/media_kit_video/lib/**

import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';

/// 平台常亮状态只有一个主人：`third_party/media_kit_video/lib/src/utils/wakelock.dart`
/// 的 `Wakelock`。第二处直接调 `WakelockPlus` 就会互相覆盖，在 Linux 上还会泄漏抑制请求
/// （插件只记最后一个 cookie）。应用侧也不直接拿 `Wakelock` 实例，一律经
/// `screen_wakelock.dart` 里带生命周期的入口。行为见 screen_wakelock_test.dart。
void main() {
  const String owner =
      '../third_party/media_kit_video/lib/src/utils/wakelock.dart';
  const String appEntry = 'lib/src/utils/misc/screen_wakelock.dart';

  test('全仓只有 Wakelock 直接调用 WakelockPlus', () {
    final List<String> users = <String>[
      for (final SourceFile file in <SourceFile>[
        ...dartSourcesUnder('lib'),
        ...dartSourcesUnder('../third_party/media_kit_video/lib'),
      ])
        if (file.masked.contains('package:wakelock_plus/') ||
            RegExp(r'\bWakelockPlus\.').hasMatch(file.masked))
          file.path,
    ];
    expect(users, <String>[owner]);
  });

  test('应用只经 screen_wakelock.dart 用 Wakelock', () {
    final List<String> users = <String>[
      for (final SourceFile file in dartSourcesUnder('lib'))
        if (file.masked.contains('package:media_kit_video/wakelock.dart') ||
            RegExp(r'\bWakelock\(\)').hasMatch(file.masked))
          file.path,
    ];
    expect(users, <String>[appEntry]);
  });

  test('openMedia 把常亮交给路由，不自己开关', () {
    final String body = DartSource.library(
      'lib/src/models/app_model.dart',
    ).declarationCode('openMedia', owner: 'AppModel');
    expect(
      body,
      contains(RegExp(r'MediaSessionWakelock\.holdUntilClosed\(\s*routeDone,')),
    );
  });
}
