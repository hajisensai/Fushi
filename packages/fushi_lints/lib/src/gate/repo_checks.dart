import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/error/error.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../generated_source.dart';
import '../ratchet.dart';
import '../sentinel.dart';

/// 插件名，也是各包 `analysis_options.yaml` 顶层 `plugins:` 段里的键。
const String pluginName = 'fushi_lints';

/// 插件包在仓库里的位置；挂载点的 `plugins: fushi_lints: path:` 必须指到这里。
const String pluginDir = 'packages/fushi_lints';

/// 上游 `analysis_server_plugin` 的补丁副本在仓库里的位置；挂载点的
/// `plugins: dependency_overrides: analysis_server_plugin: path:` 必须指到这里。
/// 没有这一段，`dart analyze <文件>` 时插件会分析整个工作区（BUG-6161，
/// third_party/analysis_server_plugin/PATCHES.md）。
const String pluginServerOverrideDir = 'third_party/analysis_server_plugin';

/// 被 `analyzer: exclude:` 挡在分析器之外、却落在规则作用域里的文件，凭什么可以
/// 不看。
enum ExcludeProof {
  /// 机器生成的（判据见 `generated_source.dart`）：文件头几行必须带「generated」字样。只按文件名
  /// 放行的话，把手写文件起名 `foo.g.dart` 就能整份躲开全部规则。
  generated,

  /// 只有常量的桩文件（构建期烘入的密钥）：没有任何 import / export / part，
  /// 顶层只有 `const` 变量——没有规则能在这种文件里命中任何东西。
  constantsOnly,
}

/// 允许把规则作用域内的文件挡在分析器之外的 `analyzer: exclude:` 模式。
///
/// 被 exclude 的文件分析器不看，插件规则也就看不见它：往 exclude 里加一条
/// `lib/src/foo/**`，那一片的全部不变式静默失效。所以凡是真的挡住了作用域内
/// 文件的模式，都必须在这里登记；别的模式挡住作用域内文件就红。登记了的模式
/// 挡住的每个文件还要过 [ExcludeProof]。
final Map<String, ExcludeProof> allowedScopeExcludes = <String, ExcludeProof>{
  for (final String pattern in generatedSourcePatterns)
    pattern: ExcludeProof.generated,
  '**/google_oauth_secret.dart': ExcludeProof.constantsOnly,
};

/// [content] 过不了 [proof] 时返回原因，过了返回 null。
String? excludeProofFailure(ExcludeProof proof, String content) {
  switch (proof) {
    case ExcludeProof.generated:
      return hasGeneratedMarker(content)
          ? null
          : '文件头却没有生成标记（generated）——手写文件不许起生成文件的名字躲规则';
    case ExcludeProof.constantsOnly:
      final CompilationUnit unit = parseString(
        content: content,
        throwIfDiagnostics: false,
      ).unit;
      final bool constantsOnly =
          unit.directives.isEmpty &&
          unit.declarations.every(
            (CompilationUnitMember d) =>
                d is TopLevelVariableDeclaration && d.variables.isConst,
          );
      return constantsOnly
          ? null
          : '这个模式只给「没有 import、顶层只有 const 变量」的桩文件用，它却不止这些';
  }
}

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

/// 插件会报的全部诊断名（小写）：各规则的违规 / 豁免过期 / 在跑，加上哨兵。
/// 「不许在别处被关掉」的名单就是它，从注册表现算，不另抄。
Set<String> pluginCodeNames(List<RatchetedRule> rules) => <String>{
  FushiLintsLoaded.ruleName,
  for (final RatchetedRule rule in rules) ...<String>[
    rule.name.toLowerCase(),
    for (final DiagnosticCode code in rule.diagnosticCodes) code.lowerCaseName,
  ],
};

/// 挂载点的 `analysis_options.yaml` 里能让规则失效的写法，每处一句话。
///
/// 规则的开关与严重度只有一个来源——插件注册表（全部 `registerWarningRule`），
/// 放行只有一个来源——账本。配置文件里另有三条不经过账本的路，这里全堵上：
/// 1. `plugins: fushi_lints:` 下除了 `path` 还写别的（`diagnostics:` 能把规则关掉
///    或降成 info），或 `path` 指到别处（换一份插件）；
/// 2. 文件任何位置出现插件的诊断名（`analyzer: errors: <名字>: ignore`、
///    `linter: rules:` 等，不管值是什么）；
/// 3. `include:` 仓库里的文件：被 include 的文件同样能写上面两样和 `exclude`，
///    而门只读挂载点自己这一份。第三方包（`package:lints/…`）的 include 不受限。
///
/// 另外，`plugins: dependency_overrides:` 必须把 `analysis_server_plugin` 换成仓库里的
/// 补丁副本（[pluginServerOverrideDir]），且不许覆盖别的包：缺了它规则照跑，但点名
/// 文件的分析会放大到整个工作区。
///
/// [isRepoPackage] 回答一个包名是不是本仓库里的包。
List<String> optionsProblems(
  String packageDir,
  String optionsYaml, {
  required Set<String> codeNames,
  required bool Function(String package) isRepoPackage,
}) {
  final String where = '$packageDir/analysis_options.yaml';
  final Object? doc = loadYaml(optionsYaml);
  if (doc is! YamlMap) return <String>[];
  final List<String> problems = <String>[];

  final Object? plugins = doc['plugins'];
  final Object? plugin = plugins is YamlMap ? plugins[pluginName] : null;
  if (plugin is! YamlMap ||
      plugin.keys.length != 1 ||
      plugin['path'] is! String) {
    problems.add(
      '$where: `plugins: $pluginName:` 下只许有 `path`'
      '（规则的开关与严重度由插件注册表定，不在配置里改）',
    );
  } else {
    final String target = p.posix.normalize(
      p.posix.join(packageDir, plugin['path'] as String),
    );
    if (target != pluginDir) {
      problems.add(
        '$where: `plugins: $pluginName: path:` 指到了 $target，应为 $pluginDir',
      );
    }
  }

  final Object? overrides = plugins is YamlMap
      ? plugins['dependency_overrides']
      : null;
  final Object? server = overrides is YamlMap && overrides.keys.length == 1
      ? overrides['analysis_server_plugin']
      : null;
  final Object? serverPath = server is YamlMap && server.keys.length == 1
      ? server['path']
      : null;
  if (serverPath is! String ||
      p.posix.normalize(p.posix.join(packageDir, serverPath)) !=
          pluginServerOverrideDir) {
    problems.add(
      '$where: `plugins: dependency_overrides:` 必须只有 '
      '`analysis_server_plugin: path:`，指到 $pluginServerOverrideDir'
      '（上游按上下文根重建范围，点名文件的分析会变成分析整个工作区，BUG-6161）',
    );
  }

  final Object? include = doc['include'];
  for (final Object? entry
      in include is YamlList ? include : <Object?>[include]) {
    if (entry == null) continue;
    final String uri = '$entry';
    final bool thirdParty =
        uri.startsWith('package:') &&
        !isRepoPackage(uri.substring('package:'.length).split('/').first);
    if (!thirdParty) {
      problems.add(
        '$where: include `$uri` 是仓库里的文件，它能关规则、加 exclude 而门看不见；'
        '把配置直接写在这一份里',
      );
    }
  }

  void walk(Object? node, String at) {
    void check(Object? scalar) {
      if (scalar is! String) return;
      final String lower = scalar.toLowerCase();
      final String name = lower.startsWith('$pluginName/')
          ? lower.substring(pluginName.length + 1)
          : lower;
      if (codeNames.contains(name)) {
        problems.add(
          '$where: `$at` 里出现了插件诊断名 `$scalar`——规则不许在配置里关掉或改'
          '严重度，现存违规只进账本的豁免表',
        );
      }
    }

    if (node is YamlMap) {
      node.nodes.forEach((Object? key, YamlNode value) {
        final Object? name = key is YamlNode ? key.value : key;
        check(name);
        walk(value, at.isEmpty ? '$name' : '$at.$name');
      });
    } else if (node is YamlList) {
      node.nodes.forEach((YamlNode value) => walk(value, at));
    } else if (node is YamlScalar) {
      check(node.value);
    }
  }

  walk(doc, '');
  return problems;
}

/// 账本与规则登记本身的结构问题，每个一句话。
///
/// [ledgers] 是 `fushiLedgers()`（门拿去跨提交比较的那一份），[rules] 是插件
/// 注册的规则：两边必须一一对应、是同一个对象，否则规则实际用的账和门比较的账
/// 就成了两份。规则只能在被分析的文件上报「豁免过期」，文件被删掉之后它的豁免
/// 就没人看得见（还会给同名新文件留出额度），所以按真实仓库核一遍。
List<String> tableProblems(
  Directory repoRoot,
  List<RatchetedRule> rules,
  List<RuleLedger> ledgers,
) {
  final List<String> packages = packageDirs(repoRoot);
  final List<String> problems = <String>[];
  final Set<String> names = <String>{};
  for (final RatchetedRule rule in rules) {
    if (!rule.name.startsWith('fushi_')) {
      problems.add('${rule.name}: 规则名必须带 fushi_ 前缀');
    }
    if (!names.add(rule.name)) problems.add('${rule.name}: 规则名重复');
    if (!ledgers.any((RuleLedger l) => identical(l, rule.ledger))) {
      problems.add('${rule.name}: 规则用的账不在 fushiLedgers() 里，门比较不到它');
    }
  }
  for (final RuleLedger ledger in ledgers) {
    if (!rules.any((RatchetedRule r) => identical(r.ledger, ledger))) {
      problems.add('${ledger.name}: fushiLedgers() 里的账没有规则在用');
    }
    if (ledger.scope.isEmpty) problems.add('${ledger.name}: 作用域为空');
    for (final String prefix in ledger.scope) {
      if (prefix.endsWith('.dart')) {
        if (!File(p.join(repoRoot.path, prefix)).existsSync()) {
          problems.add('${ledger.name}: 作用域里的文件已不存在：$prefix');
        }
      } else if (!prefix.endsWith('/')) {
        problems.add(
          '${ledger.name}: 作用域必须是以 / 结尾的目录，或一个 .dart 文件的完整路径：'
          '$prefix',
        );
      }
      // 包改名 / 挪走之后账本还写着旧名字的话，规则在新位置上整条静默失效
      // （只减不增对「目录已不存在」的作用域放行）。逼着在账本里显式改。
      if (!packages.any((String dir) => prefix.startsWith('$dir/'))) {
        problems.add(
          '${ledger.name}: 作用域前缀不属于任何现存的包：$prefix'
          '（包改名 / 挪走了就写新位置，真的删了就删掉这一条）',
        );
      }
    }
    final Set<String> seen = <String>{};
    for (final Allowance a in ledger.allowances) {
      final String where = '${ledger.name}: ${a.path} / ${a.kind}';
      if (!File(p.join(repoRoot.path, a.path)).existsSync()) {
        problems.add('$where: 文件不存在，删掉这条豁免');
      }
      if (!ledger.appliesTo(a.path)) problems.add('$where: 不在规则作用域内');
      if (a.count <= 0) problems.add('$where: 额度必须为正数');
      if (a.reason.trim().isEmpty) problems.add('$where: 缺少豁免理由');
      if (!ledger.manages(a.kind)) {
        problems.add('$where: 这个 kind 不归规则管，豁免永远用不上');
      }
      if (ledger.isUncounted(a.path, a.kind)) {
        problems.add('$where: 这个位置本来就不计数，豁免永远用不上');
      }
      if (!seen.add('${a.path}#${a.kind}')) problems.add('$where: 重复登记');
    }
    ledger.uncounted.forEach((String kind, List<String> prefixes) {
      if (!ledger.manages(kind)) {
        problems.add('${ledger.name}: 不计数的位置登记在不归规则管的 kind `$kind` 上');
      }
      for (final String prefix in prefixes) {
        if (!ledger.appliesTo(prefix)) {
          problems.add('${ledger.name}: 不计数的位置不在作用域内：$prefix');
        }
        // 形状与 placeCovers 的两种匹配一一对应：目录盖住下面全部，文件只盖自己。
        final String onDisk = p.joinAll(<String>[
          repoRoot.path,
          ...prefix.split('/').where((String s) => s.isNotEmpty),
        ]);
        if (prefix.endsWith('/')) {
          if (!Directory(onDisk).existsSync()) {
            problems.add('${ledger.name}: 不计数的目录已不存在：$prefix');
          }
        } else if (prefix.endsWith('.dart')) {
          if (!File(onDisk).existsSync()) {
            problems.add('${ledger.name}: 不计数的文件已不存在：$prefix');
          }
        } else {
          problems.add(
            '${ledger.name}: 不计数的位置必须是以 / 结尾的目录，或一个 .dart 文件的'
            '完整路径：$prefix',
          );
        }
      }
    });
  }
  return problems;
}

/// 一个挂载点上，门要拿去和哨兵对账的一个文件。
final class MountProbe {
  const MountProbe(this.mount, this.file, this.applies);

  final Mount mount;

  /// 探针文件（仓库相对）：在规则作用域内、没被 exclude 的文件。
  final String file;

  /// 对 [file] 生效的规则名（已排序），由门自己按账本的作用域算出。
  final List<String> applies;
}

/// [surveyMounts] 的结果。
final class MountSurvey {
  final List<String> problems = <String>[];

  /// 每个挂载点上，每条在那里有文件可管的规则至少被一个探针覆盖。
  final List<MountProbe> probes = <MountProbe>[];

  /// 规则作用域内、分析器真的会看的全部文件（仓库相对）。
  final List<String> analyzed = <String>[];

  /// 挂了插件的全部包目录（仓库相对，不论有没有文件在规则作用域内）。
  final List<String> mounted = <String>[];

  List<String> get mountDirs =>
      <String>{for (final MountProbe probe in probes) probe.mount.dir}.toList();
}

/// 「规则作用域」与「插件实际看得见的文件」之间的缺口。
///
/// 规则静默看不见一个文件的结构性原因，这里各堵一种（插件根本没加载、路径换算
/// 错、规则被关掉由哨兵堵；业务代码里的 `// ignore:` 由 `suppressions.dart` 堵）：
/// 1. 包里有文件在某条规则作用域内，但这个包没挂插件；
/// 2. 包挂了插件，却没有任何文件在任何规则作用域内（挂了个空，多半是作用域
///    写错了）；
/// 3. `lib/` / `bin/` 下面另有一份 `analysis_options.yaml`（另起一个分析上下文，
///    顶掉包根那份里的 `plugins:` 段）或 `pubspec.yaml`（另起一个包，规则按包根
///    换算出的仓库相对路径就不在作用域里了）；
/// 4. 作用域内的文件被 `analyzer: exclude:` 挡住，且那条模式不在
///    [allowedScopeExcludes] 里，或文件过不了登记的 [ExcludeProof]；
/// 5. 挂载点的 `analysis_options.yaml` 里把规则关掉 / 降级（[optionsProblems]）。
///
/// 声明了 [RuleLedger.coversEveryMount] 的规则「作用域与真实挂载点一致」由调用方
/// 拿 [MountSurvey.mounted] 交给 [everyMountScopeProblems] 对账（门与
/// `allowance_table_test` 都做）。
MountSurvey surveyMounts(Directory repoRoot, List<RatchetedRule> rules) {
  final MountSurvey survey = MountSurvey();
  final List<String> problems = survey.problems;
  final List<String> dirs = packageDirs(repoRoot);
  final Set<String> repoPackages = <String>{
    for (final String dir in dirs) p.posix.basename(dir),
  };
  final Set<String> codeNames = pluginCodeNames(rules);
  for (final String dir in dirs) {
    final List<String> inScope = <String>[
      for (final String file in productionSources(repoRoot, dir))
        if (rules.any((RatchetedRule r) => r.ledger.appliesTo(file))) file,
    ];
    final File options = File(
      p.join(repoRoot.path, dir, 'analysis_options.yaml'),
    );
    final String? optionsYaml = options.existsSync()
        ? options.readAsStringSync()
        : null;
    final Mount? mount = optionsYaml == null
        ? null
        : parseMount(dir, optionsYaml);
    if (mount == null) {
      if (inScope.isNotEmpty) {
        problems.add(
          '$dir: ${inScope.length} 个文件在规则作用域内（如 ${inScope.first}），'
          '但 $dir/analysis_options.yaml 没有 `plugins: $pluginName:`，规则在这里不跑',
        );
      }
      continue;
    }
    survey.mounted.add(dir);
    problems.addAll(
      optionsProblems(
        dir,
        optionsYaml!,
        codeNames: codeNames,
        isRepoPackage: repoPackages.contains,
      ),
    );
    if (inScope.isEmpty) {
      problems.add('$dir: 挂了 $pluginName，但没有任何文件在任何规则的作用域内');
      continue;
    }
    for (final String sub in const <String>['lib', 'bin']) {
      final Directory tree = Directory(p.join(repoRoot.path, dir, sub));
      if (!tree.existsSync()) continue;
      // 目录枚举顺序因平台而异，排过序报告才稳定。
      final List<String> files = <String>[
        for (final FileSystemEntity e in tree.listSync(recursive: true))
          if (e is File)
            p.relative(e.path, from: repoRoot.path).replaceAll(r'\', '/'),
      ]..sort();
      for (final String nested in files) {
        switch (p.posix.basename(nested)) {
          case 'analysis_options.yaml':
            problems.add(
              '$nested: 嵌套的 analysis_options.yaml 会顶掉 $dir 的 plugins 段，'
              '它下面的文件规则看不见',
            );
          case 'pubspec.yaml':
            problems.add(
              '$nested: 嵌套的 pubspec.yaml 把它下面的文件变成另一个包，'
              '规则按包根换算的路径不再落在作用域里',
            );
        }
      }
    }
    final List<String> visible = <String>[];
    final Map<String, String> blocked = <String, String>{};
    for (final String file in inScope) {
      final String? pattern = mount.excludedBy(file);
      if (pattern == null) {
        visible.add(file);
        continue;
      }
      switch (allowedScopeExcludes[pattern]) {
        case null:
          blocked.putIfAbsent(pattern, () => file);
        case final ExcludeProof proof:
          final String? failure = excludeProofFailure(
            proof,
            File(p.join(repoRoot.path, file)).readAsStringSync(),
          );
          if (failure != null) {
            problems.add('$file: 被 exclude `$pattern` 挡在分析器之外，$failure');
          }
      }
    }
    blocked.forEach((String pattern, String file) {
      problems.add(
        '$dir/analysis_options.yaml: exclude `$pattern` 把规则作用域内的文件挡在'
        '分析器之外（如 $file）；去掉它，或在 allowedScopeExcludes 里登记',
      );
    });
    if (visible.isEmpty) {
      problems.add('$dir: 作用域内的文件全被 exclude 挡住了');
      continue;
    }
    survey.analyzed.addAll(visible);
    final Set<String> probeFiles = <String>{};
    for (final RatchetedRule rule in rules) {
      if (probeFiles.any(rule.ledger.appliesTo)) continue;
      for (final String file in visible) {
        if (rule.ledger.appliesTo(file)) {
          probeFiles.add(file);
          break;
        }
      }
    }
    for (final String file in probeFiles) {
      survey.probes.add(
        MountProbe(
          mount,
          file,
          <String>[
            for (final RatchetedRule r in rules)
              if (r.ledger.appliesTo(file)) r.name,
          ]..sort(),
        ),
      );
    }
  }
  return survey;
}

/// 声明 [RuleLedger.coversEveryMount] 的账本，作用域必须恰好是 [mounted] 里每个
/// 包目录加 `/`——作用域是手写数据，挂载点是各包 `analysis_options.yaml`，两边
/// 漂移时这里报出来，新挂插件的包才不会静默落在规则之外。
List<String> everyMountScopeProblems(
  List<String> mounted,
  List<RuleLedger> ledgers,
) {
  final Set<String> expected = <String>{
    for (final String dir in mounted) '$dir/',
  };
  final List<String> problems = <String>[];
  for (final RuleLedger ledger in ledgers) {
    if (!ledger.coversEveryMount) continue;
    final Set<String> scope = ledger.scope.toSet();
    final List<String> missing = expected.difference(scope).toList()..sort();
    final List<String> stale = scope.difference(expected).toList()..sort();
    if (missing.isNotEmpty) {
      problems.add(
        '${ledger.name}: 账本声明管全部挂载点，但作用域缺挂了插件的 '
        '${missing.join(', ')}；把它们加进账本的 scope',
      );
    }
    if (stale.isNotEmpty) {
      problems.add(
        '${ledger.name}: 账本声明管全部挂载点，但作用域里的 ${stale.join(', ')} '
        '不是挂了插件的包目录；从账本的 scope 删掉',
      );
    }
  }
  return problems;
}
