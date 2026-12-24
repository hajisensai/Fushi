import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/pages/base_page.dart';
import 'package:fushi/src/pages/implementations/stat_period_detail_sheet.dart';
import 'package:fushi/src/pages/implementations/stat_range_bar.dart'
    show formatStatRange;
import 'package:fushi/src/prefs/pref_providers.dart'
    show activeStatCalendarProvider;
import 'package:fushi/src/stats/stat_range.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:material_ui/material_ui.dart';

/// 阅读 / 视频 / 游戏三个域统计页共用的生命周期、会话增删改、时段明细弹窗与
/// 删除收尾逻辑。各页独有的查询、聚合、图表与列表渲染仍保留在各自页面内。
mixin StatDomainPageMixin<T extends BasePage>
    on BasePageState<T>, MediaVisibilityDependent<T> {
  /// 外部传入的共享范围状态（作为统计中心 tab 嵌入时非空）；为 null 时由本页自建。
  ValueNotifier<StatRangeSelection>? get externalRangeSelection;

  /// 页面是否处于加载态（用于范围变更节流与删除期间禁用动作）。
  bool get statLoading;
  set statLoading(bool value);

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

  /// 删一次会话：段写零（同步安全），再从 DB 重新聚合。
  Future<void> deleteStatSession(StudySession s) async {
    await deleteStudySession(appModelNoUpdate.database, s);
    if (mounted) await reloadStatDomain();
  }

  /// 改一次会话（日期 / 字数）：走会话编辑的唯一入口，再整页重聚合。
  Future<void> editStatSession(StudySession s, StudySessionEdit edit) async {
    await applyStudySessionEdit(appModelNoUpdate.database, s, edit);
    if (mounted) await reloadStatDomain();
  }

  /// 清除这一批会话记录（防呆确认已在按钮里做掉），再整页重聚合。
  Future<void> clearStatSessions(List<StudySession> batch) async {
    await deleteStudySessions(appModelNoUpdate.database, batch);
    if (mounted) await reloadStatDomain();
  }

  /// 删除 / 清空统计的共同收尾：执行期间置加载态，写库抛错记日志不报成功，
  /// 结束后整页重聚合并在成功时弹出提示。
  Future<void> runStatDeletion(
    String logSource,
    Future<void> Function() mutate,
  ) async {
    setState(() => statLoading = true);
    bool succeeded = false;
    try {
      await mutate();
      succeeded = true;
    } catch (e, stack) {
      ErrorLogService.instance.log(logSource, e, stack);
    }
    if (!mounted) return;
    await reloadStatDomain();
    if (succeeded && mounted) {
      FushiToast.show(
        msg: t.stat_cleared_toast,
        severity: ToastSeverity.success,
      );
    }
  }
}
