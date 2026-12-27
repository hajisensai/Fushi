// 仓库里的 analysis_server_plugin 补丁副本（third_party/analysis_server_plugin，
// BUG-6161）要就是本包用的那一份，补丁那一处要还在：升级上游时这里先红。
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

  test('本包求解到的就是仓库里的副本', () {
    final Object? lock = loadYaml(
      File(p.join(root, pluginDir, 'pubspec.lock')).readAsStringSync(),
    );
    final YamlMap packages = (lock as YamlMap)['packages'] as YamlMap;
    final YamlMap server = packages['analysis_server_plugin'] as YamlMap;
    expect(server['source'], 'path');
    expect(
      p.normalize(
        p.join(
          root,
          pluginDir,
          (server['description'] as YamlMap)['path'] as String,
        ),
      ),
      p.normalize(vendored),
      reason: '独立进程跑规则（tool/run_rules.dart）要和分析服务器用同一份插件服务端',
    );
    // 副本把 analyzer 钉成精确版本：升级 analyzer 时求解先失败，提醒把新版 lib/ 拷进
    // 副本并重打补丁（PATCHES.md）。
    final YamlMap spec = loadYaml(
      File(p.join(vendored, 'pubspec.yaml')).readAsStringSync(),
    ) as YamlMap;
    for (final String pinned in <String>['analyzer', 'analyzer_plugin']) {
      expect(
        (spec['dependencies'] as YamlMap)[pinned],
        (packages[pinned] as YamlMap)['version'],
        reason: pinned,
      );
    }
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
