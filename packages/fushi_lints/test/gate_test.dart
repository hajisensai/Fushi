import 'dart:io';

import 'package:fushi_lints/src/gate/ledger_ratchet.dart';
import 'package:fushi_lints/src/gate/repo_checks.dart';
import 'package:fushi_lints/src/gate/sentinel_probe.dart';
import 'package:fushi_lints/src/gate/suppressions.dart';
import 'package:fushi_lints/src/ledger/import_section_order.dart';
import 'package:fushi_lints/src/ledger/ledgers.dart';
import 'package:fushi_lints/src/ledger/snapshot.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:fushi_lints/src/rules.dart';
import 'package:fushi_lints/src/rules/no_raw_design_controls.dart';
import 'package:fushi_lints/src/rules/pure_dart_package_imports.dart';
import 'package:fushi_lints/src/sentinel.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 门自身的判据（合成输入）：健康仓库上这些检查零命中，问不出「判据坏没坏」，
/// 只能逐分支喂必然命中 / 必然不命中的输入。
void main() {
  group('只减不增', () {
    const RuleSnapshot closed = RuleSnapshot(
      scope: <String>['fushi/lib/'],
      kinds: <String>{'Switch', 'Card'},
      allowed: <String, int>{'Switch': 2},
      uncounted: <String, List<String>>{
        'Switch': <String>['fushi/lib/components/glass/'],
      },
    );

    RuleSnapshot variant({
      List<String> scope = const <String>['fushi/lib/'],
      Set<String>? kinds = const <String>{'Switch', 'Card'},
      Map<String, int> allowed = const <String, int>{'Switch': 2},
      Map<String, List<String>> uncounted = const <String, List<String>>{
        'Switch': <String>['fushi/lib/components/glass/'],
      },
    }) => RuleSnapshot(
      scope: scope,
      kinds: kinds,
      allowed: allowed,
      uncounted: uncounted,
    );

    List<String> diff(
      RuleSnapshot base,
      RuleSnapshot? head, {
      Set<String> inBase = const <String>{},
      Set<String> inHead = const <String>{'fushi/lib'},
    }) => ledgerLoosenings(
      base: <String, RuleSnapshot>{'r': base},
      head: <String, RuleSnapshot>{'r': ?head},
      existedInBase: inBase.contains,
      existsInHead: inHead.contains,
    );

    test('编码往返且规范化', () {
      final LedgerSnapshot snapshot = <String, RuleSnapshot>{
        'b_rule': closed,
        'a_rule': const RuleSnapshot(
          scope: <String>['packages/x/lib/'],
          kinds: null,
          allowed: <String, int>{'x': 1},
          uncounted: <String, List<String>>{},
        ),
      };
      final String text = encodeSnapshot(snapshot);
      expect(text.indexOf('a_rule'), lessThan(text.indexOf('b_rule')));
      expect(text.indexOf('"Card"'), lessThan(text.indexOf('"Switch"')));
      expect(encodeSnapshot(decodeSnapshot(text)), text);
      expect(() => decodeSnapshot('[]'), throwsFormatException);
      expect(
        () => decodeSnapshot('{"r": {"scope": [], "kinds": null}}'),
        throwsFormatException,
      );
    });

    test('一模一样 -> 通过', () {
      expect(diff(closed, closed), isEmpty);
    });

    test('调大已有 kind 的额度 -> 红', () {
      expect(
        diff(closed, variant(allowed: <String, int>{'Switch': 3})),
        <String>['r: `Switch` 的豁免总额 2 -> 3'],
      );
    });

    test('给一直在管、原本零豁免的 kind 加豁免 -> 红', () {
      expect(
        diff(closed, variant(allowed: <String, int>{'Switch': 2, 'Card': 1})),
        <String>['r: `Card` 的豁免总额 0 -> 1'],
      );
    });

    test('调小、删掉 -> 通过', () {
      expect(
        diff(closed, variant(allowed: <String, int>{'Switch': 1})),
        isEmpty,
      );
      expect(diff(closed, variant(allowed: <String, int>{})), isEmpty);
    });

    test('规则扩了管辖面，新 kind 带着存量与实现层进来 -> 通过', () {
      expect(
        diff(
          closed,
          variant(
            kinds: <String>{'Switch', 'Card', 'Tooltip'},
            allowed: <String, int>{'Switch': 2, 'Tooltip': 9},
            uncounted: <String, List<String>>{
              'Switch': <String>['fushi/lib/components/glass/'],
              'Tooltip': <String>['fushi/lib/pages/'],
            },
          ),
          inBase: <String>{'fushi/lib/pages'},
        ),
        isEmpty,
      );
    });

    test('把在管的 kind 改名 / 拿掉 -> 红（否则改个名字就能带任意存量进来）', () {
      expect(
        diff(
          closed,
          variant(
            kinds: <String>{'Switch2', 'Card'},
            allowed: <String, int>{'Switch2': 50},
            uncounted: <String, List<String>>{},
          ),
        ),
        <String>['r: 不再管 `Switch`'],
      );
    });

    test('kind 不可枚举的规则：任何 kind 的额度都不许涨，也不许改成只管列出来的', () {
      final RuleSnapshot open = variant(
        kinds: null,
        allowed: <String, int>{'getTemporaryDirectory': 1},
      );
      expect(
        diff(
          open,
          variant(
            kinds: null,
            allowed: <String, int>{
              'getTemporaryDirectory': 1,
              'getDownloadsDirectory': 1,
            },
          ),
        ),
        <String>['r: `getDownloadsDirectory` 的豁免总额 0 -> 1'],
      );
      expect(
        diff(
          open,
          variant(
            kinds: <String>{'getTemporaryDirectory'},
            allowed: <String, int>{'getTemporaryDirectory': 1},
          ),
        ),
        <String>['r: 原来凡命中都管，现在只管列出来的 kind'],
      );
      // 反过来（枚举 -> 凡命中都管）是收紧。
      expect(diff(closed, variant(kinds: null)), isEmpty);
    });

    test('作用域收窄 -> 红；扩大、或原目录已不存在 -> 通过', () {
      expect(diff(closed, variant(scope: <String>['fushi/lib/src/'])), <String>[
        'r: 作用域收窄，不再覆盖 fushi/lib/',
      ]);
      expect(
        diff(closed, variant(scope: <String>['fushi/', 'packages/x/lib/'])),
        isEmpty,
      );
      expect(
        diff(
          closed,
          variant(scope: <String>['app/lib/']),
          inHead: <String>{'app/lib'},
        ),
        isEmpty,
      );
    });

    test('把基线里已有的文件 / 目录划成不计数 -> 红；新建的包装文件 -> 通过', () {
      RuleSnapshot withLayer(String prefix) => variant(
        uncounted: <String, List<String>>{
          'Switch': <String>['fushi/lib/components/glass/', prefix],
        },
      );
      expect(
        diff(
          closed,
          withLayer('fushi/lib/pages/'),
          inBase: <String>{'fushi/lib/pages'},
        ),
        <String>['r: 把基线里已有的 fushi/lib/pages/ 划成 `Switch` 不计数的位置'],
      );
      expect(
        diff(
          closed,
          withLayer('fushi/lib/pages/home_page.dart'),
          inBase: <String>{'fushi/lib/pages/home_page.dart'},
        ),
        hasLength(1),
      );
      expect(diff(closed, withLayer('fushi/lib/components/new.dart')), isEmpty);
      // 基线登记的是一个文件：它只盖自己，不替名字以它开头的别的路径作保。
      final RuleSnapshot fileLayer = variant(
        uncounted: <String, List<String>>{
          'Switch': <String>['fushi/lib/components/wrap.dart'],
        },
      );
      expect(
        diff(
          fileLayer,
          variant(
            uncounted: <String, List<String>>{
              'Switch': <String>[
                'fushi/lib/components/wrap.dart',
                'fushi/lib/components/wrap.dart_pages/',
              ],
            },
          ),
          inBase: <String>{'fushi/lib/components/wrap.dart_pages'},
        ),
        hasLength(1),
      );
      // 已在基线实现层下面的更细前缀不是放宽。
      expect(
        diff(
          closed,
          withLayer('fushi/lib/components/glass/a.dart'),
          inBase: <String>{'fushi/lib/components/glass/a.dart'},
        ),
        isEmpty,
      );
      // 一个 kind 的实现层不能借给另一个 kind。
      expect(
        diff(
          closed,
          variant(
            uncounted: <String, List<String>>{
              'Switch': <String>['fushi/lib/components/glass/'],
              'Card': <String>['fushi/lib/components/glass/'],
            },
          ),
          inBase: <String>{'fushi/lib/components/glass'},
        ),
        <String>['r: 把基线里已有的 fushi/lib/components/glass/ 划成 `Card` 不计数的位置'],
      );
    });

    test('规则整条消失 -> 红；它管的目录也没了 -> 通过；基线里没有的新规则 -> 通过', () {
      expect(diff(closed, null), <String>['r: 规则被删掉了，但它管的 fushi/lib/ 还在']);
      expect(diff(closed, null, inHead: <String>{}), isEmpty);
      expect(
        ledgerLoosenings(
          base: <String, RuleSnapshot>{},
          head: <String, RuleSnapshot>{'r': closed},
          existedInBase: (String _) => true,
          existsInHead: (String _) => true,
        ),
        isEmpty,
      );
    });
  });

  group('账本', () {
    test('规则与账一一对应，是同一个对象', () {
      final List<RatchetedRule> rules = fushiRules();
      expect(<String>[
        for (final RatchetedRule r in rules) r.ledger.name,
      ], unorderedEquals(<String>[for (final l in fushiLedgers()) l.name]));
      for (final RatchetedRule rule in rules) {
        expect(
          fushiLedgers().any((l) => identical(l, rule.ledger)),
          isTrue,
          reason: rule.name,
        );
        expect(rule.name, rule.ledger.name);
      }
    });

    test('账本目录只用 dart: 库和本目录内的相对 import（基线求值不带任何依赖）', () {
      final Directory dir = Directory(p.join('lib', 'src', 'ledger'));
      final RegExp directive = RegExp(
        r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
        multiLine: true,
      );
      int seen = 0;
      for (final FileSystemEntity e in dir.listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        for (final RegExpMatch m in directive.allMatches(
          e.readAsStringSync(),
        )) {
          seen++;
          final String uri = m[1]!;
          expect(
            uri.startsWith('dart:') ||
                (!uri.contains(':') && !uri.contains('/')),
            isTrue,
            reason: '${e.path}: $uri',
          );
        }
      }
      expect(seen, greaterThan(5), reason: '没扫到 import，判据坏了');
    });

    test('实现层放行与作用域都从账本读', () {
      final RatchetedRule design = NoRawDesignControls();
      expect(design.ledger.appliesTo('fushi/lib/src/a.dart'), isTrue);
      expect(
        design.ledger.appliesTo('packages/fushi_core/lib/a.dart'),
        isFalse,
      );
      expect(
        design.ledger.isUncounted(
          'fushi/lib/src/utils/components/glass/x.dart',
          'Switch',
        ),
        isTrue,
      );
      expect(
        design.ledger.isUncounted(
          'fushi/lib/src/utils/components/glass/x.dart',
          'extends Switch',
        ),
        isTrue,
      );
      expect(
        design.ledger.isUncounted(
          'fushi/lib/src/utils/components/glass/x.dart',
          'SegmentedButton',
        ),
        isFalse,
      );
    });
  });

  group('账本在真实目录上的结构', () {
    late Directory repo;
    setUp(() {
      repo = Directory.systemTemp.createTempSync('fushi_lints_table');
      for (final String file in const <String>[
        'fushi/pubspec.yaml',
        'fushi/lib/src/kit/a.dart',
        'fushi/lib/src/wrap.dart',
        'fushi/lib/src/p',
        'fushi/lib/src/pages/home.dart',
      ]) {
        File(p.join(repo.path, file)).createSync(recursive: true);
      }
    });
    tearDown(() => repo.deleteSync(recursive: true));

    RuleLedger ledger({
      List<String> scope = const <String>['fushi/lib/'],
      List<String> places = const <String>[],
    }) => RuleLedger(
      name: 'fushi_r',
      scope: scope,
      kinds: const <String>{'Switch'},
      allowances: const <Allowance>[],
      uncounted: <String, List<String>>{'Switch': places},
    );

    // 不带规则对象：只看账本自己的结构，「没有规则在用」那一条是预期内的。
    List<String> check(RuleLedger l) => tableProblems(
      repo,
      const <RatchetedRule>[],
      <RuleLedger>[l],
    ).where((String s) => !s.contains('没有规则在用')).toList();

    test('不计数的位置：目录盖住下面全部，文件只盖自己，不做裸前缀匹配', () {
      final RuleLedger l = ledger(
        places: <String>['fushi/lib/src/kit/', 'fushi/lib/src/wrap.dart'],
      );
      expect(check(l), isEmpty);
      expect(l.isUncounted('fushi/lib/src/kit/a.dart', 'Switch'), isTrue);
      expect(l.isUncounted('fushi/lib/src/wrap.dart', 'Switch'), isTrue);
      expect(l.isUncounted('fushi/lib/src/kitchen/a.dart', 'Switch'), isFalse);
      expect(
        l.isUncounted('fushi/lib/src/wrap.dart_pages/home.dart', 'Switch'),
        isFalse,
      );
      expect(l.isUncounted('fushi/lib/src/kit/a.dart', 'Card'), isFalse);
    });

    test('登记一个诱饵前缀盖住整片目录 -> 红，而且它也盖不住', () {
      final RuleLedger decoy = ledger(places: <String>['fushi/lib/src/p']);
      expect(check(decoy), <String>[
        'fushi_r: 不计数的位置必须是以 / 结尾的目录，或一个 .dart 文件的完整路径：'
            'fushi/lib/src/p',
      ]);
      expect(
        decoy.isUncounted('fushi/lib/src/pages/home.dart', 'Switch'),
        isFalse,
      );
    });

    test('不计数的目录 / 文件不存在、把文件写成目录 -> 红', () {
      expect(check(ledger(places: <String>['fushi/lib/src/gone/'])), <String>[
        'fushi_r: 不计数的目录已不存在：fushi/lib/src/gone/',
      ]);
      expect(
        check(ledger(places: <String>['fushi/lib/src/gone.dart'])),
        <String>['fushi_r: 不计数的文件已不存在：fushi/lib/src/gone.dart'],
      );
      expect(
        check(ledger(places: <String>['fushi/lib/src/wrap.dart/'])),
        <String>['fushi_r: 不计数的目录已不存在：fushi/lib/src/wrap.dart/'],
      );
    });

    test('作用域：目录管下面全部、.dart 文件只管自己，裸前缀与不存在的文件 -> 红', () {
      final RuleLedger file = ledger(
        scope: <String>['fushi/lib/src/wrap.dart'],
      );
      expect(check(file), isEmpty);
      expect(file.appliesTo('fushi/lib/src/wrap.dart'), isTrue);
      expect(file.appliesTo('fushi/lib/src/wrap.dart_x/a.dart'), isFalse);
      expect(file.appliesTo('fushi/lib/src/kit/a.dart'), isFalse);
      expect(check(ledger(scope: <String>['fushi/lib/src/p'])), <String>[
        'fushi_r: 作用域必须是以 / 结尾的目录，或一个 .dart 文件的完整路径：'
            'fushi/lib/src/p',
      ]);
      expect(
        check(ledger(scope: <String>['fushi/lib/src/gone.dart'])),
        <String>['fushi_r: 作用域里的文件已不存在：fushi/lib/src/gone.dart'],
      );
    });

    test('作用域前缀不属于任何现存的包（包改名后账本没跟）-> 红', () {
      expect(
        check(
          ledger(scope: <String>['fushi/lib/', 'packages/renamed_away/lib/']),
        ),
        <String>[
          'fushi_r: 作用域前缀不属于任何现存的包：packages/renamed_away/lib/'
              '（包改名 / 挪走了就写新位置，真的删了就删掉这一条）',
        ],
      );
      // 包还在、只是这个子目录还没建（bin/）不算。
      expect(
        check(ledger(scope: <String>['fushi/lib/', 'fushi/bin/'])),
        isEmpty,
      );
    });
  });

  group('analysis_options 里关规则', () {
    final Set<String> codes = pluginCodeNames(fushiRules());
    List<String> check(String yaml) => optionsProblems(
      'packages/fushi_core',
      yaml,
      codeNames: codes,
      isRepoPackage: <String>{'fushi', 'fushi_core', 'fushi_lints'}.contains,
    );
    const String override =
        '  dependency_overrides:\n    analysis_server_plugin:\n      path: ../../third_party/analysis_server_plugin\n';
    const String mounted =
        'plugins:\n  fushi_lints:\n    path: ../fushi_lints\n$override';

    test('诊断名单含每条规则的违规 / 过期 / 在跑与哨兵', () {
      expect(
        codes,
        containsAll(<String>[
          'fushi_no_raw_design_controls',
          'fushi_no_raw_design_controls_stale_allowance',
          'fushi_no_raw_design_controls_active',
          'fushi_pure_dart_package_imports',
          'fushi_lints_loaded',
        ]),
      );
    });

    test('只挂插件、include 第三方包、调别的 lint -> 通过', () {
      expect(
        check('''
include: package:lints/recommended.yaml
analyzer:
  exclude:
    - '**.g.dart'
  errors:
    unused_element: warning
linter:
  rules:
    prefer_single_quotes: true
$mounted'''),
        isEmpty,
      );
    });

    test('plugins 段里用 diagnostics 关规则 -> 红', () {
      final List<String> problems = check('''
plugins:
  fushi_lints:
    path: ../fushi_lints
    diagnostics:
      fushi_pure_dart_package_imports: false
$override''');
      expect(problems, hasLength(2));
      expect(problems.first, contains('只许有 `path`'));
      expect(problems.last, contains('fushi_pure_dart_package_imports'));
    });

    test('analyzer.errors / linter.rules 里点名规则 -> 红（不管值是什么）', () {
      expect(
        check(
          'analyzer:\n  errors:\n'
          '    fushi_no_raw_design_controls: ignore\n$mounted',
        ).single,
        contains('analyzer.errors'),
      );
      expect(
        check(
          'analyzer:\n  errors:\n'
          '    FUSHI_NO_RAW_DESIGN_CONTROLS_STALE_ALLOWANCE: info\n$mounted',
        ),
        hasLength(1),
      );
      expect(
        check(
          'linter:\n  rules:\n'
          '    - fushi_lints/fushi_platform_dirs_via_app_paths\n$mounted',
        ).single,
        contains('linter.rules'),
      );
      expect(
        check('linter:\n  rules:\n    fushi_lints_loaded: false\n$mounted'),
        hasLength(1),
      );
    });

    test('path 指到别处（换一份插件）-> 红', () {
      expect(
        check(
          'plugins:\n  fushi_lints:\n    path: ../fushi_lints_fork\n$override',
        ).single,
        contains('packages/fushi_lints_fork'),
      );
      expect(
        check('plugins:\n  fushi_lints: false\n$override').single,
        contains('path'),
      );
    });

    test('没有 / 指错 / 多带别的依赖覆盖 -> 红（BUG-6161）', () {
      const String bare =
          'plugins:\n  fushi_lints:\n    path: ../fushi_lints\n';
      for (final String yaml in <String>[
        bare,
        '$bare  dependency_overrides:\n    analysis_server_plugin:\n'
            '      path: ../../third_party/other\n',
        '$bare  dependency_overrides:\n    analysis_server_plugin: ^0.3.26\n',
        '$mounted    analyzer:\n      path: ../../third_party/analyzer\n',
      ]) {
        expect(
          check(yaml).single,
          contains('third_party/analysis_server_plugin'),
          reason: yaml,
        );
      }
    });

    test('include 仓库里的文件 -> 红', () {
      expect(
        check('include: ../shared_options.yaml\n$mounted').single,
        contains('include `../shared_options.yaml`'),
      );
      expect(
        check('include: package:fushi_core/options.yaml\n$mounted'),
        hasLength(1),
      );
      expect(
        check('include:\n  - package:lints/core.yaml\n  - other.yaml\n$mounted')
            .single,
        contains('other.yaml'),
      );
    });
  });

  group('ignore 注释', () {
    final List<RatchetedRule> rules = fushiRules();
    final Set<String> codes = pluginCodeNames(rules);
    final Set<String> types = pluginIgnorableTypes(rules);
    List<String> check(String content) => suppressionProblems(
      'fushi/lib/a.dart',
      content,
      codeNames: codes,
      ignorableTypes: types,
    );

    test('插件诊断全是 lint 类型：type=lint 能整批压掉它们', () {
      expect(types, <String>{'lint'});
    });

    test('没有 ignore、或只压别的诊断 -> 通过', () {
      expect(check('void main() {}\n'), isEmpty);
      expect(
        check('''
// ignore_for_file: prefer_single_quotes, lines_longer_than_80_chars
// ignore: implementation_imports
import 'dart:io';
// ignore_for_file: type=hint
// 文档里提到 fushi_no_raw_design_controls 不算。
const String s = '// ignore: fushi_lints/fushi_no_raw_design_controls';
'''),
        isEmpty,
      );
    });

    test('行内 ignore 点名插件诊断 -> 红，带行号', () {
      final List<String> problems = check('''
void f() {
  // ignore: fushi_lints/fushi_no_raw_design_controls
  g();
  h(); // ignore: unused_local_variable, fushi_lints/whatever
}
''');
      expect(problems, hasLength(2));
      expect(problems.first, startsWith('fushi/lib/a.dart:2: '));
      expect(
        problems.first,
        contains('fushi_lints/fushi_no_raw_design_controls'),
      );
      expect(problems.last, startsWith('fushi/lib/a.dart:4: '));
    });

    test('ignore_for_file、不带插件前缀、大小写 -> 红', () {
      expect(
        check(
          '// ignore_for_file: fushi_lints/fushi_platform_dirs_via_app_paths\n',
        ),
        hasLength(1),
      );
      expect(
        check('// ignore_for_file: FUSHI_NO_LEGACY_DESIGN_IMPORT\n').single,
        contains('ignore_for_file'),
      );
      expect(
        check('// ignore: fushi_no_raw_design_controls_stale_allowance\n'),
        hasLength(1),
      );
    });

    test('type=lint 整批压 -> 红', () {
      expect(
        check('// ignore_for_file: type=lint\n').single,
        contains('要压别的 lint 请写出它的名字'),
      );
      expect(check('var x = 1; // ignore: type = LINT\n'), hasLength(1));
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

    const String override =
        '  dependency_overrides:\n    analysis_server_plugin:\n      path: ../../third_party/analysis_server_plugin\n';
    const String mounted =
        'plugins:\n  fushi_lints:\n    path: ../fushi_lints\n$override';
    const String generated = '// GENERATED CODE - DO NOT MODIFY BY HAND\n';
    final List<RatchetedRule> pure = <RatchetedRule>[PureDartPackageImports()];

    MountSurvey check([List<RatchetedRule>? rules]) =>
        surveyMounts(repo, rules ?? pure);

    test('健康：每个挂载点给出探针、生效规则与分析器看得见的文件', () {
      write('fushi/pubspec.yaml', 'name: fushi\n');
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write(
        'packages/fushi_core/analysis_options.yaml',
        "analyzer:\n  exclude:\n    - '**.g.dart'\n$mounted",
      );
      write('packages/fushi_core/lib/a.g.dart', generated);
      write('packages/fushi_core/lib/b.dart', '');
      write('packages/fushi_core/bin/c.dart', '');
      final MountSurvey survey = check();
      expect(survey.problems, isEmpty);
      expect(survey.mountDirs, <String>['packages/fushi_core']);
      expect(survey.probes.single.file, 'packages/fushi_core/bin/c.dart');
      expect(survey.probes.single.applies, <String>[
        PureDartPackageImports.ruleName,
      ]);
      expect(survey.analyzed, <String>[
        'packages/fushi_core/bin/c.dart',
        'packages/fushi_core/lib/b.dart',
      ]);
    });

    test('一个挂载点上每条有文件可管的规则都有探针', () {
      write('fushi/pubspec.yaml', 'name: fushi\n');
      write(
        'fushi/analysis_options.yaml',
        'plugins:\n  fushi_lints:\n    path: ../packages/fushi_lints\n'
            '  dependency_overrides:\n    analysis_server_plugin:\n      path: ../third_party/analysis_server_plugin\n',
      );
      write('fushi/lib/a.dart', '');
      // 只管同步目录的规则（fushi_sync_stage_error_boundary）要有一个文件可管。
      write('fushi/lib/src/sync/s.dart', '');
      // 作用域最窄的规则（控制通道目录）也要有文件可管。
      write('fushi/lib/src/ops/c.dart', '');
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write('packages/fushi_core/analysis_options.yaml', mounted);
      write('packages/fushi_core/lib/b.dart', '');
      final List<RatchetedRule> rules = fushiRules();
      // 作用域只盖一个子目录 / 一个文件的规则：在它的作用域里放一个文件；作用域在别的包里的
      // 规则（只管命令行 / 服务端包的 fushi_exit_code_from_table 等），那个包也挂上插件。
      for (final RatchetedRule rule in rules) {
        final String place = rule.ledger.scope.first;
        final RegExpMatch? package = RegExp(r'^packages/([^/]+)/')
            .firstMatch(place);
        if (package != null) {
          final String root = 'packages/${package.group(1)}';
          write('$root/pubspec.yaml', 'name: ${package.group(1)}\n');
          write('$root/analysis_options.yaml', mounted);
        } else if (!place.startsWith('fushi/')) {
          continue;
        }
        write(place.endsWith('.dart') ? place : '${place}a.dart', '');
      }
      final MountSurvey survey = check(rules);
      expect(survey.problems, isEmpty);
      for (final RatchetedRule rule in rules) {
        expect(
          survey.probes.any((MountProbe m) => m.applies.contains(rule.name)),
          isTrue,
          reason: rule.name,
        );
      }
    });

    test('作用域内的包没挂插件 -> 红', () {
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write('packages/fushi_core/lib/b.dart', '');
      expect(check().problems.single, contains('规则在这里不跑'));
    });

    test('挂了插件但没有任何文件在作用域内 -> 红', () {
      write('packages/fushi_srs/pubspec.yaml', 'name: fushi_srs\n');
      write('packages/fushi_srs/analysis_options.yaml', mounted);
      write('packages/fushi_srs/lib/b.dart', '');
      expect(check().problems.single, contains('没有任何文件'));
    });

    test('lib 下嵌套 analysis_options.yaml / pubspec.yaml -> 红', () {
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write('packages/fushi_core/analysis_options.yaml', mounted);
      write('packages/fushi_core/lib/b.dart', '');
      write('packages/fushi_core/lib/src/analysis_options.yaml', '');
      write('packages/fushi_core/lib/vendored/pubspec.yaml', 'name: v\n');
      final List<String> problems = check().problems;
      expect(problems, hasLength(2));
      expect(problems.first, contains('嵌套的 analysis_options.yaml'));
      expect(problems.last, contains('嵌套的 pubspec.yaml'));
    });

    test('挂载点的 analysis_options 关规则 -> 红（接到 optionsProblems）', () {
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write(
        'packages/fushi_core/analysis_options.yaml',
        'analyzer:\n  errors:\n'
            '    fushi_pure_dart_package_imports: ignore\n$mounted',
      );
      write('packages/fushi_core/lib/b.dart', '');
      expect(check().problems.single, contains('analyzer.errors'));
    });

    test('exclude 挡住作用域内的手写文件 -> 红；生成文件的 exclude 放行并跳过探针', () {
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write(
        'packages/fushi_core/analysis_options.yaml',
        "analyzer:\n  exclude:\n    - '**.g.dart'\n    - lib/src/**\n$mounted",
      );
      write('packages/fushi_core/lib/a.g.dart', generated);
      write('packages/fushi_core/lib/b.dart', '');
      write('packages/fushi_core/lib/src/c.dart', '');
      final MountSurvey survey = check();
      expect(survey.problems.single, contains('exclude `lib/src/**`'));
      expect(survey.probes.single.file, 'packages/fushi_core/lib/b.dart');
    });

    test('手写文件起生成文件的名字 -> 红', () {
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write(
        'packages/fushi_core/analysis_options.yaml',
        "analyzer:\n  exclude:\n    - '**.g.dart'\n$mounted",
      );
      write('packages/fushi_core/lib/b.dart', '');
      write(
        'packages/fushi_core/lib/page.g.dart',
        "import 'package:flutter/material.dart';\n",
      );
      expect(check().problems.single, contains('没有生成标记'));
    });

    test('密钥桩的 exclude 只放行「没有 import、只有 const」的文件', () {
      expect(
        excludeProofFailure(
          ExcludeProof.constantsOnly,
          "// 注释\nconst String kSecret = 'x';\nconst int n = 1;\n",
        ),
        isNull,
      );
      expect(
        excludeProofFailure(
          ExcludeProof.constantsOnly,
          "import 'package:flutter/material.dart';\nconst String k = 'x';\n",
        ),
        isNotNull,
      );
      expect(
        excludeProofFailure(
          ExcludeProof.constantsOnly,
          "const String k = 'x';\nvoid build() {}\n",
        ),
        isNotNull,
      );
      expect(
        excludeProofFailure(
          ExcludeProof.constantsOnly,
          "final String k = 'x';\n",
        ),
        isNotNull,
      );
      expect(
        excludeProofFailure(ExcludeProof.generated, '\n// Generated file.\n'),
        isNull,
      );
    });
    test('coversEveryMount：作用域与真实挂载点对账，漂移两个方向都红', () {
      RuleLedger wide(List<String> scope, {bool every = true}) => RuleLedger(
        name: 'fushi_wide',
        scope: scope,
        kinds: const <String>{'k'},
        allowances: const <Allowance>[],
        coversEveryMount: every,
      );
      const List<String> mounted = <String>['fushi', 'packages/fushi_core'];
      expect(
        everyMountScopeProblems(mounted, <RuleLedger>[
          wide(<String>['packages/fushi_core/', 'fushi/']),
        ]),
        isEmpty,
      );
      final List<String> missing = everyMountScopeProblems(
        mounted,
        <RuleLedger>[
          wide(<String>['fushi/']),
        ],
      );
      expect(missing.single, contains('packages/fushi_core/'));
      final List<String> stale = everyMountScopeProblems(mounted, <RuleLedger>[
        wide(<String>['fushi/', 'packages/fushi_core/', 'packages/gone/']),
      ]);
      expect(stale.single, contains('packages/gone/'));
      // 没声明的规则作用域随便写，不对账。
      expect(
        everyMountScopeProblems(mounted, <RuleLedger>[
          wide(<String>['fushi/lib/'], every: false),
        ]),
        isEmpty,
      );
    });

    test('surveyMounts 把新挂上插件、却不在 coversEveryMount 作用域里的包报出来', () {
      write('fushi/pubspec.yaml', 'name: fushi\n');
      write('packages/fushi_core/pubspec.yaml', 'name: fushi_core\n');
      write('packages/fushi_core/analysis_options.yaml', mounted);
      write('packages/fushi_core/lib/b.dart', '');
      write('packages/fushi_new/pubspec.yaml', 'name: fushi_new\n');
      write('packages/fushi_new/analysis_options.yaml', mounted);
      write('packages/fushi_new/lib/c.dart', '');
      final MountSurvey survey = check();
      expect(survey.mounted, <String>[
        'packages/fushi_core',
        'packages/fushi_new',
      ]);
      expect(
        everyMountScopeProblems(survey.mounted, <RuleLedger>[
          ImportSectionOrder.ledger,
        ]),
        isNotEmpty,
      );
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
    String escaped(String? path) => (path ?? probeFile).replaceAll(r'\', r'\\');
    String loaded({
      String? path,
      String file = 'packages/fushi_core/lib/fushi_core.dart',
      String rules =
          'fushi_no_raw_design_controls,fushi_pure_dart_package_imports',
    }) =>
        'INFO|LINT|FUSHI_LINTS_LOADED|${escaped(path)}|1|1|0|'
        'fushi_lints loaded; file=$file; rules=$rules';
    String active(String rule, {String? path}) =>
        'INFO|LINT|${rule.toUpperCase()}_ACTIVE|${escaped(path)}|1|1|0|'
        'fushi_lints rule active: $rule';
    final String pureActive = active('fushi_pure_dart_package_imports');

    String? check(String output) =>
        sentinelMismatch(parseSentinels(output), probe, probeFile, registered);

    test('消息格式与解析共用同一份常量', () {
      final ProbeReport report = parseSentinels('${loaded()}\n$pureActive')
          .values
          .single;
      expect(report.loaded!.file, probe.file);
      expect(report.loaded!.rules, registered);
      expect(report.active, <String>{'fushi_pure_dart_package_imports'});
      expect(
        FushiLintsLoaded.code.problemMessage,
        contains(FushiLintsLoaded.fileKey),
      );
      expect(
        PureDartPackageImports().activeCode.lowerCaseName,
        'fushi_pure_dart_package_imports$activeCodeSuffix',
      );
      expect(SentinelReport.parse('Unused import'), isNull);
      expect(
        parseSentinels('WARNING|LINT|UNUSED_IMPORT|a.dart|1|1|0|x'),
        isEmpty,
      );
    });

    test('一致 -> 通过', () {
      expect(check('Analyzing...\n${loaded()}\n$pureActive\n'), isNull);
    });

    test('没有哨兵（插件没加载）-> 红，即使 analyze 说 No issues found', () {
      expect(check('No issues found!\n'), contains('插件没有加载'));
    });

    test('别的文件有哨兵不能替这个挂载点作证', () {
      final String other = p.join(Directory.current.path, 'other.dart');
      expect(
        check(
          '${loaded(path: other)}\n'
          '${active('fushi_pure_dart_package_imports', path: other)}',
        ),
        contains('插件没有加载'),
      );
    });

    test('路径换算失效 -> 红', () {
      expect(check(loaded(file: SentinelReport.unresolved)), contains('换算'));
    });

    test('插件加载了，但该生效的规则没有自己报「在跑」（被配置关掉）-> 红', () {
      expect(check(loaded()), contains('规则被配置关掉了'));
    });

    test('不该生效的规则在跑 -> 红', () {
      expect(
        check(
          '${loaded()}\n$pureActive\n'
          '${active('fushi_no_raw_design_controls')}',
        ),
        contains('真的在它上面跑的规则'),
      );
    });

    test('注册表是旧的（跑的不是当前源码）-> 红', () {
      expect(
        check(
          '${loaded(rules: 'fushi_pure_dart_package_imports')}\n$pureActive',
        ),
        contains('不是这份源码'),
      );
    });
  });
}
