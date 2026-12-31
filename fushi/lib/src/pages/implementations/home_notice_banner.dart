/// 首页顶部「一条可关掉的提醒」的共用外壳：更新横幅（[UpdatesDashboardBanner]）与待发卡片
/// 提醒（`HomePendingCardsNotice`）都画它，出现 / 收起动效、三种外观、关闭规则只写一次。
///
/// 外观走 [FushiBannerStyle]：M3E 是色调容器色块、Apple 是分组卡、墨水屏只描边不填色。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart' show FushiTone;
import 'package:fushi/src/utils/fushi_icons.dart';

/// 「关掉的是当前这批」：记下关闭时的总数，之后总数涨上去才再提醒；总数回落时记录跟着
/// 下调，免得下一批被旧的大数字压住。每种提醒一份进程级实例（重启 app 后还有就照常提醒）。
class HomeNoticeDismissal {
  int? _dismissedAt;

  /// 数到新的总数时调用。还没读到总数时不要拿 0 来调：那会把关闭记录清掉。
  void observe(int total) {
    final int? at = _dismissedAt;
    if (at != null && total < at) _dismissedAt = total;
  }

  void dismiss(int total) => _dismissedAt = total;

  bool shows(int total) {
    final int? at = _dismissedAt;
    return total > 0 && (at == null || total > at);
  }

  /// 忘掉关闭记录；各提醒条的 `debugResetDismissed`（只给测试用）转到这里。
  void debugReset() => _dismissedAt = null;
}

/// 提醒条本体。[visible] 为 false 时收成零高度，不占地方。
class HomeNoticeBanner extends StatelessWidget {
  const HomeNoticeBanner({
    super.key,
    required this.id,
    required this.visible,
    required this.count,
    required this.icon,
    required this.title,
    required this.summary,
    required this.onOpen,
    required this.onDismiss,
    this.tone = FushiTone.secondary,
    this.maxLines = 1,
  });

  /// 键前缀：本体 `<id>`、收起态 `<id>-hidden`、关闭钮 `<id>-dismiss`。
  final String id;
  final bool visible;
  final int count;
  final IconData icon;
  final String title;
  final String summary;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;
  final FushiTone tone;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 出现 / 关闭都走尺寸 + 淡入淡出过渡（减弱动态效果 / 墨水屏下零时长）。
    // 下间距挂在**有内容的那一支**上，不在调用方：调用方在构建时还不知道计数
    // （异步），在外面写死一个 SizedBox 会让没有提醒时首页顶部空出一条。
    return FushiAnimatedSize(
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: fushiMotionDuration(context, FushiMotion.short),
        child: visible
            ? Padding(
                key: ValueKey<String>(id),
                padding: EdgeInsets.only(bottom: tokens.spacing.card),
                child: _banner(context, tokens),
              )
            : SizedBox(
                key: ValueKey<String>('$id-hidden'),
                width: double.infinity,
              ),
      ),
    );
  }

  Widget _banner(BuildContext context, FushiDesignTokens tokens) {
    final bool eink = isEinkTheme(context);
    final FushiBannerStyle banner = FushiBannerStyle.of(context, tone);
    return FushiPressScale(
      child: Material(
        color: eink ? Colors.transparent : banner.fill,
        shape: RoundedRectangleBorder(
          borderRadius: banner.radius,
          side: eink
              ? BorderSide(color: tokens.surfaces.outline)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: EdgeInsetsDirectional.only(
              start: tokens.spacing.card,
              end: tokens.spacing.gap / 2,
              top: tokens.spacing.gap / 2,
              bottom: tokens.spacing.gap / 2,
            ),
            child: Row(
              children: <Widget>[
                FushiBadgeControl(
                  label: Text('$count'),
                  child: FushiIcon(
                    icon,
                    size: 20,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                SizedBox(width: tokens.spacing.card),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: <InlineSpan>[
                        TextSpan(
                          text: title,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        TextSpan(text: '  $summary'),
                      ],
                    ),
                    maxLines: maxLines,
                    overflow: TextOverflow.ellipsis,
                    style: tokens.type.metadata.copyWith(color: banner.onFill),
                  ),
                ),
                FushiIconButton(
                  key: ValueKey<String>('$id-dismiss'),
                  tooltip: t.home_updates_dismiss,
                  label: t.home_updates_dismiss,
                  icon: FushiIcons.close,
                  onTap: onDismiss,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
