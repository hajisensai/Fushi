// tests-for-changes: native/galgame_hook/hook/adapters/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// BUG-6977：KiriKiri 游戏里点词弹卡后，台词上只亮点中的那一个字。
///
/// 这里真执行注入游戏的高亮脚本（TJS 转成 JS 后由 node 跑）：卡片打开期间整词必须一直
/// 亮着——鼠标在词内挪动、离开台词、制卡截图、同一句被人物动画重绘都不能让它缩回单字，
/// 收卡后必须擦掉。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe();
  test('被查的整个词在卡片打开期间保持高亮', () async {
    final ProcessResult result =
        await Process.run(runtime.requireNode(), <String>[
          'test/lookup/kirikiri_term_highlight_harness.mjs',
          '../native/galgame_hook/hook/adapters/kirikiri_adapter.inc',
        ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(result.stdout.toString(), contains('18/18 steps ok'));
  }, skip: runtime.skipReason);
}
