// tests-for-changes: .github/actions/**
// tests-for-changes: .github/workflows/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 守卫：CI 里每个 `apt-get install` 所在的 step，必须在它之前先 `apt-get update`。
///
/// GitHub runner 镜像自带的 apt 索引是建镜像那天的快照；Ubuntu 安全源一旦发了新版，
/// 旧索引里写的 `.deb` 就从镜像站删掉了，`apt-get install` 直接 404 退出 100。
/// main.yml 的 unit-tests 分片就这样在 15397 个测试全绿之后、装
/// `mesa-vulkan-drivers` 时红掉（run 48141558115，`mesa-vulkan-drivers_26.0.8-1ubuntu0.3`
/// 404）。别的 workflow 一直是 update 再 install，这里把它收成所有 workflow /
/// composite action 都得遵守的约束。
void main() {
  final List<File> files =
      <File>[
          ...Directory('../.github/workflows').listSync().whereType<File>(),
          ...Directory(
            '../.github/actions',
          ).listSync(recursive: true).whereType<File>(),
        ].where((File f) => RegExp(r'\.ya?ml$').hasMatch(f.path)).toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));

  test('workflow 与 composite action 都扫到了', () {
    expect(
      files.where(
        (File f) => f.path.replaceAll('\\', '/').endsWith('/main.yml'),
      ),
      isNotEmpty,
    );
  });

  test('每个 apt-get install 之前，同一 step 里先 apt-get update', () {
    final List<String> offenders = <String>[];
    for (final File f in files) {
      final String source = f.readAsStringSync();
      final List<String> lines = maskHashComments(source).split('\n');
      for (int i = 0; i < lines.length; i++) {
        if (!lines[i].contains('apt-get install')) continue;
        final int indent = lines[i].length - lines[i].trimLeft().length;
        bool updated = false;
        for (int j = i - 1; j >= 0; j--) {
          if (lines[j].contains('apt-get update')) {
            updated = true;
            break;
          }
          // 遇到缩进更浅的 `- ` 列表项（上一个 step 的起点）就停：update 必须在同一 step 里。
          final String trimmed = lines[j].trimLeft();
          final int jIndent = lines[j].length - trimmed.length;
          if (trimmed.startsWith('- ') && jIndent < indent) break;
        }
        if (!updated) {
          offenders.add('${f.path.replaceAll('\\', '/')}:${i + 1}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'runner 镜像的 apt 索引会过期，install 前不 update 会 404：'
          '在同一 step 的 install 前加 `sudo apt-get update`',
    );
  });
}
