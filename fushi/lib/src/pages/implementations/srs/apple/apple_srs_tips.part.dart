part of '../srs_deck_list_page.dart';

// Apple（Cupertino）复习首页的横幅：一律 TipKit 内联提示（拍板点 3），用
// `liquid_glass_widgets` 1.30 的 [GlassTip.inline]（iOS 27 TipView，用户 2026-12-16
// 「液态玻璃新组件都用」）——左侧强调色图标、标题 + 正文、下面一排库的胶囊动作
// （主选项是 prominent 实心胶囊）。卡面仍与分组卡同一枚 secondaryGroupedBackground
// 实色面（solid 表面，零着色器：横幅是滚动内容层，不是玻璃）。「每日上限改按作答
// 次数计」不带 ✕：必须选一个才算处理完（与 M3E 一致）；Lapis 迁移提醒的「不再提醒」
// 本身就是关闭项——所以库的关闭钮一律关掉，动作也不替调用方自动收起提示（横幅的
// 去留由数据决定）。
// 后台导入任务条（[SrsImportTasksBar]，FushiCard 已有 Apple 分组面）与清除出错提示
// （[SrsScrubErrorNotice]）照用公共件，位置不变（列表最前）。

/// TipKit 提示里的一个动作。
@immutable
class _AppleSrsTipAction {
  const _AppleSrsTipAction({
    required this.label,
    required this.onPressed,
    this.primary = false,
  });

  final String label;
  final VoidCallback onPressed;

  /// 默认项（prominent 胶囊）。
  final bool primary;
}

/// TipKit 式内联提示卡：[GlassTip.inline] 的薄映射。TipKit 的提示必有标题；没有
/// 单独标题的提示（[title] 为 null）把正文放进标题位。
class _AppleSrsTip extends StatelessWidget {
  const _AppleSrsTip({
    super.key,
    required this.icon,
    required this.body,
    this.title,
    this.actions = const <_AppleSrsTipAction>[],
  });

  final IconData icon;
  final String? title;
  final String body;

  final List<_AppleSrsTipAction> actions;

  @override
  Widget build(BuildContext context) {
    final String? heading = title;
    return GlassTip.inline(
      title: heading ?? body,
      message: heading == null ? null : body,
      icon: FushiIcon(icon),
      showCloseButton: false,
      surfaceStyle: GlassSurfaceStyle.solid,
      color: appleColorsOf(context).secondaryGroupedBackground,
      actions: <GlassTipAction>[
        for (final _AppleSrsTipAction a in actions)
          GlassTipAction(
            label: a.label,
            onPressed: a.onPressed,
            isPrimary: a.primary,
            dismissOnTap: false,
          ),
      ],
    );
  }
}

/// Apple 档的横幅列表（与 M3E [_srsDeckBanners] 同参、同 key、同位置：根层列表最前）。
List<Widget> _appleSrsDeckBanners(
  BuildContext context, {
  required SrsDeckListData data,
  required bool showImportTasks,
  required int lapisPending,
  required bool joinProvisional,
  required VoidCallback onMigrateLapis,
  required VoidCallback onDismissLapisReminder,
  required VoidCallback onStarterPacks,
  required VoidCallback onAddFirst,
  required int legacyLimitUnitDecks,
  required VoidCallback onKeepLegacyLimitCards,
  required VoidCallback onAcceptLimitAnswers,
}) {
  return <Widget>[
    if (showImportTasks)
      const SrsImportTasksBar(key: ValueKey<String>('srs-import-tasks')),
    if (legacyLimitUnitDecks > 0)
      _AppleSrsTip(
        key: const ValueKey<String>('srs-limit-unit-notice'),
        icon: FushiIcons.info,
        title: t.srs_limit_unit_notice_title,
        body: t.srs_limit_unit_notice_body(n: legacyLimitUnitDecks),
        actions: <_AppleSrsTipAction>[
          _AppleSrsTipAction(
            label: t.srs_limit_unit_notice_keep_cards,
            onPressed: onKeepLegacyLimitCards,
          ),
          _AppleSrsTipAction(
            label: t.srs_limit_unit_notice_accept,
            onPressed: onAcceptLimitAnswers,
            primary: true,
          ),
        ],
      ),
    if (lapisPending > 0)
      _AppleSrsTip(
        key: const ValueKey<String>('srs-lapis-migration-reminder'),
        icon: FushiIcons.swap,
        title: t.srs_lapis_migration_reminder_title,
        body: t.srs_lapis_migration_entry_summary(n: lapisPending),
        actions: <_AppleSrsTipAction>[
          _AppleSrsTipAction(
            label: t.srs_lapis_migration_reminder_dismiss,
            onPressed: onDismissLapisReminder,
          ),
          _AppleSrsTipAction(
            label: t.srs_lapis_migration_migrate,
            onPressed: onMigrateLapis,
            primary: true,
          ),
        ],
      ),
    if (joinProvisional)
      _AppleSrsTip(
        key: const ValueKey<String>('srs-join-provisional'),
        icon: FushiIcons.cloudSync,
        body: t.srs_sync_join_provisional_hint,
      ),
    if (data.totalCards == 0)
      _AppleSrsTip(
        key: const ValueKey<String>('srs-empty'),
        icon: FushiIcons.ankiCard,
        title: t.srs_empty_title,
        body: t.srs_empty_body,
        actions: <_AppleSrsTipAction>[
          _AppleSrsTipAction(
            label: t.srs_starter_title,
            onPressed: onStarterPacks,
          ),
          _AppleSrsTipAction(
            label: t.srs_empty_action,
            onPressed: onAddFirst,
            primary: true,
          ),
        ],
      ),
  ];
}
