// 守卫：`.gitattributes` 里每个自定义合并驱动（`merge=<名>`）都在唯一的注册处
// `tool/git_hooks/install.sh` 写进 git config，入口脚本存在；生成式索引 docs/BUGS.md
// 不按行合并。
//
// 起因（PR #4759 复审）：docs/BUGS.md 用 `merge=union` 逐行并集合并，两边各加一条
// bug 就把两边的「共 N 条」都留下、两边都带进同一条就重复那一行（develop 上一度 16 行
// 计数、BUG-5653 两行）。改成按索引行三方合并的驱动后，驱动没注册时 git 会静默退回
// 按行合并——所以「属性里点了名的驱动必须有注册」要钉住，注册只在一处。

import 'dart:io';

import 'package:test/test.dart';

/// git 内置的合并方式（不需要注册）。
const Set<String> _builtinMerges = <String>{'text', 'binary', 'union'};

void main() {
  final String attributes = File('../.gitattributes').readAsStringSync();
  final String install = File(
    '../tool/git_hooks/install.sh',
  ).readAsStringSync();

  /// `.gitattributes` 里（去掉注释）`merge=<名>` 点到的名字。
  final Map<String, List<String>> drivers = <String, List<String>>{};
  for (final String raw in attributes.split('\n')) {
    final String line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final List<String> parts = line.split(RegExp(r'\s+'));
    for (final String attr in parts.skip(1)) {
      if (!attr.startsWith('merge=')) continue;
      drivers
          .putIfAbsent(attr.substring('merge='.length), () => <String>[])
          .add(parts.first);
    }
  }

  test('docs/BUGS.md 走按索引行的合并驱动，不按行合并', () {
    expect(drivers['fushi-bugs-index'], <String>['docs/BUGS.md']);
    expect(
      drivers['union'] ?? const <String>[],
      isNot(contains('docs/BUGS.md')),
      reason: 'merge=union 会把两边的计数行都留下、重复两边都带进的行',
    );
  });

  test('每个自定义合并驱动都在 install.sh 注册、入口脚本存在', () {
    final Iterable<String> custom = drivers.keys.where(
      (String name) => !_builtinMerges.contains(name),
    );
    expect(custom, isNotEmpty);
    final RegExp registration = RegExp(
      r'^[ \t]*git config merge\.([\w-]+)\.driver "sh (tool/git_hooks/[\w.-]+\.sh) %O %A %B"$',
      multiLine: true,
    );
    final Map<String, String> registered = <String, String>{
      for (final RegExpMatch m in registration.allMatches(install))
        m.group(1)!: m.group(2)!,
    };
    for (final String name in custom) {
      expect(
        registered.containsKey(name),
        isTrue,
        reason:
            '.gitattributes 点名了 merge=$name（${drivers[name]}），'
            'tool/git_hooks/install.sh 却没注册：git 会静默退回按行合并',
      );
      expect(
        File('../${registered[name]}').existsSync(),
        isTrue,
        reason: 'merge=$name 的入口 ${registered[name]} 不存在',
      );
    }
  });

  test('合并驱动只在 install.sh 一处注册', () {
    for (final String other in <String>[
      '../tool/setup_worktree.ps1',
      '../tool/bootstrap.sh',
      '../tool/bootstrap.ps1',
    ]) {
      final File f = File(other);
      if (!f.existsSync()) continue;
      expect(
        RegExp(r'config\s+merge\.').hasMatch(f.readAsStringSync()),
        isFalse,
        reason: '$other 另写了合并驱动注册；统一放 tool/git_hooks/install.sh',
      );
    }
  });
}
