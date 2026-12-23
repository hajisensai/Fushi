// 对账工具：不经分析服务器，直接用 analyzer 解析仓库里规则作用域内的库，跑规则的
// `collect`，按「文件 × kind」打印实际命中数，并与账本的豁免表逐条比较。
//
// 用法（仓库根，或任意目录带 --repo）：
//   dart run packages/fushi_lints/tool/count_sites.dart <规则名|all> [--repo=<根>]
//       [--only=<仓库相对路径前缀>]... [--sites]
//
// 输出：
//   SITE <path>:<line> <kind> [<detail>]   （--sites 时每处命中一行；不吃豁免的总是打印）
//   COUNT <rule> <path> <kind> <found> (ledger <allowed>)
//   DIFF  <rule> <path> <kind> found=<n> ledger=<m>   （账与实际不一致）
// 退出码：账与实际全部一致且没有不吃豁免的命中时 0，否则 1。
//
// 分析插件在整个应用上跑太吃内存（插件进程要解析全部依赖），这个工具只解析作用域
// 里的库，用来算账本应当写多少。
import 'dart:io';

import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type_provider.dart';
import 'package:analyzer/dart/element/type_system.dart';
import 'package:analyzer/error/listener.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/workspace/workspace.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:fushi_lints/src/rules/backup_merge_database_handle.dart';
import 'package:fushi_lints/src/rules/batch_db_writes.dart';
import 'package:fushi_lints/src/rules/episode_session_threading.dart';
import 'package:fushi_lints/src/rules/loop_db_reads.dart';
import 'package:fushi_lints/src/rules/no_dynamic_calls.dart';
import 'package:fushi_lints/src/rules/partial_index_lookup.dart';
import 'package:fushi_lints/src/rules/playback_play_sites.dart';
import 'package:fushi_lints/src/rules/seek_landing_guess.dart';
import 'package:fushi_lints/src/rules/stat_fact_reads_via_service.dart';
import 'package:fushi_lints/src/rules/video_rows_via_intake.dart';
import 'package:path/path.dart' as p;

Map<String, RatchetedRule Function()> _rules =
    <String, RatchetedRule Function()>{
      EpisodeSessionThreadingRule.ruleName: EpisodeSessionThreadingRule.new,
      LoopDbReadsRule.ruleName: LoopDbReadsRule.new,
      NoDynamicCallsRule.ruleName: NoDynamicCallsRule.new,
      PartialIndexLookupRule.ruleName: PartialIndexLookupRule.new,
      PlaybackPlaySitesRule.ruleName: PlaybackPlaySitesRule.new,
      SeekLandingGuessRule.ruleName: SeekLandingGuessRule.new,
      SeekTargetUnwrapRule.ruleName: SeekTargetUnwrapRule.new,
      BackupMergeDatabaseHandleRule.ruleName: BackupMergeDatabaseHandleRule.new,
      StatFactReadsViaService.ruleName: StatFactReadsViaService.new,
      VideoRowsViaIntakeRule.ruleName: VideoRowsViaIntakeRule.new,
      BatchDbWritesRule.ruleName: BatchDbWritesRule.new,
    };

Future<void> main(List<String> args) async {
  final String which = args.firstWhere(
    (String a) => !a.startsWith('--'),
    orElse: () => 'all',
  );
  String repo = Directory.current.path;
  final List<String> only = <String>[];
  bool printSites = false;
  for (final String a in args) {
    if (a.startsWith('--repo=')) repo = a.substring('--repo='.length);
    if (a.startsWith('--only=')) only.add(a.substring('--only='.length));
    if (a == '--sites') printSites = true;
  }
  repo = p.normalize(p.absolute(repo));
  final List<RatchetedRule> rules = <RatchetedRule>[
    for (final MapEntry<String, RatchetedRule Function()> e in _rules.entries)
      if (which == 'all' || which == e.key) e.value(),
  ];
  if (rules.isEmpty) {
    stderr.writeln('unknown rule $which; known: ${_rules.keys.join(', ')}');
    exit(2);
  }

  // 作用域里的全部 .dart 文件，与它们所在的包（分析上下文的根：`fushi/…` → `fushi`，
  // `packages/<包>/…` → `packages/<包>`）。
  final Set<String> files = <String>{};
  final Set<String> roots = <String>{};
  for (final RatchetedRule rule in rules) {
    for (final String place in rule.ledger.scope) {
      final List<String> segments = place.split('/');
      roots.add(
        p.join(
          repo,
          segments.first == 'packages' && segments.length > 1
              ? p.join(segments[0], segments[1])
              : segments.first,
        ),
      );
      final String abs = p.join(repo, place);
      if (place.endsWith('/')) {
        final Directory dir = Directory(abs);
        if (!dir.existsSync()) continue;
        for (final FileSystemEntity e in dir.listSync(recursive: true)) {
          if (e is File && e.path.endsWith('.dart')) {
            files.add(p.normalize(e.path));
          }
        }
      } else if (File(abs).existsSync()) {
        files.add(p.normalize(abs));
      }
    }
  }
  String rel(String abs) => p.relative(abs, from: repo).replaceAll(r'\', '/');
  final List<String> targets = <String>[
    for (final String f in files)
      if (only.isEmpty || only.any((String o) => rel(f).startsWith(o))) f,
  ]..sort();

  final AnalysisContextCollection collection = AnalysisContextCollection(
    includedPaths: roots.toList()..sort(),
    resourceProvider: PhysicalResourceProvider.INSTANCE,
  );
  // rule -> path -> kind -> count
  final Map<String, Map<String, Map<String, int>>> counts =
      <String, Map<String, Map<String, int>>>{};
  int hardSites = 0;
  final Set<String> seenLibraries = <String>{};
  for (final String file in targets) {
    // analysis_options 排除的文件（生成码）没有分析上下文，插件同样不看它。
    if (!collection.contexts.any(
      (AnalysisContext c) => c.contextRoot.isAnalyzed(file),
    )) {
      continue;
    }
    final AnalysisContext ctx = collection.contextFor(file);
    final SomeResolvedUnitResult unitResult = await ctx.currentSession
        .getResolvedUnit(file);
    if (unitResult is! ResolvedUnitResult) continue;
    final SomeResolvedLibraryResult lib = await ctx.currentSession
        .getResolvedLibrary(
          unitResult.libraryElement.firstFragment.source.fullName,
        );
    if (lib is! ResolvedLibraryResult) continue;
    final String libPath = lib.element.firstFragment.source.fullName;
    if (!seenLibraries.add(libPath)) continue;
    final List<RuleContextUnit> units = <RuleContextUnit>[
      for (final ResolvedUnitResult u in lib.units)
        RuleContextUnit(
          file: PhysicalResourceProvider.INSTANCE.getFile(u.path),
          content: u.content,
          diagnosticReporter: DiagnosticReporter(
            DiagnosticListener.nullListener,
            u.libraryFragment.source,
          ),
          unit: u.unit,
        ),
    ];
    for (final ResolvedUnitResult u in lib.units) {
      final String path = rel(u.path);
      if (only.isNotEmpty && !only.any((String o) => path.startsWith(o))) {
        continue;
      }
      // 被排除的 part（生成的 `*.g.dart`）随库一起解析，插件同样不看它。
      if (!ctx.contextRoot.isAnalyzed(u.path)) continue;
      final RuleContextUnit current = units.firstWhere(
        (RuleContextUnit x) => x.file.path == u.path,
      );
      final _Ctx context = _Ctx(
        units,
        current,
        lib.element,
        ctx.contextRoot.workspace.findPackageFor(u.path),
        lib.element.typeProvider,
        lib.element.typeSystem,
      );
      for (final RatchetedRule rule in rules) {
        if (!rule.ledger.appliesTo(path)) continue;
        for (final RuleSite site in rule.collect(u.unit, context)) {
          final int line = u.lineInfo.getLocation(site.node.offset).lineNumber;
          if (!site.allowable) hardSites++;
          if (printSites || !site.allowable) {
            stdout.writeln(
              'SITE $path:$line ${site.kind}'
              '${site.allowable ? '' : ' [not allowable]'} ${site.detail}',
            );
          }
          if (!site.allowable) continue;
          final Map<String, int> byKind =
              (counts[rule.name] ??= <String, Map<String, int>>{})[path] ??=
                  <String, int>{};
          byKind[site.kind] = (byKind[site.kind] ?? 0) + 1;
        }
      }
    }
  }

  int diffs = 0;
  for (final RatchetedRule rule in rules) {
    final Map<String, Map<String, int>> found =
        counts[rule.name] ?? <String, Map<String, int>>{};
    final Map<String, Map<String, int>> ledger = <String, Map<String, int>>{};
    for (final Allowance a in rule.ledger.allowances) {
      if (only.isNotEmpty && !only.any((String o) => a.path.startsWith(o))) {
        continue;
      }
      (ledger[a.path] ??= <String, int>{})[a.kind] = a.count;
    }
    final Set<String> paths = <String>{...found.keys, ...ledger.keys};
    for (final String path in paths.toList()..sort()) {
      final Set<String> kinds = <String>{
        ...?found[path]?.keys,
        ...?ledger[path]?.keys,
      };
      for (final String kind in kinds.toList()..sort()) {
        final int f = found[path]?[kind] ?? 0;
        final int l = ledger[path]?[kind] ?? 0;
        stdout.writeln('COUNT ${rule.name} $path $kind $f (ledger $l)');
        if (f != l) {
          diffs++;
          stdout.writeln('DIFF  ${rule.name} $path $kind found=$f ledger=$l');
        }
      }
    }
  }
  stdout.writeln('SUMMARY diffs=$diffs notAllowable=$hardSites');
  exit(diffs == 0 && hardSites == 0 ? 0 : 1);
}

class _Ctx implements RuleContext {
  _Ctx(
    this.allUnits,
    this.currentUnit,
    this.libraryElement,
    this.package,
    this.typeProvider,
    this.typeSystem,
  );

  @override
  final List<RuleContextUnit> allUnits;

  @override
  final RuleContextUnit currentUnit;

  @override
  final LibraryElement libraryElement;

  @override
  final WorkspacePackage? package;

  @override
  final TypeProvider typeProvider;

  @override
  final TypeSystem typeSystem;

  @override
  RuleContextUnit get definingUnit => allUnits.first;

  @override
  bool get isInLibDir => true;

  @override
  bool get isInTestDirectory => false;

  @override
  bool isFeatureEnabled(Feature feature) =>
      libraryElement.featureSet.isEnabled(feature);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
