// 仓库里的 analysis_server_plugin 补丁副本（third_party/analysis_server_plugin，
// BUG-6161）要和本包求解到的上游版本一致，补丁那一处要还在：升级上游时这里先红。
import 'dart:io';

import 'package:fushi_lints/src/gate/repo_checks.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

Directory _repoRoot() {
  Directory dir = Directory.current.absolute;
  while (!Directory(p.join(dir.path, pluginServerOverrideDir)).existsSync()) {
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      fail(
        '找不到仓库根（从 ${Directory.current.path} 往上没有 '
        '$pluginServerOverrideDir）',
      );
    }
    dir = parent;
  }
  return dir;
}

void main() {
  final String root = _repoRoot().path;
  final String vendored = p.join(root, pluginServerOverrideDir);

  test('副本版本 = pubspec.lock 里 analysis_server_plugin 的版本', () {
    final Object? lock = loadYaml(
      File(p.join(root, pluginDir, 'pubspec.lock')).readAsStringSync(),
    );
    final Object? spec = loadYaml(
      File(p.join(vendored, 'pubspec.yaml')).readAsStringSync(),
    );
    final Object? locked =
        ((lock as YamlMap)['packages'] as YamlMap)['analysis_server_plugin'];
    expect(
      (spec as YamlMap)['version'],
      (locked as YamlMap)['version'],
      reason: '上游升级了：把新版 lib/ 拷进 $pluginServerOverrideDir 并重打补丁（PATCHES.md）',
    );
  });

  test('收到配置后按客户端点名的路径重建范围，不按上下文根', () {
    final String source = File(
      p.join(vendored, 'lib', 'src', 'plugin_server.dart'),
    ).readAsStringSync();
    final int start = source.indexOf(
      'Future<ResponseResult?> _handleAnalysisSetConfigurations(',
    );
    expect(start, isNonNegative);
    final String body = source.substring(
      start,
      source.indexOf('AnalysisSetConfigurationsResult();', start),
    );
    expect(
      body,
      contains('_createContextCollection(_computeEffectiveIncludedPaths())'),
    );
    expect(body, isNot(contains('contextRoot.root.path')));
  });
}
