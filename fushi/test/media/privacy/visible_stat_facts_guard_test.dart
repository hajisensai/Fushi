// tests-for-changes: fushi/lib/**
// BUG-6381：app 侧读统计事实默认就是去掉上锁作品的那一份。
//
// 引擎的 `loadStatFacts` / `loadStatRecency` / `StatFactsService` 给的是全量；`lib/` 里
// 只有 `visible_stat_facts.dart` 可以碰它们，其余一律 `loadVisibleStatFacts` /
// `loadVisibleStatRecency`。要全量的走 `loadRawStatFacts(use:)`，并在 [_rawReads] 登记。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/scan_scale.dart';
import '../../helpers/source_corpus.dart';
import '../../helpers/source_guard.dart';

const String _entry = 'lib/src/media/privacy/visible_stat_facts.dart';

/// 允许的未过滤读取：文件 → 用途。加一行前先确认结果不会把上锁作品的标题或数值
/// 放上屏、写进文件或发给别的程序。
const Map<String, String> _rawReads = <String, String>{
  // 学习目标的分子：不列作品，按全量算。首页与小组件同一次读出全量，上屏的部分再经
  // `visibleStatFacts` 过滤（行为测试见 media_lock_stat_outlets_test 与首页测试）。
  'lib/src/pages/implementations/home_dashboard_page.dart': 'studyGoals',
  'lib/src/platform/widget_snapshot_source.dart': 'studyGoals',
  'lib/src/pages/implementations/reading_statistics_page.dart': 'studyGoals',
  'lib/src/pages/implementations/study_goal_edit_sheet.dart': 'studyGoals',
  'lib/src/settings/settings_schema_study_goals.dart': 'studyGoals',
  'lib/src/stats/study_goal_book_completions.dart': 'studyGoals',
  // 用户正开着的那一部作品。
  'lib/src/media/manga/reader/page/manga_statistics_controller.dart':
      'openedWork',
  'lib/src/pages/implementations/reader_fushi/chrome.part.dart': 'openedWork',
  'lib/src/pages/implementations/video_fushi/study_stats.part.dart':
      'openedWork',
  // 撤销最近一次学习：按 uid 改写真实会话。
  'lib/src/media/library_progress_reset.dart': 'sessionWrite',
};

/// `StatFactsService` 上不交出事实的两个用法：内存压力放缓存、撤销登记只问有无。
final RegExp _factlessService = RegExp(
  r'StatFactsService\s*\.\s*releaseAllCached\b|'
  r'StatFactsService\s*\.\s*of\s*\([^)]*\)\s*\.\s*hasRecordedVideoWatch\b|'
  r'show\s+StatFactsService\s*;',
);

List<String> _violations(String path, String source) {
  final String code = maskComments(source);
  return <String>[
    for (final String name in <String>['loadStatFacts', 'loadStatRecency'])
      if (containsIdentifier(code, name)) '$path → $name',
    if (containsIdentifier(
      code.replaceAll(_factlessService, ''),
      'StatFactsService',
    ))
      '$path → StatFactsService',
  ];
}

void main() {
  final List<SourceFile> files = dartSourcesUnder('lib');

  test('lib/ 里只有唯一入口直接碰引擎的统计事实读口', () {
    expectScanScale(
      files.length,
      what: 'lib/ 下的 .dart',
      atLeast: 1120,
      measured: 1401,
    );
    expect(
      <String>[
        for (final SourceFile f in files)
          if (f.path != _entry) ..._violations(f.path, f.text),
      ],
      isEmpty,
      reason:
          '这些读口给的是含上锁作品的全量：展示 / 导出 / 控制通道改用 loadVisibleStatFacts / '
          'loadVisibleStatRecency，确要全量的用 loadRawStatFacts 并登记用途',
    );
    expect(
      _violations(_entry, files.singleWhere((f) => f.path == _entry).text),
      hasLength(2),
      reason: '判据自检：入口自己确实在调引擎读口',
    );
  });

  test('判据抓得住调用、tear-off 与绕道服务，放过不交出事实的用法', () {
    expect(_violations('a', 'final x = await loadStatFacts(db);'), isNotEmpty);
    expect(_violations('a', 'final f = loadStatRecency;'), isNotEmpty);
    expect(_violations('a', 'StatFactsService.of(db).load();'), isNotEmpty);
    expect(_violations('a', '// loadStatFacts(db)'), isEmpty);
    expect(_violations('a', 'loadVisibleStatFacts(db);'), isEmpty);
    expect(_violations('a', 'StatFactsService.releaseAllCached();'), isEmpty);
  });

  test('未过滤的读取都登记了用途，登记的都还在', () {
    final Map<String, String> found = <String, String>{};
    for (final SourceFile f in files) {
      if (f.path == _entry) continue;
      if (!containsIdentifier(f.text, 'loadRawStatFacts')) continue;
      final Set<String> uses = <String>{
        for (final CompilationUnit unit in DartSource(f.text).units)
          for (final Expression call in callsNamed(unit, 'loadRawStatFacts'))
            switch (namedArgumentOf(call, 'use')) {
              PrefixedIdentifier(
                prefix: SimpleIdentifier(name: 'StatRawUse'),
                :final SimpleIdentifier identifier,
              ) =>
                identifier.name,
              final Expression? other => fail(
                '${f.path}：用途要写成 StatRawUse 字面量，现在是 $other',
              ),
            },
      };
      expect(uses, isNotEmpty, reason: '${f.path}：只许直接调用，不许传函数本身');
      found[f.path] = uses.join(',');
    }
    expect(found, _rawReads);
  });
}
