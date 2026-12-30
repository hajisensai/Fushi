// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**
// v92 统计域守卫（2026-08-29 根本性重构）。
//
// 数据结构结论：学习时长 / 字数 / 页数只有**一张事实表** `study_segments`，只有
// **一种写法**（按 uid 绝对值 upsert，`FushiDatabase.upsertStudySegment`），只有
// **一个时钟**（`StudyClock`），读取侧只有**一个入口**（`loadStatFacts` → 统一事实面）
// 与**一个窗口定义**（`StatWindow`）。此前同一段学习被并行写进四张 `+=` 投影表、
// 身份用 title、四个页面各算各的窗口——BUG-892 / 1052 / 1085 / 1107 / 1212 / 1350 /
// 1761 / 1762 / 1763 全是这个形状的不同症状。本守卫钉死新结构，防止任何一条回潮：
//
//  ① 本地写入面零直写 legacy 表：`setReadingStatistic` / `setVideoWatchStatistic` /
//     `setReadingHourlyLog` / `setVideoHourlyLog` / `addUnattributedHourlyReadingTime`
//     只允许 `sync/**`（legacy wire 家族的 MAX-union 落地面，app 与引擎两处）调用；
//  ② `upsertStudySegment` 只允许一个写入方：`StudyClock`（fushi_audio）；页面 /
//     galgame hook 不得自己拼段（BUG-2564 起 hook 字数也经 StudyClock）；
//  ③ 页面不得直读统计表 / 活动表做统计（只许经 `loadStatFacts`；「不直读」由 analyzer
//     规则 `fushi_stat_fact_reads_via_service` 报，这里只钉统计页确实经它取数）；
//  ④ 页面不得自己算窗口阈值（`subtract(const Duration(days:` 只许在 StatWindow）；
//  ⑤ 页面不得持有会话累计器（`_sessionReadingMs` / `_sessionCharsRead` /
//     `_sessionStartTime`）；
//  ⑥ 阅读面切屏暂停：三个阅读器 paused/inactive 分支 stop、resumed 分支 start；
//     视频面 inactive **不**停（用户拍板：视频以播放态为准）；
//  ⑦ `StudyClock.stop()` 结构性幂等：清引用在第一个 await 之前；
//  ⑧ 首页每日目标分子与阅读统计页同函数（`studyGoalCharsForDay`，学习域口径）。
//  ⑨ 三个统计页的异步加载 setState 都过 mounted 门（embedded tab 离屏即卸载）。
//  ⑩ 外来段的落地原语 `upsertStudySegmentsIfNewer`（LWW + 墓碑门）只许 sync 域调：
//     同步 / 备份落地与第三方阅读器备份导入（Hoshi Reader）。本地写入面仍只经
//     StudyClock；这条堵的是「页面拿批量 LWW 原语绕开时钟直接拼段」。
//  ⑪ 手动补记的落库入口 `insertManualStudyEntry` 只许引擎的 `saveManualStudyEntry` 调：
//     查重、墓碑提示、来源标识都在那里，绕开就会重复统计或漏进排行榜。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;

import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// ① legacy 表的 OVERWRITE 写入口：只有同步落地面可调。
const List<String> kLegacySyncOnlyWriters = <String>[
  'setReadingStatistic',
  'setVideoWatchStatistic',
  'setReadingHourlyLog',
  'setVideoHourlyLog',
  'raiseReadingStatistics',
  'raiseVideoWatchStatistics',
  'raiseReadingHourlyLogs',
  'raiseVideoHourlyLogs',
];

/// legacy wire 家族的落地面：`sync/**`。
///
/// 这批文件（aggregate_sync_service 等）原本住 `fushi/lib/src/sync/`，随引擎抽取
/// 搬到了 `packages/fushi_engine/lib/sync/`——**是同一批文件、同一条豁免理由**，
/// 所以判据要认两个位置。只认旧路径会让它们在新家变成「违规」（误报）；
/// 而把整个引擎包豁免掉则会放宽原意，所以只放 `sync/` 这一层。
///
/// `fushi_server` 不在豁免内：服务端若直读 legacy 表，本守卫**应该**红。
bool _isSyncDomain(String path) =>
    path.startsWith('lib/src/sync/') ||
    path.startsWith('../packages/fushi_engine/lib/sync/');

/// ⑤ 会话累计器的旧形状。
const List<String> kSessionAccumulatorShapes = <String>[
  '_sessionReadingMs',
  '_sessionCharsRead',
  '_sessionPagesRead',
  '_sessionStartTime',
];

const List<String> kReaderPages = <String>[
  'lib/src/pages/implementations/reader_fushi_page.dart',
  'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
  'lib/src/pages/implementations/reader_pdf_page.dart',
  'lib/src/media/manga/reader/manga_fushi_page.dart',
  'lib/src/media/manga/reader/page/manga_study_session.dart',
];

const List<String> kStatPages = <String>[
  'lib/src/pages/implementations/reading_statistics_page.dart',
  'lib/src/pages/implementations/video_statistics_page.dart',
  'lib/src/pages/implementations/game_statistics_page.dart',
  'lib/src/ops/ctl_settings_routes.dart',
  'lib/src/pages/implementations/home_dashboard_page.dart',
  // 首页小组件网格（2026-11-15）的「今日」格子在 part 文件里读同一个窗口。
  'lib/src/pages/implementations/home_dashboard_widget_cells.part.dart',
  'lib/src/pages/implementations/statistics_center_page.dart',
  'lib/src/pages/implementations/stat_period_detail_sheet.dart',
  'lib/src/pages/implementations/video_stat_aggregates.dart',
  // 游戏首页「今日 / 近 7 天」指标卡：按 StatWindow.lastDayKeys 切事实面游戏日面。
  'lib/src/mining/galgame_home_selection.dart',
  // 游戏详情页「今日」与每日时长柱：按 StatWindow.todayKey / lastDayKeys 取统计日
  // （BUG-5700，与会话行 dateKey 同一语义）。
  'lib/src/pages/implementations/galgame_detail_page.dart',
  'lib/src/pages/implementations/stat_activity.dart',
  'lib/src/pages/implementations/stat_source_totals.dart',
  'lib/src/pages/implementations/activity_feed.dart',
  // 阅读器内统计浮层：今日 / 累计卡按 StatWindow.isToday 切片（BUG-2218 起走统计口径）。
  'lib/src/reader/reader_statistics_sheet.dart',
  // 库页条目右键 / 长按「查看统计」：今日 / 近 7 天 / 近 30 天按 StatWindow 切片。
  'lib/src/pages/implementations/media_item_stats_dialog.dart',
  // 统计历法按值传入后，阅读器 / 漫画 / 视频页的统计浮层与游戏首页在调用点用所用
  // 配置的历法建 StatWindow（拍板 design-widget-profile-stat-window）。
  'lib/src/media/manga/reader/page/manga_statistics_controller.dart',
  'lib/src/pages/implementations/galgame_home_page.dart',
  'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
  'lib/src/pages/implementations/video_fushi/study_stats.part.dart',
  // 桌面 / 安卓小组件快照（#2819）：今日 / 近 7 / 35 天按 StatWindow 切 loadStatFacts，
  // 与首页「今日」卡同口径；属窗口统计消费方，受 ④ 管辖。
  'lib/src/platform/widget_snapshot_source.dart',
  // 小组件快照纯函数：周目标分子按（各配置自己的）StatCalendar.weekStartOf 取本自然周起点
  // （反馈 CjIr9RGSCe），不得自算周窗口。
  'lib/src/platform/widget_snapshot.dart',
  // 副屏伴侣「今日」摘要：今日阅读 / 观看 / 收听按 StatWindow 切 loadStatFacts，与
  // 首页「今日」卡同口径。
  'lib/src/second_screen/companion/companion_main_services.dart',
  // 目标编辑面板：「近 7 天日均」提示按 StatWindow.lastDayKeys 取窗口，与目标分子同口径。
  'lib/src/pages/implementations/study_goal_edit_sheet.dart',
  // 「周从哪天开始」/ 日界经偏好仓库的 statCalendar 按值交给 StatWindow（没有进程级
  // 镜像，拍板 design-widget-profile-stat-window），不自己切窗口。
  'lib/src/models/preferences_repository.dart',
  // 统计范围条的周桶按 StatCalendar.weekStartOf 取周起点（跟「周从哪天开始」）。
  'lib/src/pages/implementations/stat_range_bar.dart',
  // 设置「你的目标」行首进度环：缓存键带窗口的 StatCalendar，分子同目标口径。
  'lib/src/settings/settings_schema_study_goals.dart',
  // 热力图（统计页贡献图 / 复习日历）的列从「周从哪天开始」起：StatCalendar.dayOfWeek /
  // weekStartOfDay，不自己假设周一。
  'lib/src/utils/components/stat_contribution_heatmap.dart',
  'lib/src/pages/implementations/srs_stat_charts.dart',
  // 趋势图的周桶 = StatCalendar.weekStartOf（与「本周」同一个周起始日，不再是 ISO 周）。
  'lib/src/pages/implementations/stat_trends.dart',
];

void main() {
  // 统计写入收敛的核心加载器 stat_facts.dart / study_sessions.dart 都已搬进引擎，
  // 扫描面必须跟过去，否则「绕开唯一写入口」在引擎里不会红。
  const List<String> scanRoots = <String>[
    'lib',
    '../packages/fushi_engine/lib',
    '../packages/fushi_server/lib',
  ];

  List<SourceFile> dartFiles() => <SourceFile>[
    for (final String corpusRoot in scanRoots) ...dartSourcesUnder(corpusRoot),
  ];

  String norm(String path) => p.split(path).join('/');
  String read(String path) => maskComments(File(path).readAsStringSync());

  test('扫描规模哨兵：lib/ 确实被枚举到了', () {
    expectScanScale(
      dartFiles().length,
      what: 'lib/ 下的 .dart',
      atLeast: 1120,
      measured: 1401,
    );
  });

  test('① legacy 表 OVERWRITE 写入口只许 lib/src/sync/ 调（本地写入面零直写）', () {
    final List<String> offenders = <String>[];
    for (final SourceFile f in dartFiles()) {
      final String path = norm(f.path);
      if (_isSyncDomain(path)) continue;
      final String src = f.text;
      for (final String name in kLegacySyncOnlyWriters) {
        if (containsIdentifierCall(src, name, allowNamedConstructor: false)) {
          offenders.add('$path → $name');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'v92 起 reading_statistics / video_watch_statistics / *_hourly_logs '
          '冻结为 legacy，本地写入面只写 study_segments（经 StudyClock）：\n'
          '${offenders.join('\n')}',
    );
  });

  test('② upsertStudySegment 只有一个写入方：StudyClock', () {
    final List<String> offenders = <String>[];
    for (final SourceFile f in dartFiles()) {
      final String path = norm(f.path);
      if (containsIdentifierCall(
        f.text,
        'upsertStudySegment',
        allowNamedConstructor: false,
      )) {
        offenders.add(path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '页面 / 仓库 / galgame hook 不得自己拼段：时长与字数必须经 StudyClock '
          '进同一段同一 uid（BUG-2564：hook 自家攒 500 字才 insert 新 uid，统计页翻几行'
          '后仍是 0），否则又是第二本账：\n${offenders.join('\n')}',
    );
    // fushi_audio 侧：StudyClock 是唯一持有 sink 默认值的地方。
    final String clock = read(
      '../packages/fushi_audio/lib/src/audiobook/study_clock.dart',
    );
    expect(containsIdentifier(clock, 'database.upsertStudySegment'), isTrue);
  });

  test('⑪ insertManualStudyEntry 只有一个调用方：manual_study_entry', () {
    final List<String> callers = <String>[
      for (final SourceFile f in dartFiles())
        if (containsIdentifierCall(
          f.text,
          'insertManualStudyEntry',
          allowNamedConstructor: false,
        ))
          norm(f.path),
    ];
    expect(callers, hasLength(1), reason: callers.join('\n'));
    expect(callers.single, endsWith('/stats/manual_study_entry.dart'));
  });

  test('③ 统计页经统一事实面取数', () {
    // 「不直读统计表」由 analyzer 规则 fushi_stat_fact_reads_via_service 按表报
    // （packages/fushi_lints：统计读取方法 + 直接碰表；账本里是同步 / 导入 / 整库
    // 备份 / 游戏库仓储的存量豁免）；这里只钉正面：
    // 三个统计主入口确实走统一事实面。
    for (final String path in <String>[
      'lib/src/pages/implementations/reading_statistics_page.dart',
      'lib/src/pages/implementations/video_statistics_page.dart',
      'lib/src/pages/implementations/home_dashboard_page.dart',
    ]) {
      expect(
        containsIdentifierCall(read(path), 'loadVisibleStatFacts') ||
            containsIdentifierCall(read(path), 'loadRawStatFacts'),
        isTrue,
        reason:
            '$path 必须经 loadVisibleStatFacts / loadRawStatFacts 取数'
            '（app 侧入口，直接调引擎由 visible_stat_facts_guard_test 判红）',
      );
    }
  });

  test('④a kStatPages 清单自校验：用 StatWindow 的页面必须已登记', () {
    // ④ 是本文件里唯一按**命名清单**扫描的守卫（①②③⑤都 listSync 全树枚举），
    // 所以新增统计页漏登记时，目录枚举守卫整批和按功能域挑的定向测试**结构上都
    // 挑不到它**——统计中心大改造新增的 statistics_center_page /
    // stat_period_detail_sheet 就是这么漏进来的。修法不是「记得手加」，是让漏登记
    // 本身变红：谁用了 StatWindow 谁就在做窗口统计，谁就必须受 ④ 管辖。
    final List<String> unregistered = <String>[];
    for (final SourceFile f in dartFiles()) {
      final String path = norm(f.path);
      // StatWindow 的定义方与它自己的测试语料不在管辖范围内。
      if (path.startsWith('lib/src/stats/')) continue;
      if (!containsIdentifier(f.text, 'StatWindow')) continue;
      if (!kStatPages.contains(path)) unregistered.add(path);
    }
    expect(
      unregistered,
      isEmpty,
      reason:
          '这些文件用了 StatWindow 却没进 kStatPages，④ 的窗口阈值扫描'
          '看不见它们：$unregistered',
    );
  });

  test('④ 窗口阈值只在 StatWindow 定义（近 7 天恰 7 天，不再 8 天）', () {
    // 「昨天」标签之类的 `days: 1` 不是窗口阈值，只盯周 / 月窗口的四个数。
    const List<String> windowShapes = <String>[
      'Duration(days: 6)',
      'Duration(days: 7)',
      'Duration(days: 13)',
      'Duration(days: 14)',
      'Duration(days: 29)',
      'Duration(days: 30)',
    ];
    for (final String path in kStatPages) {
      final String src = read(path);
      for (final String shape in windowShapes) {
        expect(
          src.contains(shape),
          isFalse,
          reason:
              '$path 含 $shape：不得自己算窗口起点——此前四处手算 `now-7d` + '
              '`>=` 让「近 7 天」含 8 天、环比分母却 7 天；只许用 StatWindow',
        );
      }
    }
    final String window = read('lib/src/stats/stat_window.dart');
    expect(
      containsCodeLine(
        window,
        'FushiDatabase.statDateKeyPlusDays(todayKey, -i),',
      ),
      isTrue,
      reason: '近 n 天 = lastDayKeys(n)：含今日恰 n 天（近 7 天起点 = 6 天前）',
    );
    expect(
      containsCodeLine(
        window,
        'monthFromKey = FushiDatabase.statDateKeyPlusDays(today, -29),',
      ),
      isTrue,
    );
    // 本周 = 自然周（从所用配置的周起始日起，与范围条「周」同口径）；上周 = 上周同期
    // （上周首日 .. 今日-7），与本周已过天数同长、不重叠。
    expect(
      containsCodeLine(window, 'weekFromKey = calendar.weekStartOf(today),'),
      isTrue,
    );
    expect(
      containsCodeLine(
        window,
        'prevWeekToKey = FushiDatabase.statDateKeyPlusDays(today, -7),',
      ),
      isTrue,
      reason: '上周窗口与本周不重叠且同长',
    );
  });

  test('⑤ 阅读器页面不再持有任何会话累计器（只有 StudyClock 一本账）', () {
    for (final String path in kReaderPages) {
      final String src = read(path);
      for (final String shape in kSessionAccumulatorShapes) {
        expect(
          containsIdentifier(src, shape),
          isFalse,
          reason:
              '$path 含 $shape：会话累计器是 BUG-1052 / 1107「第二本账被重锚吃掉 / '
              '口径分叉」的根因，v92 起只有 StudyClock 持有累计',
        );
      }
      expect(
        containsIdentifier(src, 'ReadingTimeTracker'),
        isFalse,
        reason: '$path：旧 tracker 已删',
      );
    }
    expect(
      containsCodeLine(
        read('lib/src/pages/implementations/reader_fushi/navigation.part.dart'),
        'ledger: _readLedger,',
      ),
      isTrue,
      reason:
          'EPUB 新读字数经 ReadUnitLedger（翻走即计，经开始方式门落定，'
          'BUG-3100）记进当前段',
    );
    // 漫画的时钟与账本归 MangaStudySession（第 4 批拆漫画页 State）。
    final String manga = read(
      'lib/src/media/manga/reader/page/manga_study_session.dart',
    );
    expect(containsCodeLine(manga, '_clock?.addChars(added.chars)'), isTrue);
    expect(containsCodeLine(manga, '_clock?.addPages(added.pages)'), isTrue);
  });

  test('⑥ 阅读面切屏暂停（paused/inactive stop、resumed start）；视频面 inactive 在播不停', () {
    for (final String path in <String>[
      'lib/src/pages/implementations/reader_fushi_page.dart',
      'lib/src/pages/implementations/reader_pdf_page.dart',
      'lib/src/media/manga/reader/manga_fushi_page.dart',
    ]) {
      final FunctionBody body = DartSource.file(
        path,
      ).body('didChangeAppLifecycleState');
      String branch(String condition) => nodesOf<IfStatement>(body)
          .singleWhere(
            (IfStatement statement) =>
                sameCode(statement.expression.toSource(), condition),
          )
          .thenStatement
          .toSource();
      final String bg = branch(
        'state == AppLifecycleState.paused || state == AppLifecycleState.inactive',
      );
      final String fg = branch('state == AppLifecycleState.resumed');
      // 三个阅读面的 start / stop 决策都收敛到统一判据：EPUB 是 BUG-2209 的
      // studyClockMayRun（生命周期分支只经 ReaderStudyClockController 置旗再按判据对齐）；漫画 / PDF
      // 自 BUG-3994 起共用 StudyClockRunGate（「生命周期 + 被路由盖住」，回前台时仍被
      // 盖住就不续表，行为由 study_clock_run_gate_test 钉）。
      final bool novel = path.endsWith('reader_fushi_page.dart');
      expect(
        novel
            ? bg.contains('_studyClock.setLifecycleStopped(true);')
            : bg.contains('_studyClockGate.setLifecycleStopped(true);') ||
                  bg.contains('_study.setLifecycleStopped(true);'),
        isTrue,
        reason: '$path：失焦 / 进后台必须停表（切屏自动暂停，用户拍板只对阅读面）',
      );
      expect(
        novel
            ? fg.contains('_studyClock.setLifecycleStopped(false);')
            : fg.contains('_studyClockGate.setLifecycleStopped(false);') ||
                  fg.contains('_study.setLifecycleStopped(false);'),
        isTrue,
        reason: '$path：回前台重启（后台段靠停表丢弃，不靠重锚）',
      );
    }
    final FunctionBody video = DartSource.file(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).body('didChangeAppLifecycleState');
    final List<SwitchMember> members = nodesOf<SwitchStatement>(video)
        .singleWhere(
          (SwitchStatement node) => node.expression.toSource() == 'state',
        )
        .members;
    String lifecycleCase(String name) {
      int i = members.indexWhere(
        (SwitchMember member) => normalizeCode(
          member.toSource(),
        ).startsWith('caseAppLifecycleState.$name:'),
      );
      expect(i, isNonNegative, reason: name);
      while (i < members.length && members[i].statements.isEmpty) {
        i++;
      }
      return members[i].statements
          .map((Statement stmt) => stmt.toSource())
          .join('\n');
    }

    final String videoInactive = lifecycleCase('inactive');
    expect(
      videoInactive.contains('_watchTracker?.stop()'),
      isFalse,
      reason: '视频切走仍在播就照常计时（用户拍板）：inactive 不得停采样 / 停表',
    );
    // 2026-11-07 起视频面也走 StudyClockRunGate：失焦只喂「失焦」，由门按「仍在播放
    // 才计」裁决（studyClockGateMayRun 的 unfocused + playing）。
    expect(
      videoInactive.contains('_studyClockGate.setUnfocused(true);'),
      isTrue,
      reason: '视频失焦必须喂计时门（停着就停表、在播照计）',
    );
    final String videoBg = lifecycleCase('paused');
    expect(
      videoBg.contains('_watchTracker?.stop()') &&
          videoBg.contains('_studyClockGate.setLifecycleStopped(true);'),
      isTrue,
      reason: '真后台 / 熄屏才停',
    );
    final String videoFg = lifecycleCase('resumed');
    expect(
      videoFg.contains('_studyClockGate.setUnfocused(false);') &&
          videoFg.contains('_studyClockGate.setLifecycleStopped(false);'),
      isTrue,
      reason: '回前台经计时门续表（仍被盖住 / 手动暂停就不续）',
    );
  });

  test('⑦ StudyClock.stop() 结构性幂等：清引用在第一个 await 之前', () {
    final String clock = read(
      '../packages/fushi_audio/lib/src/audiobook/study_clock.dart',
    );
    final String body = DartSource(clock).bodyCode('stop', owner: 'StudyClock');
    final int clearOpen = body.indexOf('_open = null;');
    final int clearTimer = body.indexOf('_timer = null;');
    final int firstAwait = body.indexOf('await ');
    expect(clearOpen, greaterThanOrEqualTo(0));
    expect(clearTimer, greaterThanOrEqualTo(0));
    expect(
      firstAwait,
      greaterThan(clearOpen),
      reason:
          '旧 VideoWatchTracker.stop 在 await 之后才清零累计器：dispose 与进程退出'
          '并发各写一条活动行（时长翻倍）。清引用必须在任何 await 之前',
    );
    expect(firstAwait, greaterThan(clearTimer));
    expect(body.contains('+='), isFalse, reason: 'stop 不做任何累加');
    // 唯一写法：绝对值 upsert（写侧没有 +=）。
    final String write = DartSource(
      clock,
    ).bodyCode('_write', owner: 'StudyClock');
    expect(
      write.contains('insertOnConflictUpdate') || write.contains('_sink('),
      isTrue,
    );
    expect(write.contains('+='), isFalse);
  });

  test('⑧ 首页每日目标分子与阅读统计页同函数', () {
    for (final String path in <String>[
      'lib/src/pages/implementations/home_dashboard_page.dart',
      'lib/src/pages/implementations/reading_statistics_page.dart',
    ]) {
      expect(
        containsIdentifierCall(read(path), 'studyGoalCharsForDay'),
        isTrue,
        reason:
            '$path：目标分子必须走 studyGoalCharsForDay（学习域：书 + 字幕 + '
            '游戏 hook，BUG-1993），首页与统计页各自手搓求和迟早再对不上',
      );
    }
    // 光钉函数名不够：v92 时域是写死在函数体里的 `f.isBook`，所以「同函数」自动
    // 等价于「同口径」；BUG-1993 把域上移成调用方传的行集之后，两页传不同切片
    // 照样能让守卫全绿。而 reading_statistics_page 本来就有两处调用（阅读域
    // _bookFacts 供 CPH、学习域 _dailyFacts 供目标），文件级 contains 分辨不出
    // 目标分子用的是哪一处——必须把**目标分子那一处的实参**一起钉死。
    // 目标记录化（每条目标自带周期 / 语言）之后，目标分子统一走
    // computeStudyGoals：全部语言的分子来自 buildStudyImmersionInput(日面)，按
    // 语言的分子来自 buildStudyGoalsInput(daily: 日面) 内部的语言过滤——两处
    // 实参都钉死完整日面，换成任何单域切片都会让 BUG-1993 原地复发。
    // 实参按「去空白后的代码」比对：dart format 会把带命名参数的调用折成多行，
    // 逐行子串匹配会因排版而误红。
    String code(String path) => read(path).replaceAll(RegExp(r'\s+'), '');
    const String home =
        'lib/src/pages/implementations/home_dashboard_page.dart';
    const String homeCells =
        'lib/src/pages/implementations/home_dashboard_widget_cells.part.dart';
    const String stats =
        'lib/src/pages/implementations/reading_statistics_page.dart';
    final Map<String, String> pins = <String, String>{
      // 首页「今日」格的今日字数：完整日面 _dailyRows（书 ∪ 视频 ∪ 游戏，不含上锁
      // 作品）；目标分子是同三域的 _goalDailyRows（目标不列作品，按全量算，BUG-6381）。
      // 「今日」格画在首页的 part 文件里，吃按日面身份记住的合计。
      '$home#today': 'chars:studyGoalCharsForDay(_dailyRows,todayKey)',
      '$homeCells#today': 'finalinttodayChars=_todayTotals.chars;',
      '$homeCells#todayTime':
          '_todayTimeText()=>formatStatTime(_todayTotals.ms);',
      // 目标分子与柱条共用按日面身份记住的那一份（_studyImmersion）。
      '$home#immersion':
          'WidgetImmersionInputget_studyImmersion=>_immersionMemo.get(_goalDayDeps,'
          '()=>buildStudyImmersionInput(_goalDailyRows,_statWindow),)',
      '$home#goals': 'goals:input,immersion:_studyImmersion,day:',
      '$home#languages': 'daily:_goalDailyRows,',
      '$home#rows':
          '_studyRowsOf(StatFactsfacts)=><StatFact>[...facts.dailyBooks,'
          '...facts.dailyVideos,...facts.dailyGames,]',
      '$home#ring': 'studyGoalCharsForDay(_goalDailyRows,_statWindow.todayKey)',
      // 统计页目标分子同样是完整日面 _dailyFacts，与首页同口径。
      stats: '_todayStudyChars=studyGoalCharsForDay(_dailyFacts,w.todayKey)',
      '$stats#immersion': 'immersion:buildStudyImmersionInput(_dailyFacts,w)',
      '$stats#languages': 'daily:_dailyFacts,',
    };
    pins.forEach((String key, String needle) {
      final String path = key.split('#').first;
      expect(
        code(path).contains(needle),
        isTrue,
        reason: '$path：目标分子必须是 `$needle`（完整日面）',
      );
    });
  });

  test('⑨ 三个统计页的异步加载 setState 都过 mounted 门（embedded tab 离屏即卸载）', () {
    // 统计中心把三页塞进 TabBarView，没有 keepAlive——离屏即 unmount。
    // 「点开 tab → loadStatFacts 还在查 → 切到另一个 tab」是一秒可复现的常规
    // 操作，而三页的加载函数在首帧 postFrameCallback 与多次 await 之后各有一处
    // setState。改造前它们是独立路由，要在几百毫秒的查询窗口里按返回键才撞得上，
    // 所以裸 setState 存量地活了很久；tab 化把可达性放大了两个数量级。
    // 三页曾经不一致（只有 game 页有门），这里把三页一起钉住。
    const Map<String, String> loaders = <String, String>{
      'lib/src/pages/implementations/reading_statistics_page.dart':
          '_syncAndLoad',
      'lib/src/pages/implementations/video_statistics_page.dart':
          '_syncAndLoad',
      'lib/src/pages/implementations/game_statistics_page.dart': '_load',
    };
    loaders.forEach((String path, String signature) {
      final String body = DartSource.file(path).bodyCode(signature);
      expect(
        containsCodeLine(body, 'if (!mounted) return;'),
        isTrue,
        reason:
            '$path：加载入口首帧由 postFrameCallback 触发，State 可能已 dispose，'
            '第一处 setState 前必须过 mounted 门',
      );
    });
    // 收尾那处 setState 在多次 await 之后，裸调即 use-after-dispose。
    for (final String path in loaders.keys) {
      final String src = read(path);
      expect(
        containsCodeLine(src, 'setState(() => _loading = false);') &&
            !containsCodeLine(
              src,
              'if (mounted) setState(() => _loading = false);',
            ),
        isFalse,
        reason:
            '$path：await 之后的收尾 setState 必须写成 '
            '`if (mounted) setState(() => _loading = false);`',
      );
    }
  });

  test('⑩ upsertStudySegmentsIfNewer（外来段落地）只许 sync 域调', () {
    final List<String> offenders = <String>[];
    final List<String> callers = <String>[];
    for (final SourceFile f in dartFiles()) {
      final String path = norm(f.path);
      if (!containsIdentifierCall(
        f.text,
        'upsertStudySegmentsIfNewer',
        allowNamedConstructor: false,
      )) {
        continue;
      }
      (_isSyncDomain(path) ? callers : offenders).add(path);
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '批量 LWW 落地原语只给「不是本机时钟产出的段」用（同步 / 备份 / 第三方'
          '备份导入）；本地写入面必须经 StudyClock：\n${offenders.join('\n')}',
    );
    // 正向：两条合法落地面确实走它——守卫不是在空转。
    expect(
      callers,
      containsAll(<String>[
        '../packages/fushi_engine/lib/sync/aggregate_sync_service.dart',
        'lib/src/sync/external_reader_import/external_reader_import_service.dart',
      ]),
    );
  });

  test('legacy 累加 DAO 已从 DB 层彻底删除（编译层守卫的文本镜像）', () {
    final String core = File(
      '../packages/fushi_core/lib/src/database/database_statistics.part.dart',
    ).readAsStringSync();
    for (final String name in <String>[
      'addReadingStatistic',
      'addHourlyReadingTime',
      'addVideoWatchStatistic',
      'addVideoHourlyWatchTime',
      'recordReadingSession',
      'recordWatchFlush',
    ]) {
      expect(
        RegExp('Future<void> $name\\(').hasMatch(core),
        isFalse,
        reason: '$name 是 += 投影写入口，v92 起不得复活',
      );
    }
  });
}
