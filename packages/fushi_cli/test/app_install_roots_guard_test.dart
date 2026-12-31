import 'dart:io';

import 'package:test/test.dart';

const List<String> _sampleOnly = <String>[
  // 自己；以及只在字符串样本里出现调用的源码守卫。
  'app_install_roots_guard_test.dart',
  'cli_output_convention_guard_test.dart',
];

/// 测试里每次跑整条 CLI（`runFushiCli(`）都要给 `appInstallRoots:`。
///
/// 缺省值是本机真实安装位置，其中 macOS 的 `/Applications` 不受环境变量控制：漏给时结果取决于
/// 跑测试的机器装没装 Fushi，装了还会真的去拉起它。
void main() {
  test('测试里的 runFushiCli 都换掉了真实安装位置', () {
    final List<String> offenders = <String>[];
    int calls = 0;
    for (final File file
        in Directory('test')
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('_test.dart'))) {
      if (_sampleOnly.any(file.path.endsWith)) continue;
      final String source = file.readAsStringSync();
      for (final Match m in RegExp(r'\brunFushiCli\(').allMatches(source)) {
        calls++;
        final String call = _argumentsFrom(source, m.end);
        if (!call.contains('appInstallRoots:')) {
          final int line = source.substring(0, m.start).split('\n').length;
          offenders.add('${file.path}:$line');
        }
      }
    }
    expect(calls, greaterThan(0), reason: '一处调用都没扫到，守卫失效');
    expect(
      offenders,
      isEmpty,
      reason: '给 runFushiCli 传 appInstallRoots（没有要找的就传空列表）',
    );
  });
}

/// 从左括号之后取到配对的右括号（测试源码里括号成对，字符串内的不影响配平）。
String _argumentsFrom(String source, int start) {
  int depth = 1;
  for (int i = start; i < source.length; i++) {
    if (source[i] == '(') depth++;
    if (source[i] == ')' && --depth == 0) return source.substring(start, i);
  }
  return source.substring(start);
}
