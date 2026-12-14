// tests-for-changes: packages/*/*
import 'dart:io';

/// 专属临时根相关守卫（`test/storage/scratch_root_guard_test.dart`、
/// `test/storage/storage_usage_snapshot_guard_test.dart`）共用的派生：哪些包碰得到专属
/// 临时根、它们挂没挂 fushi_lints、规则作用域登记了哪些包。工作目录是 `fushi/`。

/// `packages/fushi_lints/lib/src/ledger/scratch_root_reach.dart` 里登记的包名
/// （`// PACKAGES-BEGIN` 与 `// PACKAGES-END` 之间的字符串字面量）。两条规则
/// （进程入口必经会话认领、占用遍历只经 storage_tree_walk）的作用域都从它派生。
Set<String> scratchRootReachPackages() {
  final String ledger = File(
    '../packages/fushi_lints/lib/src/ledger/scratch_root_reach.dart',
  ).readAsStringSync();
  final int begin = ledger.indexOf('// PACKAGES-BEGIN');
  final int end = ledger.indexOf('// PACKAGES-END');
  if (begin < 0 || end < begin) {
    throw StateError('scratch_root_reach.dart 里找不到 PACKAGES-BEGIN / END');
  }
  return <String>{
    for (final RegExpMatch m in RegExp(
      r'''['"]([a-z0-9_]+)['"]''',
    ).allMatches(ledger.substring(begin, end)))
      m.group(1)!,
  };
}

/// 包 `packages/<package>` 的 `analysis_options.yaml` 挂了 fushi_lints 插件（顶层
/// `plugins:` 段下有 `fushi_lints:`）。
bool fushiLintsMounted(String package) {
  final File options = File('../packages/$package/analysis_options.yaml');
  if (!options.existsSync()) return false;
  bool inPlugins = false;
  for (final String line in options.readAsLinesSync()) {
    if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
    if (!line.startsWith(' ')) {
      inPlugins = line.trimRight() == 'plugins:';
      continue;
    }
    if (inPlugins && RegExp(r'^\s+fushi_lints:').hasMatch(line)) return true;
  }
  return false;
}

/// pubspec 顶层 `dependencies:` 段里的包名（只取名字；版本 / path / workspace 解析都
/// 不看）。
Set<String> workspaceDependencies(List<String> lines) {
  final Set<String> out = <String>{};
  bool inDeps = false;
  for (final String line in lines) {
    if (line.isEmpty || line.trimLeft().startsWith('#')) continue;
    if (!line.startsWith(' ')) {
      inDeps = line.trimRight() == 'dependencies:';
      continue;
    }
    final RegExpMatch? m = RegExp(r'^  ([a-z0-9_]+):').firstMatch(line);
    if (inDeps && m != null) out.add(m.group(1)!);
  }
  return out;
}

/// `packages/` 下全部工作区包的名字（有 pubspec 的目录）。
Set<String> workspacePackages() => <String>{
  for (final Directory pkg in Directory(
    '../packages',
  ).listSync().whereType<Directory>())
    if (File('${pkg.path}/pubspec.yaml').existsSync())
      pkg.uri.pathSegments.where((String s) => s.isNotEmpty).last,
};

/// 依赖闭包里有 fushi_core 的工作区包（含 fushi_core 自己）：只有它们碰得到专属临时根。
Set<String> packagesReachingCore() {
  final Map<String, Set<String>> deps = <String, Set<String>>{
    for (final String name in workspacePackages())
      name: workspaceDependencies(
        File('../packages/$name/pubspec.yaml').readAsLinesSync(),
      ),
  };
  bool reaches(String name, Set<String> visited) {
    if (name == 'fushi_core') return true;
    if (!visited.add(name)) return false;
    return (deps[name] ?? const <String>{}).any(
      (String d) => reaches(d, visited),
    );
  }

  return <String>{
    for (final String name in deps.keys)
      if (reaches(name, <String>{})) name,
  };
}
