/// 首页 dashboard 顶部的更新横幅（v101）。
///
/// 只在**有未读**时挂载：没有更新的日子里首页不该多一块常驻空卡。
///
/// 2026-10 首页重设计：从整张列表卡收成一条可关闭的小横幅（首屏让给「继续」
/// 主角卡）。关闭只对**当前这批未读**生效：记下关闭时的总数，之后未读数涨上去
/// （有新更新）才再出现；未读被看掉、总数回落时同步下调记录，免得下一批新更新
/// 被旧的大数字压住。记录只活在本进程（重启 app 后有未读照常提醒）。规则与外观在
/// [HomeNoticeBanner] / [HomeNoticeDismissal]，与待发卡片提醒共用。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/home_notice_banner.dart';
import 'package:fushi/src/pages/implementations/updates_center_open.dart';
import 'package:fushi/src/pages/implementations/updates_center_page.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';

class UpdatesDashboardBanner extends StatefulWidget {
  const UpdatesDashboardBanner({super.key, required this.service});

  final UpdateFeedService service;

  /// 测试复位进程级关闭记录（见 [_UpdatesDashboardBannerState]）。
  @visibleForTesting
  static void debugResetDismissed() =>
      _UpdatesDashboardBannerState._dismissal.debugReset();

  @override
  State<UpdatesDashboardBanner> createState() => _UpdatesDashboardBannerState();
}

class _UpdatesDashboardBannerState extends State<UpdatesDashboardBanner>
    with StateResourceScope<UpdatesDashboardBanner> {
  /// 关闭记录（进程级）。见库注释。
  static final HomeNoticeDismissal _dismissal = HomeNoticeDismissal();

  Map<UpdateFeedKind, int> _counts = const <UpdateFeedKind, int>{};

  @override
  void initState() {
    super.initState();
    // 走 service 的 tableUpdates 信号流，**不是**裸 `select(...).watch()`：drift 的
    // QueryStream 在 dispose 取消时会排一个 Timer.run，widget 测试里「构建再卸载」
    // 的用例会因此全红（BUG-834）。
    ownSubscription(widget.service.watchChanged().listen((_) => _reload()));
    _reload();
  }

  Future<void> _reload() async {
    final Map<UpdateFeedKind, int> counts = await widget.service.unseenCounts();
    if (!mounted) return;
    _dismissal.observe(counts.values.fold<int>(0, (int a, int b) => a + b));
    setState(() => _counts = counts);
  }

  void _dismiss() {
    setState(() => _dismissal.dismiss(_total));
  }

  int get _total => _counts.values.fold<int>(0, (int a, int b) => a + b);

  Future<void> _openCenter() async {
    await openUpdatesCenter(context, widget.service);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final int total = _total;
    return HomeNoticeBanner(
      id: 'updates-banner',
      visible: _dismissal.shows(total),
      count: total,
      icon: FushiIcons.notificationsActive,
      title: t.updates_center_title,
      summary: _summary(),
      onOpen: () => unawaited(_openCenter()),
      onDismiss: _dismiss,
    );
  }

  /// 「番剧新集 3 · 漫画新章 12」——按域列未读数，用户一眼看出是哪类更新。
  String _summary() => <String>[
    for (final UpdateFeedKind kind in UpdateFeedKind.values)
      if ((_counts[kind] ?? 0) > 0)
        '${updateFeedKindLabel(kind)} ${_counts[kind]}',
  ].join(' · ');
}
