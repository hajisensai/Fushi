import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart'
    show FushiJumpProgressMarks;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/reader/reader_panel_skin.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 阅读器「导航」侧板（目录 / 收藏 / 搜索）的专用视觉件。共享件（页签、进度条、
/// 引文卡、空状态、形状徽标）在 `reader_panel_chrome_kit.dart`。

/// 目录项的层级：`depth >= 2` 的旧口径（深度 2 起是子节）与 `parent` 链两套
/// 来源取其一——真实 EPUB 经 `flattenTtuTocEntries` 压平后 depth 恒为 0，层级
/// 只活在 `parent` 上（父项标签），所以按「最近一条标签等于 parent 的前序项」
/// 往上数。父项不在目录里（href 解析不到被跳过）时按顶层处理，不会被折叠藏掉。
///
/// 返回与 [toc] 等长的层级表（0 = 顶层）以及每项的父项下标（无则 -1）。
({List<int> levels, List<int> parents}) readerTocHierarchy(
  List<TtuTocEntry> toc,
) {
  final List<int> levels = List<int>.filled(toc.length, 0);
  final List<int> parents = List<int>.filled(toc.length, -1);
  final Map<String, int> lastByLabel = <String, int>{};
  for (int i = 0; i < toc.length; i++) {
    final TtuTocEntry e = toc[i];
    if (e.depth >= 2) {
      levels[i] = e.depth - 1;
      // 旧口径：向前找第一条更浅的项当父项。
      for (int j = i - 1; j >= 0; j--) {
        if (levels[j] < levels[i]) {
          parents[i] = j;
          break;
        }
      }
    } else if (e.parent != null && lastByLabel.containsKey(e.parent)) {
      final int p = lastByLabel[e.parent]!;
      parents[i] = p;
      levels[i] = levels[p] + 1;
    }
    lastByLabel[e.label] = i;
  }
  return (levels: levels, parents: parents);
}

/// 目录行相对阅读位置的状态。
enum ReaderTocRowState {
  /// 当前位置之前（已读）：文字淡化。
  read,

  /// 当前章：强调色块 + 形状底图标。
  current,

  /// 还没读到。
  unread,
}

/// 面板可用高度低于它时进度 hero 收成单行（底部 sheet 半屏档）。
const double kReaderNavCompactHeroBelow = 560;

/// 目录行最小高：触屏 48 / 桌面 44。
double readerTocRowMinHeight() => isDesktopPlatform ? 44 : 48;

/// 每级缩进。
const double kReaderTocIndent = 18;

/// 目录一行：层级缩进 + 引导线、当前章色块 + 形状图标、已读淡化、可折叠父项
/// 的旋转箭头。标题最多 4 行再省略（长章节名在手机上要能读全，TODO-1055）。
class ReaderTocRow extends StatelessWidget {
  const ReaderTocRow({
    required this.title,
    this.level = 0,
    this.header = false,
    this.state = ReaderTocRowState.unread,
    this.foldable = false,
    this.expanded = false,
    this.onToggleExpanded,
    this.foldKey,
    this.onTap,
    super.key,
  });

  final String title;
  final int level;
  final bool header;
  final ReaderTocRowState state;
  final bool foldable;
  final bool expanded;
  final VoidCallback? onToggleExpanded;
  final Key? foldKey;
  final VoidCallback? onTap;

  /// 章节名最多显示行数（再长才省略）。
  static const int titleMaxLines = 4;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool eink = isEinkTheme(context);
    final _TocRowStyle style = _TocRowStyle.of(context);
    final ReaderPanelSkin skin = ReaderPanelSkin.of(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final bool current = state == ReaderTocRowState.current;
    final double indent = level * kReaderTocIndent;

    if (header) {
      return Padding(
        padding: EdgeInsetsDirectional.only(
          start: 12 + indent,
          end: 12,
          top: 16,
          bottom: 6,
        ),
        child: Text(
          title,
          style: theme.textTheme.labelLarge?.copyWith(
            color: style.headerColor,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    final Color titleColor = current
        ? style.currentTitle
        : state == ReaderTocRowState.read
        ? roles.secondaryLabel
        : roles.label;
    final TextStyle? titleStyle =
        (level == 0 ? theme.textTheme.bodyLarge : theme.textTheme.bodyMedium)
            ?.copyWith(
              color: titleColor,
              fontWeight: current
                  ? FontWeight.w700
                  : level == 0
                  ? FontWeight.w500
                  : FontWeight.w400,
              height: 1.35,
            );
    final Color guideColor = roles.separator;
    final Color fill = eink ? Colors.transparent : skin.listCurrentFill;
    final double radius = current
        ? style.currentRadius
        : readerPanelSmallRadius(context);

    final Widget body = ConstrainedBox(
      constraints: BoxConstraints(minHeight: readerTocRowMinHeight()),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: 12 + indent,
          end: foldable ? 4 : 12,
          top: 6,
          bottom: 6,
        ),
        child: Row(
          children: <Widget>[
            if (current) ...<Widget>[
              TweenAnimationBuilder<double>(
                key: const ValueKey<String>('reader_toc_current_badge'),
                tween: Tween<double>(begin: 0.4, end: 1),
                duration: fushiMotionDuration(context, FushiMotion.long),
                curve: FushiMotion.release,
                builder: (BuildContext context, double s, Widget? child) =>
                    Transform.scale(scale: s, child: child),
                child: ReaderShapeBadge(
                  icon: style.currentIcon,
                  size: style.currentBadgeSize,
                  shape: ReaderBadgeShape.cookie4,
                  iconSize: style.currentBadgeIconSize,
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Text(
                title,
                maxLines: titleMaxLines,
                overflow: TextOverflow.ellipsis,
                style: titleStyle,
              ),
            ),
            if (foldable)
              AnimatedRotation(
                turns: expanded ? 0.5 : 0,
                duration: fushiMotionDuration(context, FushiMotion.medium),
                curve: FushiMotion.release,
                child: FushiIconButtonControl(
                  key: foldKey,
                  iconSize: 22,
                  tooltip: expanded
                      ? MaterialLocalizations.of(context).collapsedIconTapHint
                      : MaterialLocalizations.of(context).expandedIconTapHint,
                  icon: FushiIcon(
                    FushiIcons.expandMore,
                    color: roles.tertiaryLabel,
                  ),
                  onPressed: onToggleExpanded,
                ),
              ),
          ],
        ),
      ),
    );

    final bool focusRoot = FushiFocusRoot.maybeControllerOf(context) != null;
    final BorderRadius br = BorderRadius.circular(radius);
    Widget row = Material(
      type: current ? MaterialType.canvas : MaterialType.transparency,
      color: current ? fill : null,
      borderRadius: br,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: br,
        canRequestFocus: !focusRoot,
        splashFactory: skin.splashFactory,
        highlightColor: skin.highlightColor,
        child: body,
      ),
    );
    if (current) {
      row = DecoratedBox(
        key: const ValueKey<String>('reader_toc_current_fill'),
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: br,
          border: eink ? Border.all(color: theme.colorScheme.outline) : null,
        ),
        child: row,
      );
    }
    if (level > 0) {
      // 缩进引导线：每级一条细竖线，画在缩进区内、文字左侧。
      row = CustomPaint(
        painter: _TocGuidePainter(
          levels: level,
          color: guideColor,
          textDirection: Directionality.of(context),
        ),
        child: row,
      );
    }
    row = Padding(padding: const EdgeInsets.symmetric(vertical: 1), child: row);
    row = FushiPressScale(enabled: onTap != null, scale: 0.98, child: row);
    if (onTap == null || !focusRoot) return row;
    return FushiActivatableFocusTarget(
      focusIdPrefix: 'reader-toc-row',
      onTap: onTap!,
      child: row,
    );
  }
}

class _TocGuidePainter extends CustomPainter {
  _TocGuidePainter({
    required this.levels,
    required this.color,
    required this.textDirection,
  });

  final int levels;
  final Color color;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint p = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    for (int l = 0; l < levels; l++) {
      final double dx = 20 + l * kReaderTocIndent;
      final double x = textDirection == TextDirection.rtl
          ? size.width - dx
          : dx;
      canvas.drawLine(Offset(x, 4), Offset(x, size.height - 4), p);
    }
  }

  @override
  bool shouldRepaint(_TocGuidePainter old) =>
      old.levels != levels ||
      old.color != color ||
      old.textDirection != textDirection;
}

/// 导航页头下的阅读进度 hero：
/// - M3E：饱和 primaryContainer 大色块，Display 级全书百分比 + 波浪全书进度条，
///   左上封面缩略（有封面时）、当前章名、章 / 页 / 字读数。
/// - Apple：分组卡 + 大号圆体百分比 + 细线进度。
/// [compact] 用于矮面板（底部 sheet 半屏档）：单行「百分比 + 章名 + 进度条」，
/// 把高度让给下面的列表。
class ReaderNavProgressHero extends StatelessWidget {
  const ReaderNavProgressHero({
    required this.fraction,
    required this.chapter,
    required this.fallbackTitle,
    this.readouts = const <String>[],
    this.coverPath,
    this.caption,
    this.compact = false,
    this.footer,
    this.jumpMarks,
    super.key,
  });

  /// 「跳转记录」在全书进度上的落点（0~1，返回点 / 前进点），画在全书进度条上、
  /// 只看不点。null = 不画。
  final ({List<double> back, List<double> forward})? jumpMarks;

  final double? fraction;
  final String? chapter;

  /// 没有章名时的标题（「阅读进度」）。
  final String fallbackTitle;

  /// 「全书」之类的百分比说明。
  final String? caption;
  final List<String> readouts;
  final String? coverPath;
  final bool compact;

  /// 额外的一行（有声书音频进度）。
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool eink = isEinkTheme(context);
    final ColorScheme cs = theme.colorScheme;
    final _NavProgressStyle style = _NavProgressStyle.of(context);
    final Color bg = style.background;
    final Color fg = style.foreground;
    final Color fgSoft = style.softForeground;
    final String title = chapter == null || chapter!.isEmpty
        ? fallbackTitle
        : chapter!;
    final double? f = fraction?.clamp(0.0, 1.0);
    final String? pct = f == null ? null : (f * 100).toStringAsFixed(1);
    const List<FontFeature> tabular = <FontFeature>[
      FontFeature.tabularFigures(),
    ];

    Widget percent(TextStyle? big, TextStyle? small) => pct == null
        ? const SizedBox.shrink()
        : Text.rich(
            key: const ValueKey<String>('reader_nav_progress_percent'),
            TextSpan(
              children: <InlineSpan>[
                TextSpan(text: pct),
                TextSpan(
                  text: '%',
                  style: small?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0,
                    height: 1.0,
                  ),
                ),
              ],
            ),
            style: big?.copyWith(
              color: fg,
              fontWeight: style.percentWeight,
              height: 1.0,
              letterSpacing: style.percentLetterSpacing,
              fontFeatures: tabular,
            ),
          );

    final Widget? progressBar = f == null
        ? null
        : ReaderPanelProgress(
            key: const ValueKey<String>('reader_nav_progress_bar'),
            value: f,
            color: style.barColor,
            trackColor: style.barTrack,
          );
    final ({List<double> back, List<double> forward})? marks = jumpMarks;
    // 跳转刻度比 4dp 的进度条高：上下溢出画（Clip.none），不改进度条占的高度，
    // 刻度出现 / 消失不推挤下方内容。
    final Widget? bar =
        progressBar == null ||
            marks == null ||
            (marks.back.isEmpty && marks.forward.isEmpty)
        ? progressBar
        : Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              progressBar,
              Positioned(
                left: 0,
                right: 0,
                top: -5,
                bottom: -5,
                child: FushiJumpProgressMarks(
                  back: marks.back,
                  forward: marks.forward,
                  tickHeight: 14,
                ),
              ),
            ],
          );

    final Widget chapterText = Text(
      title,
      maxLines: compact ? 1 : 2,
      overflow: TextOverflow.ellipsis,
      style:
          (compact ? theme.textTheme.titleSmall : theme.textTheme.titleMedium)
              ?.copyWith(color: fg, fontWeight: FontWeight.w700, height: 1.3),
    );

    final Widget content;
    if (compact) {
      content = Row(
        children: <Widget>[
          if (pct != null) ...<Widget>[
            percent(style.compactPercent, style.compactPercentUnit),
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                chapterText,
                if (bar != null) ...<Widget>[const SizedBox(height: 8), bar],
              ],
            ),
          ),
        ],
      );
    } else {
      final String? cover = coverPath;
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (cover != null) ...<Widget>[
                _HeroCover(path: cover),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    chapterText,
                    if (readouts.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: <Widget>[
                          for (final String r in readouts)
                            _ReadoutChip(label: r),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (pct != null) ...<Widget>[
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                percent(style.percent, style.percentUnit),
                if (caption != null) ...<Widget>[
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      caption!,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: fgSoft,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (bar != null) ...<Widget>[const SizedBox(height: 10), bar],
        ],
      );
    }

    return DecoratedBox(
      key: const ValueKey<String>('reader_nav_progress_card'),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(
          compact ? style.compactRadius : style.radius,
        ),
        border: eink ? Border.all(color: cs.outline) : null,
      ),
      child: Padding(
        padding: compact
            ? const EdgeInsets.fromLTRB(16, 12, 16, 12)
            : const EdgeInsets.fromLTRB(18, 18, 18, 16),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: fg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              content,
              if (footer != null && !compact) footer!,
            ],
          ),
        ),
      ),
    );
  }
}

/// 进度卡里的一条读数：M3E 是 onPrimaryContainer 10% 底的小胶囊；Apple 是
/// secondaryLabel 纯文字。
class _ReadoutChip extends StatelessWidget {
  const _ReadoutChip({required this.label});

  final String label;

  TextStyle? _style(BuildContext context, Color color) =>
      Theme.of(context).textTheme.labelMedium?.copyWith(
        color: color,
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      );

  @override
  Widget build(BuildContext context) => FushiSkinSwitch(
    material: _buildMaterial,
    apple: (BuildContext context) => Text(
      label,
      style: _style(context, appleColorsOf(context).secondaryLabel),
    ),
  );

  Widget _buildMaterial(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextStyle? style = _style(context, cs.onPrimaryContainer);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.onPrimaryContainer.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(label, style: style),
      ),
    );
  }
}

/// 目录面板书头的小封面：光面书皮材质简化档（用户 2026-10-26：圆角 + 内
/// 描边 + 轻光泽，不画投影），墨水屏退回描边框。
class _HeroCover extends StatelessWidget {
  const _HeroCover({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 52,
      height: 74,
      child: ShelfCoverMaterialScope(
        material: ShelfCoverMaterial.glossyBook,
        child: ShelfCoverFrame(
          density: ShelfCoverDensity.compact,
          backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
          child: Image.file(
            File(path),
            fit: BoxFit.cover,
            cacheWidth: 156,
            errorBuilder: (BuildContext context, Object _, StackTrace? __) =>
                ColoredBox(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                ),
          ),
        ),
      ),
    );
  }
}

/// 目录行在两套设计系统下的取值（O2）。
@immutable
class _TocRowStyle implements FushiSkinStyle {
  const _TocRowStyle({
    required this.headerColor,
    required this.currentTitle,
    required this.currentRadius,
    required this.currentIcon,
    required this.currentBadgeSize,
    required this.currentBadgeIconSize,
  });

  static _TocRowStyle of(BuildContext context) =>
      fushiStyleBySkin<_TocRowStyle>(
        context,
        material: () {
          final ColorScheme cs = Theme.of(context).colorScheme;
          return _TocRowStyle(
            headerColor: cs.primary,
            currentTitle: cs.onSecondaryContainer,
            currentRadius: 20,
            currentIcon: FushiIcons.readingMode,
            currentBadgeSize: 32,
            currentBadgeIconSize: 17,
          );
        },
        apple: () {
          final FushiAppleColors apple = appleColorsOf(context);
          return _TocRowStyle(
            headerColor: apple.secondaryLabel,
            currentTitle: apple.label,
            currentRadius: 10,
            currentIcon: FushiIcons.play,
            currentBadgeSize: 26,
            currentBadgeIconSize: 18,
          );
        },
      );

  /// 卷 / 部分组标题色（M3E primary / Apple secondaryLabel）。
  final Color headerColor;

  /// 当前章标题色（M3E onSecondaryContainer / Apple label）。
  final Color currentTitle;

  /// 当前章高亮圆角（M3E 20 / Apple 10）。
  final double currentRadius;

  /// 当前章徽标：M3E 阅读字形 32 / 17；Apple 播放字形 26 / 18。
  final IconData currentIcon;
  final double currentBadgeSize;
  final double currentBadgeIconSize;
}

/// 导航面板进度卡在两套设计系统下的取值（O2）。M3E 是 primaryContainer 饱和
/// 色块（墨水屏纸色 + 描边），Apple 是分组卡。
@immutable
class _NavProgressStyle implements FushiSkinStyle {
  const _NavProgressStyle({
    required this.background,
    required this.foreground,
    required this.softForeground,
    required this.percentWeight,
    required this.percentLetterSpacing,
    required this.barColor,
    required this.barTrack,
    required this.compactPercent,
    required this.compactPercentUnit,
    required this.percent,
    required this.percentUnit,
    required this.compactRadius,
    required this.radius,
  });

  static _NavProgressStyle of(BuildContext context) =>
      fushiStyleBySkin<_NavProgressStyle>(
        context,
        material: () {
          final ThemeData theme = Theme.of(context);
          final ColorScheme cs = theme.colorScheme;
          final bool eink = isEinkTheme(context);
          return _NavProgressStyle(
            background: eink ? cs.surface : cs.primaryContainer,
            foreground: cs.onPrimaryContainer,
            softForeground: cs.onPrimaryContainer.withValues(alpha: 0.78),
            percentWeight: FontWeight.w800,
            percentLetterSpacing: -1,
            barColor: eink ? cs.onSurface : cs.primary,
            barTrack: eink
                ? cs.outlineVariant
                : cs.onPrimaryContainer.withValues(alpha: 0.16),
            compactPercent: theme.textTheme.headlineMedium,
            compactPercentUnit: theme.textTheme.titleMedium,
            percent: theme.textTheme.displaySmall,
            percentUnit: theme.textTheme.titleLarge,
            compactRadius: 20,
            radius: 28,
          );
        },
        apple: () {
          final ThemeData theme = Theme.of(context);
          final FushiAppleColors apple = appleColorsOf(context);
          return _NavProgressStyle(
            background: apple.secondaryGroupedBackground,
            foreground: apple.label,
            softForeground: apple.secondaryLabel,
            percentWeight: FontWeight.w700,
            percentLetterSpacing: 0,
            barColor: apple.accent,
            barTrack: apple.fill,
            compactPercent: theme.textTheme.headlineSmall,
            compactPercentUnit: theme.textTheme.titleSmall,
            percent: theme.textTheme.headlineLarge,
            percentUnit: theme.textTheme.titleMedium,
            compactRadius: 14,
            radius: 14,
          );
        },
      );

  final Color background;
  final Color foreground;
  final Color softForeground;

  /// 大号百分比的字重与字距（M3E Emphasized w800 / -1；Apple w700 / 0）。
  final FontWeight percentWeight;
  final double percentLetterSpacing;

  /// 进度条填充与轨道。
  final Color barColor;
  final Color barTrack;

  /// 百分比数字 / 「%」单位的字阶：紧凑形态与完整形态各一组。
  final TextStyle? compactPercent;
  final TextStyle? compactPercentUnit;
  final TextStyle? percent;
  final TextStyle? percentUnit;

  /// 卡片圆角：紧凑 / 完整（M3E 20 / 28；Apple 都是 14）。
  final double compactRadius;
  final double radius;
}
