import 'dart:async';

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/pages/implementations/stat_period_detail_sheet.dart';
import 'package:fushi/src/pages/implementations/stat_range_bar.dart'
    show formatStatRange;
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarProvider;
import 'package:fushi/src/stats/stat_range.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:material_ui/material_ui.dart';

/// 阅读 / 视频 / 游戏三个域统计页共用的生命周期、会话增删改、时段明细弹窗。
/// 各页独有的查询、聚合、图表、列表渲染与「清空统计」的收尾仍保留在各自页面内。
///
/// 与设计系统无关：只管状态与数据，不渲染任何控件。
mixin StatDomainPageMixin<T extends BasePage>
    on BasePageState<T>, MediaVisibilityDependent<T> {
  /// 外部传入的共享范围状态（作为统计中心 tab 嵌入时非空）；为 null 时由本页自建。
  ValueNotifier<StatRangeSelection>? get externalRangeSelection;

  /// 重读数据库并重新聚合整页统计。
  Future<void> reloadStatDomain();

  /// 范围选择变化时的回调（纯内存重算范围派生量，不重查 DB）。
  void onStatRangeChanged();

  /// 首帧 postFrameCallback 触发的初始加载入口。
  void onStatInitialPostFrame();

  late final ValueNotifier<StatRangeSelection> rangeSelection =
      externalRangeSelection ??
      ValueNotifier<StatRangeSelection>(const StatRangeSelection());

  /// 解锁 / 重新上锁 / 上锁标记变了：重读（上锁作品不进统计，[MediaVisibility]）。
  @override
  void onMediaVisibilityChanged() => unawaited(reloadStatDomain());

  /// 登记统计历法监听、范围选择监听与首帧初始加载（在各页 [initState] 中调用）。
  void initStatDomainLifecycle() {
    // 激活配置的统计历法变了（统计设置里改日界 / 周起始日、开复习补写默认 4 点）：
    // 窗口与聚合按新历法整页重来，不停在加载时的历法上。
    ref.listenManual<StatCalendar>(activeStatCalendarProvider, (
      StatCalendar? previous,
      StatCalendar next,
    ) {
      if (previous != next && mounted) unawaited(reloadStatDomain());
    });
    listenTo(rangeSelection, onStatRangeChanged);
    schedulePostFrame((_) => onStatInitialPostFrame());
  }

  /// 释放本页自建的 [rangeSelection]（外部传入时归调用方管理）。
  void disposeStatDomainRange() {
    if (externalRangeSelection == null) rangeSelection.dispose();
  }

  /// 打开所选时间范围的时段明细 sheet；若用户在 sheet 中删过记录则重聚合整页。
  Future<void> openStatRangeDetail(
    StatRange range, {
    required List<StatFact> facts,
    required StatPeriodDetailResolvers resolvers,
  }) async {
    final bool deleted = await showStatPeriodDetailSheet(
      context,
      periodLabel: formatStatRange(range),
      contains: range.contains,
      facts: facts,
      resolvers: resolvers,
    );
    if (deleted && mounted) await reloadStatDomain();
  }

  /// 删一次会话：段写零（同步安全；游戏会话的 galgame_sessions 骨架行同一事务硬删），
  /// 再从 DB 重新聚合。
  Future<void> deleteStatSession(StudySession s) async {
    await deleteStudySession(appModelNoUpdate.database, s);
    if (mounted) await reloadStatDomain();
  }

  /// 改一次会话（日期 / 字数）：走会话编辑的唯一入口（先在 StudyClock 上退役 uid
  /// 再写库），再整页重聚合——改完日期的会话要重新按 gap 归并、重新排序。游戏会话
  /// 另有两处特例（骨架行跟着平移；纯时长会话改字数会新建一条 chars-only 段），
  /// 都在 [applyStudySessionEdit] 里。
  Future<void> editStatSession(StudySession s, StudySessionEdit edit) async {
    await applyStudySessionEdit(appModelNoUpdate.database, s, edit);
    if (mounted) await reloadStatDomain();
  }

  /// 清除这一批会话记录（防呆确认已在按钮里做掉）：只清会话事实，收藏 / 制卡历史 /
  /// 查词计数与游戏库一个都不动（与逐条删同一边界）。
  Future<void> clearStatSessions(List<StudySession> batch) async {
    await deleteStudySessions(appModelNoUpdate.database, batch);
    if (mounted) await reloadStatDomain();
  }
}
