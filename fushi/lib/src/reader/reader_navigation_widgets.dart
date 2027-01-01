import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/reader/reader_panel_skin.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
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

  /// 当前章：整行强调色块 + 加粗。
  current,

  /// 还没读到。
  unread,
}

/// 目录行最小高：触屏 48 / 桌面 44。
double readerTocRowMinHeight() => isDesktopPlatform ? 44 : 48;

/// 每级缩进。
const double kReaderTocIndent = 18;

/// 目录一行：层级缩进 + 引导线、当前章整行色块 + 章内进度、已读淡化、可折叠父项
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
    this.trailing,
    this.onTap,
    super.key,
  });

  final String title;

  /// 行尾小字：当前章的章内进度（`92%`）。
  final String? trailing;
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
            Expanded(
              child: Text(
                title,
                maxLines: titleMaxLines,
                overflow: TextOverflow.ellipsis,
                style: titleStyle,
              ),
            ),
            if (trailing case final String label)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 8),
                child: Text(
                  label,
                  key: const ValueKey<String>('reader_toc_current_progress'),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: titleColor,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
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

/// 目录行在两套设计系统下的取值（O2）。
@immutable
class _TocRowStyle implements FushiSkinStyle {
  const _TocRowStyle({
    required this.headerColor,
    required this.currentTitle,
    required this.currentRadius,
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
          );
        },
        apple: () {
          final FushiAppleColors apple = appleColorsOf(context);
          return _TocRowStyle(
            headerColor: apple.secondaryLabel,
            currentTitle: apple.label,
            currentRadius: 10,
          );
        },
      );

  /// 卷 / 部分组标题色（M3E primary / Apple secondaryLabel）。
  final Color headerColor;

  /// 当前章标题色（M3E onSecondaryContainer / Apple label）。
  final Color currentTitle;

  /// 当前章高亮圆角（M3E 20 / Apple 10）。
  final double currentRadius;
}
