import 'dart:io';

import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../ratchet.dart';
import '../rules/no_raw_design_controls.dart';

/// 插件名，也是各包 `analysis_options.yaml` 顶层 `plugins:` 段里的键。
const String pluginName = 'fushi_lints';

/// 额度账本在仓库里的位置（由规则源码派生，见 `budget.dart`）。
const String budgetPath = 'packages/fushi_lints/allowance_budget.json';

/// 允许把规则作用域内的文件挡在分析器之外的 `analyzer: exclude:` 模式。
///
/// 被 exclude 的文件分析器不看，插件规则也就看不见它：往 exclude 里加一条
/// `lib/src/foo/**`，那一片的全部不变式静默失效。所以凡是真的挡住了作用域内
/// 文件的模式，都必须在这里登记理由；别的模式挡住作用域内文件就红。
const Map<String, String> allowedScopeExcludes = <String, String>{
  '**.g.dart': '代码生成产物（drift / json_serializable），不手写',
  '**.freezed.dart': '代码生成产物（freezed），不手写',
  '**/generated_plugin_registrant.dart': 'Flutter 工具生成的插件注册表',
  '**/google_oauth_secret.dart': '构建期烘入的密钥桩，只有常量，不入库',
  '**/log_upload_secret.dart': '构建期烘入的密钥桩，只有常量，不入库',
};

/// 一个挂了插件的包（「挂载点」）。
final class Mount {
  const Mount(this.dir, this.excludes);

  /// 仓库相对目录：`fushi` 或 `packages/<名字>`。
  final String dir;

  /// 这个包 `analysis_options.yaml` 里的 `analyzer: exclude:` 模式。
  final List<String> excludes;

  /// [repoPath]（仓库相对）被这个包的 exclude 挡住时，返回挡住它的模式。
  String? excludedBy(String repoPath) {
    final String inPackage = p.posix.relative(repoPath, from: dir);
    for (final String pattern in excludes) {
      if (Glob(pattern, context: p.posix).matches(inPackage)) return pattern;
    }
    return null;
  }
}

/// 仓库里全部可挂插件的包目录：`fushi` 与 `packages/*`（有 pubspec.yaml 的）。
List<String> packageDirs(Directory repoRoot) {
  final List<String> dirs = <String>[];
  if (File(p.join(repoRoot.path, 'fushi', 'pubspec.yaml')).existsSync()) {
    dirs.add('fushi');
  }
  final Directory packages = Directory(p.join(repoRoot.path, 'packages'));
  if (packages.existsSync()) {
    for (final FileSystemEntity e in packages.listSync()) {
      if (e is Directory && File(p.join(e.path, 'pubspec.yaml')).existsSync()) {
        dirs.add('packages/${p.basename(e.path)}');
      }
    }
  }
  return dirs..sort();
}

/// [packageDir] 下 `lib/` 与 `bin/` 里的全部 `.dart` 文件（仓库相对、posix 分隔、
/// 已排序）。
List<String> productionSources(Directory repoRoot, String packageDir) {
  final List<String> files = <String>[];
  for (final String sub in const <String>['lib', 'bin']) {
    final Directory dir = Directory(p.join(repoRoot.path, packageDir, sub));
    if (!dir.existsSync()) continue;
    for (final FileSystemEntity e in dir.listSync(recursive: true)) {
      if (e is File && e.path.endsWith('.dart')) {
        files.add(
          p.relative(e.path, from: repoRoot.path).replaceAll(r'\', '/'),
        );
      }
    }
  }
  return files..sort();
}

/// 读 [packageDir] 的 `analysis_options.yaml`；挂了插件返回 [Mount]，否则 null。
Mount? readMount(Directory repoRoot, String packageDir) {
  final File options = File(
    p.join(repoRoot.path, packageDir, 'analysis_options.yaml'),
  );
  if (!options.existsSync()) return null;
  return parseMount(packageDir, options.readAsStringSync());
}

/// 从 `analysis_options.yaml` 的文本解析挂载信息；没挂插件返回 null。
Mount? parseMount(String packageDir, String optionsYaml) {
  final Object? doc = loadYaml(optionsYaml);
  if (doc is! YamlMap) return null;
  final Object? plugins = doc['plugins'];
  if (plugins is! YamlMap || !plugins.containsKey(pluginName)) return null;
  final Object? analyzer = doc['analyzer'];
  final Object? exclude = analyzer is YamlMap ? analyzer['exclude'] : null;
  return Mount(packageDir, <String>[
    if (exclude is YamlList)
      for (final Object? pattern in exclude) '$pattern',
  ]);
}

/// 豁免表与规则登记本身的结构问题，每个一句话。
///
/// 规则只能在被分析的文件上报「豁免过期」，文件被删掉之后它的豁免就没人看得见
/// （还会给同名新文件留出额度），所以按真实仓库核一遍。
List<String> tableProblems(Directory repoRoot, List<RatchetedRule> rules) {
  final List<String> problems = <String>[];
  final Set<String> names = <String>{};
  for (final RatchetedRule rule in rules) {
    if (!rule.name.startsWith('fushi_')) {
      problems.add('${rule.name}: 规则名必须带 fushi_ 前缀');
    }
    if (!names.add(rule.name)) problems.add('${rule.name}: 规则名重复');
    final Set<String> seen = <String>{};
    for (final Allowance a in rule.allowances) {
      final String where = '${rule.name}: ${a.path} / ${a.kind}';
      if (!File(p.join(repoRoot.path, a.path)).existsSync()) {
        problems.add('$where: 文件不存在，删掉这条豁免');
      }
      if (!rule.appliesTo(a.path)) problems.add('$where: 不在规则作用域内');
      if (a.count <= 0) problems.add('$where: 额度必须为正数');
      if (a.reason.trim().isEmpty) problems.add('$where: 缺少豁免理由');
      if (!(rule.managedKinds?.contains(a.kind) ?? true)) {
        problems.add('$where: 这个 kind 不归规则管，豁免永远用不上');
      }
      if (!seen.add('${a.path}#${a.kind}')) problems.add('$where: 重复登记');
    }
  }
  final Set<String> layers = <String>{
    for (final DesignControl c in <DesignControl>[
      ...NoRawDesignControls.controls.values,
      ...NoRawDesignControls.functions.values,
    ])
      ...c.implementationLayer,
  };
  for (final String layer in layers) {
    final String path = p.join(repoRoot.path, layer);
    if (!File(path).existsSync() && !Directory(path).existsSync()) {
      problems.add('${NoRawDesignControls.ruleName}: 实现层路径已不存在：$layer');
    }
  }
  return problems;
}

/// 一个挂载点上，门要拿去和哨兵对账的东西。
final class MountProbe {
  const MountProbe(this.mount, this.file, this.applies);

  final Mount mount;

  /// 探针文件（仓库相对）：这个包里第一个在规则作用域内、没被 exclude 的文件。
  final String file;

  /// 对 [file] 生效的规则名（已排序），由门自己按规则的 `appliesTo` 算出。
  final List<String> applies;
}

/// 「规则作用域」与「插件实际看得见的文件」之间的缺口，每个一句话；同时产出
/// 每个挂载点的探针（[probes]，供哨兵对账）。
///
/// 规则静默看不见一个文件有四种结构性原因，这里各堵一种（第五种——插件根本没
/// 加载、或把路径换算错了——由哨兵堵）：
/// 1. 包里有文件在某条规则作用域内，但这个包没挂插件；
/// 2. 包挂了插件，却没有任何文件在任何规则作用域内（挂了个空，多半是作用域
///    判据写错了）；
/// 3. `lib/` / `bin/` 下面另有一份 `analysis_options.yaml`：它会另起一个分析
///    上下文，顶掉包根那份里的 `plugins:` 段；
/// 4. 作用域内的文件被 `analyzer: exclude:` 挡住，且那条模式不在
///    [allowedScopeExcludes] 里。
List<String> mountProblems(
  Directory repoRoot,
  List<RatchetedRule> rules, {
  required List<MountProbe> probes,
}) {
  final List<String> problems = <String>[];
  for (final String dir in packageDirs(repoRoot)) {
    final List<String> inScope = <String>[
      for (final String file in productionSources(repoRoot, dir))
        if (rules.any((RatchetedRule r) => r.appliesTo(file))) file,
    ];
    final Mount? mount = readMount(repoRoot, dir);
    if (mount == null) {
      if (inScope.isNotEmpty) {
        problems.add(
          '$dir: ${inScope.length} 个文件在规则作用域内（如 ${inScope.first}），'
          '但 $dir/analysis_options.yaml 没有 `plugins: $pluginName:`，规则在这里不跑',
        );
      }
      continue;
    }
    if (inScope.isEmpty) {
      problems.add('$dir: 挂了 $pluginName，但没有任何文件在任何规则的作用域内');
      continue;
    }
    for (final String sub in const <String>['lib', 'bin']) {
      final Directory tree = Directory(p.join(repoRoot.path, dir, sub));
      if (!tree.existsSync()) continue;
      for (final FileSystemEntity e in tree.listSync(recursive: true)) {
        if (e is File && p.basename(e.path) == 'analysis_options.yaml') {
          final String nested = p
              .relative(e.path, from: repoRoot.path)
              .replaceAll(r'\', '/');
          problems.add(
            '$nested: 嵌套的 analysis_options.yaml 会顶掉 $dir 的 plugins 段，'
            '它下面的文件规则看不见',
          );
        }
      }
    }
    String? probe;
    final Map<String, String> blocked = <String, String>{};
    for (final String file in inScope) {
      final String? pattern = mount.excludedBy(file);
      if (pattern == null) {
        probe ??= file;
      } else if (!allowedScopeExcludes.containsKey(pattern)) {
        blocked.putIfAbsent(pattern, () => file);
      }
    }
    blocked.forEach((String pattern, String file) {
      problems.add(
        '$dir/analysis_options.yaml: exclude `$pattern` 把规则作用域内的文件挡在'
        '分析器之外（如 $file）；去掉它，或在 allowedScopeExcludes 里登记理由',
      );
    });
    if (probe == null) {
      problems.add('$dir: 作用域内的文件全被 exclude 挡住了');
      continue;
    }
    probes.add(
      MountProbe(
        mount,
        probe,
        <String>[
          for (final RatchetedRule r in rules)
            if (r.appliesTo(probe)) r.name,
        ]..sort(),
      ),
    );
  }
  return problems;
}
