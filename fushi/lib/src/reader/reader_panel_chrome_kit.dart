/// 阅读器面板（导航 / 有声书 / 阅读设置 / 统计）与其它播放器 / 阅读器侧板共用的
/// **唯一一份**视觉组件库——四类侧板是一个整体，页头、页签、进度、卡片、引文卡、
/// 空状态、形状徽标、搜索命中高亮、当前项高亮只在这里定义一次（外壳在
/// `lib/src/reader/reader_desktop_chrome.dart`）。
///
/// 曾有第二份同名组件库 `reader_panel_kit.dart`（BUG-5874），2026-12-06 拍板以本
/// 文件为准合一：旧库独有的多形状徽标（[ReaderShapeBadge]）与命中高亮
/// （[readerHighlightSpans]）、引文卡的上标 / 动作行 / 焦点登记都已并入，旧文件删除；
/// 守卫 `reader_panel_kit_single_source_guard_test.dart` 防止再分叉。
///
/// 两套设计系统：
///  * Material 一律 **M3 Expressive**（用户 2026-10-05：不再区分 MD3 / M3E）：
///    形状对比（大容器 28 / 内卡 20 / 小件 12）、饱和的 container 色块、
///    Emphasized 字阶（页头 titleLarge 加粗、指标用 display 级大数字）、波浪进度、
///    连接式按钮组页签、cookie 形图标底、spring 动效。
///  * Apple 保持 iOS 26 分组列表语汇：卡片圆角 14、分段控件、细线进度、
///    secondaryGroupedBackground 卡面。
///
/// 动效：列表 / 卡片错峰进场用 [readerPanelStagger]（[FushiStaggeredEntrance]），
/// 按压用 [FushiPressScale]；墨水屏 / 减弱动态效果下全部瞬时（共享判据）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiLinearProgressIndicator;
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiActivatableFocusTarget;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/reader/reader_panel_skin.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';

export 'package:fushi/src/reader/reader_panel_skin.dart'
    show ReaderPanelCardTone;

// ── 形状尺度（M3E 形状对比：大容器 / 内卡 / 小件）────────────────────────────

/// 大容器（侧板外壳、sheet）圆角：M3E 28 / Apple 同 28（系统 sheet）。
const double kReaderPanelLargeRadius = 28;

/// 内卡圆角：M3E 20 / Apple 14（[ReaderPanelSkin.cardRadius]）。
double readerPanelCardRadius(BuildContext context) =>
    ReaderPanelSkin.of(context).cardRadius;

/// 小件（行内高亮、chip、按钮底）圆角：M3E 12 / Apple 10
/// （[ReaderPanelSkin.smallRadius]）。
double readerPanelSmallRadius(BuildContext context) =>
    ReaderPanelSkin.of(context).smallRadius;

/// 侧板页头高：侧板 64、底部 sheet 56（约定「页头 56/64」）。
const double kReaderPanelHeaderHeight = 64;
const double kReaderPanelHeaderCompactHeight = 56;

/// 列表项最小高：手机 48、桌面 40（约定）。
double readerPanelRowMinHeight(BuildContext context) =>
    isDesktopPlatform ? 40 : 48;

/// 卡片 / 列表错峰进场：把第 [index] 项包进 [FushiStaggeredEntrance]。调用方
/// 在列表外包 [FushiEntranceScope]（否则窗口常开）。
Widget readerPanelStagger(int index, Widget child) =>
    FushiStaggeredEntrance(index: index, child: child);

// ── 页头 ─────────────────────────────────────────────────────────────────

/// 面板页头：`[cookie 图标底] 标题 / 副标题 … [动作] [×]`。
///
/// M3E：图标落在 primaryContainer 的 9 瓣 cookie 形底上（[ReaderPanelIconBadge]），
/// 标题 titleLarge w800（Emphasized）。Apple：图标是强调色字形、无底，标题
/// title2 粗体，关闭键是灰色圆底 xmark（iOS sheet 关闭键）。
///
/// [title] 变化时（侧板原地换内容）标题交叉淡入（[AnimatedSwitcher]）。
class ReaderPanelHeader extends StatelessWidget {
  const ReaderPanelHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.onClose,
    this.actions = const <Widget>[],
    this.compact = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final VoidCallback? onClose;
  final List<Widget> actions;

  /// 底部 sheet 形态（56 高、上边距收窄）。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String? sub = subtitle?.trim();
    final TextStyle? titleStyle = theme.textTheme.titleLarge?.copyWith(
      fontWeight: ReaderPanelSkin.of(context).headerTitleWeight,
      color: fushiNeutralBlockForeground(context),
      height: 1.15,
    );
    final Widget titleBlock = AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        alignment: AlignmentDirectional.centerStart,
        children: <Widget>[...previous, if (current != null) current],
      ),
      child: Column(
        key: ValueKey<String>('reader_panel_header_$title'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            key: const ValueKey<String>('fushi_side_sheet_title'),
            style: titleStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (sub != null && sub.isNotEmpty)
            Text(
              sub,
              key: const ValueKey<String>('fushi_side_sheet_subtitle'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: fushiNeutralSecondaryForeground(context),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: compact
            ? kReaderPanelHeaderCompactHeight
            : kReaderPanelHeaderHeight,
      ),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(20, compact ? 2 : 10, 8, 6),
        child: Row(
          children: <Widget>[
            if (icon != null) ...<Widget>[
              ReaderPanelIconBadge(
                key: const ValueKey<String>('fushi_side_sheet_icon'),
                icon: icon!,
              ),
              const SizedBox(width: 14),
            ],
            Expanded(child: titleBlock),
            ...actions,
            if (onClose != null)
              Semantics(
                identifier: 'fushi.reader.side_sheet.close',
                // Apple：灰色圆底 xmark（iOS sheet 关闭键）；M3E：标准图标键。
                child: FushiSkinSwitch(
                  material: (BuildContext context) => FushiIconButtonControl(
                    key: const ValueKey<String>('fushi_side_sheet_close'),
                    icon: const FushiIcon(FushiIcons.close),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    onPressed: onClose,
                  ),
                  apple: (BuildContext context) =>
                      FushiIconButtonControl.filledTonal(
                        key: const ValueKey<String>('fushi_side_sheet_close'),
                        icon: const FushiIcon(FushiIcons.close),
                        iconSize: 18,
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).closeButtonTooltip,
                        onPressed: onClose,
                      ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ── 形状徽标 ───────────────────────────────────────────────────────────────

/// M3E 装饰形状（官方 M3E 形状库 [MaterialShapes]，不自绘）。
enum ReaderBadgeShape {
  /// 圆。
  circle,

  /// 4 瓣饼干（Cookie 4）。
  cookie4,

  /// 9 瓣饼干（Cookie 9，边缘细碎起伏；页头 / 空状态图标底）。
  cookie9,

  /// 花瓣（Flower，深起伏 8 瓣）。
  flower,
}

/// [shape] 对应的 [ShapeBorder]。
ShapeBorder readerBadgeShapeBorder(ReaderBadgeShape shape) => switch (shape) {
  ReaderBadgeShape.circle => const CircleBorder(),
  ReaderBadgeShape.cookie4 => MaterialShapeBorder(
    shape: MaterialShapes.cookie4Sided,
  ),
  ReaderBadgeShape.cookie9 => MaterialShapeBorder(
    shape: MaterialShapes.cookie9Sided,
  ),
  ReaderBadgeShape.flower => MaterialShapeBorder(shape: MaterialShapes.flower),
};

/// 形状底的图标徽标：M3E 用 [shape] 装饰形状，Apple 一律圆角方块（圆角 = 边长
/// 1/4，SF Symbols 风格的 tinted 底，[ReaderPanelSkin.badgeBorder]）。[color] /
/// [iconColor] 缺省取强调色 / 强调色上的前景。
class ReaderShapeBadge extends StatelessWidget {
  const ReaderShapeBadge({
    super.key,
    required this.icon,
    this.size = 36,
    this.shape = ReaderBadgeShape.cookie4,
    this.color,
    this.iconColor,
    this.iconSize,
  });

  final IconData icon;
  final double size;
  final ReaderBadgeShape shape;
  final Color? color;
  final Color? iconColor;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final ShapeBorder border = ReaderPanelSkin.of(
      context,
    ).badgeBorder(shape: readerBadgeShapeBorder(shape), size: size);
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: color ?? roles.accent,
          shape: border,
        ),
        child: Center(
          child: FushiIcon(
            icon,
            size: iconSize ?? size * 0.5,
            color: iconColor ?? roles.onAccent,
          ),
        ),
      ),
    );
  }
}

/// 页头 / 空状态的图标底：9 瓣饼干形 [ReaderShapeBadge]，底与字形取
/// [ReaderPanelSkin.badgeIconFill] / [ReaderPanelSkin.badgeIconForeground]
/// （M3E primaryContainer；Apple 强调色淡底圆角方 + 强调色字形）。
class ReaderPanelIconBadge extends StatelessWidget {
  const ReaderPanelIconBadge({super.key, required this.icon, this.size = 40});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    return ReaderShapeBadge(
      icon: icon,
      size: size,
      shape: ReaderBadgeShape.cookie9,
      color: skin.badgeIconFill,
      iconColor: skin.badgeIconForeground,
      iconSize: size * 0.52,
    );
  }
}

// ── 页签 ─────────────────────────────────────────────────────────────────

/// 页签的一项。
@immutable
class ReaderPanelTab<T> {
  const ReaderPanelTab({
    required this.value,
    required this.label,
    this.icon,
    this.key,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Key? key;
}

/// 面板分段页签（约定：四类侧板只用这一种）。M3E = 连接式按钮组（选中段弹成
/// 全胶囊、primary 填充）；Apple = 分段控件。撑满可用宽度。
///
/// 按值受控（[selected] / [onChanged]），不持有也不绑定 [TabController]：带横滑
/// 翻页（[TabBarView]）的调用方自己持有控制器，用 [ListenableBuilder] 把
/// `controller.index` 映射成 [selected]，[onChanged] 里 `animateTo`。
class ReaderPanelTabs<T> extends StatelessWidget {
  const ReaderPanelTabs({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onChanged,
    this.padding = const EdgeInsets.fromLTRB(16, 4, 16, 8),
    this.showIcons,
  });

  final List<ReaderPanelTab<T>> tabs;
  final T selected;
  final ValueChanged<T> onChanged;
  final EdgeInsets padding;

  /// 段内是否带图标；null = 自动（不多于 3 段才带，窄侧板放不下更多）。调用方自己
  /// 保证宽度（如放进可横滑容器）时可强制 true。
  final bool? showIcons;

  @override
  Widget build(BuildContext context) {
    if (tabs.length < 2) return const SizedBox.shrink();
    final bool icons = showIcons ?? tabs.length <= 3;
    return Padding(
      padding: padding,
      child: FushiSegmentedButton<T>(
        key: const ValueKey<String>('reader_panel_tabs'),
        expandedInsets: EdgeInsets.zero,
        showSelectedIcon: false,
        segments: <ButtonSegment<T>>[
          for (final ReaderPanelTab<T> tab in tabs)
            ButtonSegment<T>(
              value: tab.value,
              icon: icons && tab.icon != null
                  ? FushiIcon(tab.icon!, size: 18)
                  : null,
              label: Text(
                tab.label,
                key: tab.key,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        selected: <T>{selected},
        onSelectionChanged: (Set<T> values) {
          if (values.isEmpty) return;
          final T next = values.first;
          if (next != selected) onChanged(next);
        },
      ),
    );
  }
}

// ── 进度 ─────────────────────────────────────────────────────────────────

/// 统一进度表达：M3E 波浪线性进度（全书进度 / 有声书进度）；Apple 4px 细线。
class ReaderPanelProgress extends StatelessWidget {
  const ReaderPanelProgress({
    super.key,
    required this.value,
    this.semanticsLabel,
    this.color,
    this.trackColor,
  });

  /// 0..1；null = 不定态。
  final double? value;
  final String? semanticsLabel;
  final Color? color;

  /// M3E 波浪形态的轨道色；null = secondaryContainer。放在彩色卡面上（如统计面板
  /// 的 tertiaryContainer 阅读位置卡）时须由调用方给一个与卡面拉开对比的轨道，
  /// 否则淡紫轨道融进粉色卡面、只剩一截悬空的波浪。
  final Color? trackColor;

  @override
  Widget build(BuildContext context) {
    return FushiSkinSwitch(
      material: (BuildContext context) {
        if (!isEinkTheme(context)) return _wavy(context);
        final ColorScheme scheme = Theme.of(context).colorScheme;
        return _thinLine(fill: scheme.primary, track: scheme.outlineVariant);
      },
      apple: (BuildContext context) {
        final FushiAppleColors apple = appleColorsOf(context);
        final double? v = value?.clamp(0.0, 1.0);
        return FushiLinearProgressIndicator(
          value: v,
          minHeight: 4,
          color: color ?? apple.accent,
          backgroundColor: apple.tertiaryFill,
          semanticsLabel: semanticsLabel,
          semanticsValue: v == null ? null : '${(v * 100).round()}%',
        );
      },
    );
  }

  /// 墨水屏：4px 细线（取主题色，[color] 覆盖填色）。
  Widget _thinLine({required Color fill, required Color track}) {
    final double? v = value?.clamp(0.0, 1.0);
    return Semantics(
      label: semanticsLabel,
      value: v == null ? null : '${(v * 100).round()}%',
      child: SizedBox(
        height: 4,
        child: ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(2)),
          child: LinearProgressIndicator(
            value: v,
            minHeight: 4,
            color: color ?? fill,
            backgroundColor: track,
          ),
        ),
      ),
    );
  }

  /// M3E：波浪线性进度。
  Widget _wavy(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final double? v = value?.clamp(0.0, 1.0);
    return FushiWavyLinearProgress(
      value: v,
      color: color ?? scheme.primary,
      trackColor: trackColor ?? scheme.secondaryContainer,
      semanticsLabel: semanticsLabel,
      semanticsValue: v == null ? null : '${(v * 100).round()}%',
    );
  }
}

// ── 卡片 ─────────────────────────────────────────────────────────────────

/// 面板卡片（圆角 M3E 20 / Apple 14）。emphasis 在 M3E 下铺 primaryContainer
/// 大色块（不是淡描边），Apple 下仍是分组卡面（iOS 不用彩色卡）。
class ReaderPanelCard extends StatelessWidget {
  const ReaderPanelCard({
    super.key,
    required this.child,
    this.tone = ReaderPanelCardTone.neutral,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
  });

  final Widget child;
  final ReaderPanelCardTone tone;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  /// 该色调下的前景色（卡内文字 / 图标取它）。
  static Color foregroundFor(BuildContext context, ReaderPanelCardTone tone) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return switch (ReaderPanelSkin.of(context).resolveTone(tone)) {
      ReaderPanelCardTone.neutral => FushiRoleColors.of(context).label,
      ReaderPanelCardTone.emphasis => scheme.onPrimaryContainer,
      ReaderPanelCardTone.tertiary => scheme.onTertiaryContainer,
    };
  }

  static Color backgroundFor(BuildContext context, ReaderPanelCardTone tone) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return switch (ReaderPanelSkin.of(context).resolveTone(tone)) {
      ReaderPanelCardTone.neutral => FushiRoleColors.of(context).groupedSurface,
      ReaderPanelCardTone.emphasis => scheme.primaryContainer,
      ReaderPanelCardTone.tertiary => scheme.tertiaryContainer,
    };
  }

  @override
  Widget build(BuildContext context) {
    final double radius = readerPanelCardRadius(context);
    final OutlinedBorder shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(radius)),
      side: isEinkTheme(context)
          ? BorderSide(color: Theme.of(context).colorScheme.outline)
          : BorderSide.none,
    );
    final Widget card = Material(
      color: backgroundFor(context, tone),
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: padding,
          child: DefaultTextStyle.merge(
            style: TextStyle(color: foregroundFor(context, tone)),
            child: IconTheme.merge(
              data: IconThemeData(color: foregroundFor(context, tone)),
              child: child,
            ),
          ),
        ),
      ),
    );
    if (onTap == null) return card;
    return FushiPressScale(child: card);
  }
}

/// 引文卡（收藏 / 书签 / 搜索结果 / 句子共用）：左侧直色条 + 可选上标（章名 /
/// 页码 / 时间）+ 正文（可带搜索命中高亮）+ 次要信息行 + 右下动作。
///
/// [current] = 当前项（[ReaderPanelSkin.quoteCurrentFill] 底 + 色条加粗）。
/// [highlight] 给出 [text] 里的命中区间时正文按 [readerHighlightSpans] 高亮。
/// 整卡可点（[onTap]）带按压回弹；在 FushiFocusRoot 下登记成可激活焦点目标
/// （[focusIdPrefix]），否则由 [InkWell] 自己聚焦。墨水屏加描边。
///
/// 色条用 [Stack] 里上下贴边的 [PositionedDirectional] 画（随卡高伸缩），不用
/// [IntrinsicHeight]：[actions] 里的按钮 / Tooltip / 尺寸动画子树不一定支持固有尺寸
/// 查询。
class ReaderQuoteCard extends StatelessWidget {
  const ReaderQuoteCard({
    super.key,
    required this.text,
    this.highlight,
    this.overline,
    this.note,
    this.meta,
    this.actions = const <Widget>[],
    this.onTap,
    this.railColor,
    this.current = false,
    this.maxLines = 4,
    this.textKey,
    this.focusIdPrefix = 'reader-quote-card',
  });

  final String text;

  /// [text] 里的搜索命中区间（越界 / 空区间不高亮）。
  final TextRange? highlight;

  /// 正文上方的小字上标（章名 / 页码 / 时间戳）。
  final String? overline;

  /// 正文下方用户自己写的备注，全文显示（不截断）。
  final String? note;
  final String? meta;

  /// 次要信息行右侧的动作（播放 / 复制 / 删除……）。
  final List<Widget> actions;
  final VoidCallback? onTap;

  /// 色条颜色；null = 强调色。
  final Color? railColor;
  final bool current;
  final int? maxLines;

  /// 正文 [Text] 的 key（测试 / 焦点定位）。
  final Key? textKey;

  /// FushiFocusRoot 下登记焦点目标用的 id 前缀。
  final String focusIdPrefix;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool eink = isEinkTheme(context);
    final Color bg = current ? skin.quoteCurrentFill : roles.groupedSurface;
    final Color fg = current ? skin.quoteCurrentForeground : roles.label;
    final Color rail = railColor ?? roles.accent;
    final String? over = overline?.trim();
    final String? noteText = note?.trim();
    final String? m = meta?.trim();
    final bool hasMeta = m != null && m.isNotEmpty;
    final TextStyle? bodyStyle = theme.textTheme.bodyMedium?.copyWith(
      color: fg,
      height: 1.5,
    );
    final TextRange? hit = highlight;
    final Widget body = hit == null
        ? Text(
            text,
            key: textKey,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            style: bodyStyle,
          )
        : Text.rich(
            readerHighlightSpans(
              context,
              text: text,
              start: hit.start,
              end: hit.end,
            ),
            key: textKey,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            style: bodyStyle,
          );
    final Widget column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (over != null && over.isNotEmpty) ...<Widget>[
          Text(
            over,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: current ? fg : roles.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
        ],
        body,
        if (noteText != null && noteText.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            noteText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: fg.withValues(alpha: 0.8),
              height: 1.5,
            ),
          ),
        ],
        if (hasMeta || actions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    m ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: fg.withValues(alpha: 0.7),
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
                ...actions,
              ],
            ),
          ),
      ],
    );
    final double railWidth = current ? 6 : 4;
    final Widget content = Stack(
      children: <Widget>[
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            railWidth + 12,
            2,
            0,
            actions.isEmpty ? 2 : 0,
          ),
          child: column,
        ),
        PositionedDirectional(
          key: const ValueKey<String>('reader_quote_card_rail'),
          start: 0,
          top: 0,
          bottom: 0,
          child: AnimatedContainer(
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            width: railWidth,
            decoration: ShapeDecoration(
              color: rail,
              shape: const StadiumBorder(),
            ),
          ),
        ),
      ],
    );
    final bool focusRoot = FushiFocusRoot.maybeControllerOf(context) != null;
    final Widget card = Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(skin.quoteRadius)),
        side: eink
            ? BorderSide(color: theme.colorScheme.outline)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        // FushiFocusRoot 下由登记的焦点目标做唯一停靠点，否则 InkWell 自己可聚焦。
        canRequestFocus: !focusRoot,
        splashFactory: skin.splashFactory,
        highlightColor: skin.highlightColor,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            10,
            10,
            actions.isEmpty ? 8 : 2,
            actions.isEmpty ? 10 : 2,
          ),
          child: content,
        ),
      ),
    );
    final Widget pressable = Semantics(
      selected: current,
      child: FushiPressScale(enabled: onTap != null, child: card),
    );
    if (onTap == null || !focusRoot) return pressable;
    return FushiActivatableFocusTarget(
      focusIdPrefix: focusIdPrefix,
      onTap: onTap!,
      child: pressable,
    );
  }
}

/// 把 [text] 里 [start, end) 的命中段做成高亮 span（[ReaderPanelSkin.highlightHit]：
/// M3E tertiaryContainer 底 + 加粗；Apple 强调色 22% 底 + 加粗）。空区间不高亮，
/// 越界按文本长度截断。
TextSpan readerHighlightSpans(
  BuildContext context, {
  required String text,
  required int start,
  required int end,
}) {
  final int s = start.clamp(0, text.length);
  final int e = end.clamp(s, text.length);
  if (s == e) return TextSpan(text: text);
  final TextStyle hit = ReaderPanelSkin.of(context).highlightHit;
  return TextSpan(
    children: <InlineSpan>[
      TextSpan(text: text.substring(0, s)),
      TextSpan(text: text.substring(s, e), style: hit),
      TextSpan(text: text.substring(e)),
    ],
  );
}

/// 列表行（章节 / 句子 / 资源）：最小高 48 / 40，当前项 = secondaryContainer
/// 胶囊底 + 前置图标（约定「当前项高亮统一」）。
class ReaderPanelListItem extends StatelessWidget {
  const ReaderPanelListItem({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.leadingIcon,
    this.currentIcon = FushiIcons.play,
    this.current = false,
    this.onTap,
    this.titleMaxLines = 2,
    this.indent = 0,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final IconData? leadingIcon;

  /// 当前项的前置图标（非当前项不画，标题对齐留同宽空位时用 [leadingIcon]）。
  final IconData currentIcon;
  final bool current;
  final VoidCallback? onTap;
  final int titleMaxLines;
  final double indent;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    final Color currentBg = skin.listCurrentFill;
    final Color fg = current
        ? skin.listCurrentForeground
        : FushiRoleColors.of(context).label;
    final Color secondary = current
        ? fg.withValues(alpha: 0.78)
        : fushiNeutralSecondaryForeground(context);
    final IconData? icon = current ? currentIcon : leadingIcon;
    final String? sub = subtitle?.trim();
    // 当前项高亮底色补间过渡（当前章 / 当前句切换时不是硬切）；减弱动态与墨水屏
    // 下时长归零。
    return Semantics(
      selected: current,
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(
          end: current ? currentBg : currentBg.withValues(alpha: 0),
        ),
        duration: fushiMotionDuration(context, FushiMotion.medium),
        curve: FushiMotion.standard,
        builder: (BuildContext context, Color? bg, Widget? child) => Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(
              Radius.circular(readerPanelSmallRadius(context) + 4),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: readerPanelRowMinHeight(context),
              ),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(12 + indent, 8, 12, 8),
                child: Row(
                  children: <Widget>[
                    if (icon != null) ...<Widget>[
                      FushiIcon(icon, size: 20, color: fg),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            title,
                            maxLines: titleMaxLines,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: fg,
                              fontWeight: current
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                            ),
                          ),
                          if (sub != null && sub.isNotEmpty)
                            Text(
                              sub,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: secondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (trailing != null) ...<Widget>[
                      const SizedBox(width: 8),
                      DefaultTextStyle.merge(
                        style: TextStyle(color: secondary),
                        child: trailing!,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── 指标 / 空状态 / 分组标题 ─────────────────────────────────────────────

/// Display 级大数字指标（百分比 / 时间）：M3E displaySmall w700 + 小号单位；
/// Apple largeTitle 粗体（同字阶族）。
class ReaderStatNumber extends StatelessWidget {
  const ReaderStatNumber({
    super.key,
    required this.value,
    this.unit,
    this.label,
    this.color,
    this.large = true,
  });

  final String value;
  final String? unit;
  final String? label;
  final Color? color;

  /// false = headlineMedium（并排的次要指标）。
  final bool large;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color fg =
        color ??
        DefaultTextStyle.of(context).style.color ??
        theme.colorScheme.onSurface;
    final TextStyle? numStyle =
        (large ? theme.textTheme.displaySmall : theme.textTheme.headlineMedium)
            ?.copyWith(
              color: fg,
              fontWeight: FontWeight.w700,
              height: 1.0,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text.rich(
          TextSpan(
            children: <InlineSpan>[
              TextSpan(text: value, style: numStyle),
              if (unit != null && unit!.isNotEmpty)
                TextSpan(
                  text: ' ${unit!}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: fg.withValues(alpha: 0.8),
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          maxLines: 1,
        ),
        if (label != null && label!.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            label!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(
              color: fg.withValues(alpha: 0.75),
            ),
          ),
        ],
      ],
    );
  }
}

/// 空状态（图标 + 一句话 + 可选按钮）。
class ReaderPanelEmpty extends StatelessWidget {
  const ReaderPanelEmpty({
    super.key,
    required this.icon,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ReaderPanelIconBadge(icon: icon, size: 56),
          const SizedBox(height: 16),
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: fushiNeutralSecondaryForeground(context),
            ),
          ),
          if (actionLabel != null && onAction != null) ...<Widget>[
            const SizedBox(height: 16),
            FushiFilledButton.tonal(
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}

/// 面板内分组小标题（M3E：primary labelLarge w700；Apple：13 号 secondaryLabel
/// 大写感灰字——取 labelMedium）。右侧 [trailing]（计数 / 查询词等补充）默认
/// labelMedium 三级标签色、等宽数字。
class ReaderPanelSectionLabel extends StatelessWidget {
  const ReaderPanelSectionLabel(
    this.label, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(4, 16, 4, 8),
    this.trailing,
  });

  final String label;
  final EdgeInsets padding;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    final TextStyle? style = skin.sectionLabelStyle?.copyWith(
      fontWeight: skin.sectionLabelWeight,
    );
    return Padding(
      padding: padding,
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label, style: style)),
          if (trailing != null)
            DefaultTextStyle.merge(
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: FushiRoleColors.of(context).tertiaryLabel,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
              child: trailing!,
            ),
        ],
      ),
    );
  }
}
