import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';

/// TODO-959：桌面「数据存储位置」整目录迁移期间的全屏遮罩内容。
///
/// 迁移会 `closeDatabase()`（置 `isInitialised=false`）以释放 Windows 文件锁；若不拦截，
/// 根 widget 会回退到裸 loading（近黑底 + 转圈），搬大库数秒~数分钟被误判死机。本视图给出
/// 明确文案「正在迁移数据，请勿关闭」+ 进度条 + 主题色背景，由 `main.dart` 在 loading 分支
/// **之前**渲染。抽成独立 widget 以便 widget 测试直接断言「不是裸 loading、背景非纯黑」。
class DataRootMigrationView extends StatelessWidget {
  const DataRootMigrationView({
    super.key,
    this.recovering = false,
    this.progress,
    this.background,
    this.failure,
    this.failureHint,
    this.notice,
    this.onRestart,
  });

  /// 启动时正在恢复上次中断的搬移（BUG-6371）：同一块遮罩，标题与说明换成恢复的。
  final bool recovering;

  /// 跨盘复制进度 (已复制文件数, 总文件数)；同盘 rename 瞬时完成不产生进度 → null →
  /// 显示不确定进度条。
  final ({int copied, int total})? progress;

  /// 遮罩背景色。传入 splash 色；为 null 由本视图回退到主题 `surface`（绝不留纯黑/透明）。
  final Color? background;

  /// TODO-1182：迁移失败原因文案。非 null → 本视图切到「失败」态：显示原因 + 可执行建议
  /// （选空目录 / 别选安装目录 / 别选有文件占用的位置）+ 重启按钮，取代进度条。这样即便
  /// 迁移过程中根 widget 树被换掉（设置页 State 已 unmount），用户仍能醒目看到失败原因。
  final String? failure;

  /// 失败态原因下面的灰字建议；null 不显示（建议只对用户自己挑了目标文件夹的失败有用，
  /// 见 `dataRootMigrationFailureHint`）。
  final String? failureHint;

  /// 迁移成功但有要用户看的事：非 null → 完成态（这段文字 + 重启按钮）。[failure] 优先。
  final String? notice;

  /// 用户在失败态 / 完成态点「重启」时触发；由 `main.dart` 注入真正的重启逻辑，测试注入 no-op。
  final VoidCallback? onRestart;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    if (failure case final String reason) {
      return _buildResult(
        context,
        cs,
        icon: FushiIcons.error,
        heroTone: FushiHeroTone.destructive,
        title: t.data_storage_migrate_failed_title,
        cardTone: FushiCardTone.error,
        message: reason,
      );
    }
    if (notice case final String text) {
      return _buildResult(
        context,
        cs,
        icon: FushiIcons.success,
        heroTone: FushiHeroTone.primary,
        title: t.data_storage_migrate_done_title,
        cardTone: FushiCardTone.neutral,
        message: text,
      );
    }
    final ({int copied, int total})? p = progress;
    final double? fraction = p != null && p.total > 0
        ? p.copied / p.total
        : null;
    final FushiTypography type = context.fushiType;
    // 遮罩没有导航，不挂页头：全屏 Scaffold 只承担不透明底色（splash 色 / surface）。
    return Scaffold(
      backgroundColor: background ?? cs.surface,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: FushiEntranceScope(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const FushiStaggeredEntrance(
                    index: 0,
                    child: FushiDialogHeroIcon(
                      icon: FushiIcons.moveFile,
                      tone: FushiHeroTone.primary,
                      size: 96,
                    ),
                  ),
                  const SizedBox(height: 24),
                  FushiStaggeredEntrance(
                    index: 1,
                    child: Text(
                      recovering
                          ? t.data_storage_recovery_title
                          : t.data_storage_migrate_overlay_title,
                      style: type.headlineSmallEmphasized.copyWith(
                        color: cs.onSurface,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: 16),
                  // 进度：总数已知时 Display 大数字百分比 + M3E 波浪进度；同盘
                  // rename 没有进度 → 不定态。
                  FushiStaggeredEntrance(
                    index: 2,
                    child: Column(
                      children: <Widget>[
                        if (fraction != null)
                          Text(
                            '${(fraction * 100).floor()}%',
                            style: type.displaySmallEmphasized.tabular.copyWith(
                              color: cs.primary,
                            ),
                          ),
                        const SizedBox(height: 8),
                        FushiLinearProgressIndicator(
                          value: fraction,
                          minHeight: 8,
                        ),
                        if (p != null && p.total > 0) ...<Widget>[
                          const SizedBox(height: 8),
                          Text(
                            t.data_storage_migrate_overlay_progress(
                              copied: p.copied,
                              total: p.total,
                            ),
                            style: type.bodyMedium.tabular.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  // 「请勿关闭」是这一屏最重要的一句：tonal 警示块。
                  FushiStaggeredEntrance(
                    index: 3,
                    child: FushiInlineNotice(
                      severity: FushiNoticeSeverity.warning,
                      message: recovering
                          ? t.data_storage_recovery_warning
                          : t.data_storage_migrate_overlay_warning,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 结果态全屏视图（TODO-1182 失败态、成功但有提示的完成态共用）：hero + 标题 + 具体内容
  /// 色块 + 可执行建议 + 重启按钮。路径可能很长，内容可选中复制。
  Widget _buildResult(
    BuildContext context,
    ColorScheme cs, {
    required IconData icon,
    required FushiHeroTone heroTone,
    required String title,
    required FushiCardTone cardTone,
    required String message,
  }) {
    final FushiTypography type = context.fushiType;
    return Scaffold(
      backgroundColor: background ?? cs.surface,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: FushiEntranceScope(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  FushiStaggeredEntrance(
                    index: 0,
                    child: Center(
                      child: FushiDialogHeroIcon(
                        icon: icon,
                        tone: heroTone,
                        size: 96,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  FushiStaggeredEntrance(
                    index: 1,
                    child: Text(
                      title,
                      style: type.headlineSmallEmphasized.copyWith(
                        color: cs.onSurface,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FushiStaggeredEntrance(
                    index: 2,
                    child: FushiCard(
                      tone: cardTone,
                      child: FushiSelectableText(
                        message,
                        // 跟卡片实际配对前景（Apple 淡染底时是系统红，
                        // 不是 onErrorContainer）；墨水屏无配对色回落原值。
                        style: type.bodyMedium.copyWith(
                          color:
                              fushiCardToneColors(
                                context,
                                cardTone,
                              )?.onContainer ??
                              (cardTone == FushiCardTone.error
                                  ? cs.onErrorContainer
                                  : cs.onSurface),
                        ),
                      ),
                    ),
                  ),
                  if (failureHint case final String hint) ...<Widget>[
                    const SizedBox(height: 16),
                    FushiStaggeredEntrance(
                      index: 3,
                      child: FushiSelectableText(
                        hint,
                        style: type.bodyMedium.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  FushiStaggeredEntrance(
                    index: 4,
                    child: Center(
                      child: FushiFilledButton.icon(
                        size: FushiButtonSize.m,
                        onPressed: onRestart,
                        icon: const FushiIcon(FushiIcons.restart),
                        label: Text(t.data_storage_migrate_failed_restart),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
