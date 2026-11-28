import 'dart:io';

import 'package:fushi_lints/src/gate/budget.dart';
import 'package:fushi_lints/src/gate/repo_checks.dart';
import 'package:fushi_lints/src/gate/sentinel_probe.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:fushi_lints/src/rules.dart';
import 'package:fushi_lints/src/rules/pure_dart_package_imports.dart';
import 'package:fushi_lints/src/sentinel.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 门自身的判据（合成输入）：健康仓库上这些检查零命中，问不出「判据坏没坏」，
/// 只能逐分支喂必然命中 / 必然不命中的输入。
void main() {
  group('额度只减不增', () {
    const RuleBudget closed = RuleBudget(
      kinds: <String>{'Switch', 'Card'},
      allowed: <String, int>{'Switch': 2},
    );

    test('编码往返且规范化', () {
      final Budget budget = <String, RuleBudget>{
        'b_rule': closed,
        'a_rule': const RuleBudget(kinds: null, allowed: <String, int>{'x': 1}),
      };
      final String text = encodeBudget(budget);
      expect(text.indexOf('a_rule'), lessThan(text.indexOf('b_rule')));
      expect(text.indexOf('"Card"'), lessThan(text.indexOf('"Switch"')));
      expect(encodeBudget(decodeBudget(text)), text);
    });

    List<String> diff(RuleBudget base, RuleBudget head) => budgetIncreases(
      base: <String, RuleBudget>{'r': base},
      head: <String, RuleBudget>{'r': head},
    );

    test('调大已有 kind 的额度 -> 红', () {
      expect(
        diff(
          closed,
          const RuleBudget(
            kinds: <String>{'Switch', 'Card'},
            allowed: <String, int>{'Switch': 3},
          ),
        ),
        <String>['r: `Switch` 的豁免总额 2 -> 3'],
      );
    });

    test('给一直在管、原本零豁免的 kind 加豁免 -> 红', () {
      expect(
        diff(
          closed,
          const RuleBudget(
            kinds: <String>{'Switch', 'Card'},
            allowed: <String, int>{'Switch': 2, 'Card': 1},
          ),
        ),
        <String>['r: `Card` 的豁免总额 0 -> 1'],
      );
    });

    test('调小、删掉 -> 通过', () {
      expect(
        diff(
          closed,
          const RuleBudget(
            kinds: <String>{'Switch', 'Card'},
            allowed: <String, int>{'Switch': 1},
          ),
        ),
        isEmpty,
      );
      expect(
        diff(
          closed,
          const RuleBudget(
            kinds: <String>{'Switch', 'Card'},
            allowed: <String, int>{},
          ),
        ),
        isEmpty,
      );
    });

    test('规则扩了管辖面，新 kind 带着存量进来 -> 通过', () {
      expect(
        diff(
          closed,
          const RuleBudget(
            kinds: <String>{'Switch', 'Card', 'Tooltip'},
            allowed: <String, int>{'Switch': 2, 'Tooltip': 9},
          ),
        ),
        isEmpty,
      );
    });

    test('kind 不可枚举的规则：任何 kind 的额度都不许涨', () {
      const RuleBudget open = RuleBudget(
        kinds: null,
        allowed: <String, int>{'getTemporaryDirectory': 1},
      );
      expect(
        diff(
          open,
          const RuleBudget(
            kinds: null,
            allowed: <String, int>{
              'getTemporaryDirectory': 1,
              'getDownloadsDirectory': 1,
            },
          ),
        ),
        <String>['r: `getDownloadsDirectory` 的豁免总额 0 -> 1'],
      );
    });

    test('基线里没有的新规则 -> 通过', () {
      expect(
        budgetIncreases(
          base: <String, RuleBudget>{},
          head: <String, RuleBudget>{'r': closed},
        ),
        isEmpty,
      );
    });

    test('规则命中的 kind 都在它声明的 managedKinds 里（账本靠这个区分新旧 kind）', () {
      for (final RatchetedRule rule in fushiRules()) {
        final Set<String>? kinds = rule.managedKinds;
        if (kinds == null) continue;
        for (final Allowance a in rule.allowances) {
          expect(kinds, contains(a.kind), reason: '${rule.name}: ${a.path}');
        }
      }
    });
  });

  group('挂载点', () {
    test('parseMount：顶层 plugins 段里有 fushi_lints 才算挂上', () {
      expect(
        parseMount('fushi', 'include: package:lints/recommended.yaml\n'),
        isNull,
      );
      expect(
        parseMount('fushi', 'plugins:\n  other_plugin:\n    path: ../x\n'),
        isNull,
      );
      // 写在 analyzer: 下面的是旧插件机制，新分析服务器不认。
      expect(
        parseMount('fushi', 'analyzer:\n  plugins:\n    - fushi_lints\n'),
        isNull,
      );
      final Mount mount = parseMount('packages/fushi_engine', '''
analyzer:
  exclude:
    - '**.g.dart'
    - lib/legacy/**
plugins:
  fushi_lints:
    path: ../fushi_lints
''')!;
      expect(mount.excludes, <String>['**.g.dart', 'lib/legacy/**']);
      expect(
        mount.excludedBy('packages/fushi_engine/lib/db/a.g.dart'),
        '**.g.dart',
      );
      expect(
        mount.excludedBy('packages/fushi_engine/lib/legacy/x/a.dart'),
        'lib/legacy/**',
      );
      expect(mount.excludedBy('packages/fushi_engine/lib/a.dart'), isNull);
    });

    late Directory repo;
    setUp(() => repo = Directory.systemTemp.createTempSync('fushi_lints_gate'));
    tearDown(() => repo.deleteSync(recursive: true));

    void write(String path, String content) {
      File(p.join(repo.path, path))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    }

    const String mounted =
        'plugins:\n  fushi_lints:\n    path: ../fushi_lints\n';
    final List<RatchetedRule> pure = <RatchetedRule>[PureDartPackageImports()];

    List<String> check(List<MountProbe> probes) =>
        mountProblems(repo, pure, probes: probes);

    test('健康：每个挂载点给出探针与生效规则', () {
      write('fushi/pubspec.yaml', 'name: fushi\n');
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write('packages/fushi_core/analysis_options.yaml', mounted);
      write('packages/fushi_core/lib/a.g.dart', '');
      write('packages/fushi_core/lib/b.dart', '');
      final List<MountProbe> probes = <MountProbe>[];
      expect(check(probes), isEmpty);
      expect(probes, hasLength(1));
      expect(probes.single.mount.dir, 'packages/fushi_core');
      expect(probes.single.file, 'packages/fushi_core/lib/a.g.dart');
      expect(probes.single.applies, <String>[PureDartPackageImports.ruleName]);
    });

    test('作用域内的包没挂插件 -> 红', () {
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write('packages/fushi_core/lib/b.dart', '');
      expect(check(<MountProbe>[]).single, contains('规则在这里不跑'));
    });

    test('挂了插件但没有任何文件在作用域内 -> 红', () {
      write('packages/fushi_srs/pubspec.yaml', 'name: fushi_srs\n');
      write('packages/fushi_srs/analysis_options.yaml', mounted);
      write('packages/fushi_srs/lib/b.dart', '');
      expect(check(<MountProbe>[]).single, contains('没有任何文件'));
    });

    test('lib 下嵌套 analysis_options.yaml -> 红', () {
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write('packages/fushi_core/analysis_options.yaml', mounted);
      write('packages/fushi_core/lib/b.dart', '');
      write('packages/fushi_core/lib/src/analysis_options.yaml', '');
      expect(
        check(<MountProbe>[]).single,
        contains('嵌套的 analysis_options.yaml'),
      );
    });

    test('exclude 挡住作用域内的手写文件 -> 红；生成文件的 exclude 放行并跳过探针', () {
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write(
        'packages/fushi_core/analysis_options.yaml',
        "analyzer:\n  exclude:\n    - '**.g.dart'\n    - lib/src/**\n$mounted",
      );
      write('packages/fushi_core/lib/a.g.dart', '');
      write('packages/fushi_core/lib/b.dart', '');
      write('packages/fushi_core/lib/src/c.dart', '');
      final List<MountProbe> probes = <MountProbe>[];
      final List<String> problems = check(probes);
      expect(problems.single, contains('exclude `lib/src/**`'));
      expect(probes.single.file, 'packages/fushi_core/lib/b.dart');
    });
  });

  group('哨兵对账', () {
    const MountProbe probe = MountProbe(
      Mount('packages/fushi_core', <String>[]),
      'packages/fushi_core/lib/fushi_core.dart',
      <String>['fushi_pure_dart_package_imports'],
    );
    const List<String> registered = <String>[
      'fushi_no_raw_design_controls',
      'fushi_pure_dart_package_imports',
    ];
    final String probeFile = p.join(
      Directory.current.path,
      'packages',
      'fushi_core',
      'lib',
      'fushi_core.dart',
    );
    // machine 格式把路径里的 `\` 写成 `\\`。
    String line({
      String? path,
      String file = 'packages/fushi_core/lib/fushi_core.dart',
      String applies = 'fushi_pure_dart_package_imports',
      String rules =
          'fushi_no_raw_design_controls,fushi_pure_dart_package_imports',
    }) =>
        'INFO|STATIC_WARNING|FUSHI_LINTS_LOADED|'
        '${(path ?? probeFile).replaceAll(r'\', r'\\')}|1|1|0|'
        'fushi_lints loaded; file=$file; applies=$applies; rules=$rules';

    String? check(String output) =>
        sentinelMismatch(parseSentinels(output), probe, probeFile, registered);

    test('消息格式与解析共用同一份常量', () {
      final SentinelReport report = parseSentinels(line()).values.single;
      expect(report.file, probe.file);
      expect(report.applies, probe.applies);
      expect(report.rules, registered);
      expect(
        FushiLintsLoaded.code.problemMessage,
        contains(FushiLintsLoaded.fileKey),
      );
      expect(SentinelReport.parse('Unused import'), isNull);
      expect(
        parseSentinels('WARNING|LINT|UNUSED_IMPORT|a.dart|1|1|0|x'),
        isEmpty,
      );
    });

    test('一致 -> 通过', () {
      expect(check('Analyzing...\n${line()}\n'), isNull);
    });

    test('没有哨兵（插件没加载）-> 红，即使 analyze 说 No issues found', () {
      expect(check('No issues found!\n'), contains('插件没有加载'));
    });

    test('别的文件有哨兵不能替这个挂载点作证', () {
      expect(
        check(line(path: p.join(Directory.current.path, 'other.dart'))),
        contains('插件没有加载'),
      );
    });

    test('路径换算失效 -> 红', () {
      expect(
        check(line(file: SentinelReport.unresolved, applies: '')),
        contains('换算'),
      );
    });

    test('生效规则对不上 -> 红', () {
      expect(check(line(applies: '')), contains('生效的规则'));
    });

    test('注册表是旧的（跑的不是当前源码）-> 红', () {
      expect(
        check(line(rules: 'fushi_pure_dart_package_imports')),
        contains('不是这份源码'),
      );
    });
  });
}
