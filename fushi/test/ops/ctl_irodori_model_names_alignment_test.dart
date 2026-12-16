import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart' show kIrodoriModelCliNames;
import 'package:fushi_engine/tts/local/irodori_local_package.dart';

/// `models download irodori --model` 的值域对齐：CLI（不依赖引擎包，只能写字面量）与
/// 引擎的模型登记（[IrodoriModelChoice.cliName]，ctl 路由按它解析）逐项一致——新加的
/// 模型没进 CLI 就红（v4 Large 曾经就这样漏在 CLI 外面）。
void main() {
  test('CLI 的 --model 值域与 IrodoriModelChoice.cliName 逐项一致', () {
    expect(kIrodoriModelCliNames, <String>[
      for (final IrodoriModelChoice m in IrodoriModelChoice.values) m.cliName,
    ]);
  });

  test('CLI 的每个名字 ctl 都认得', () {
    for (final String name in kIrodoriModelCliNames) {
      expect(IrodoriModelChoice.parseCliName(name), isNotNull, reason: name);
    }
  });
}
