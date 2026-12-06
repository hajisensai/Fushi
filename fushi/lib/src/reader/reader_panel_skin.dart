import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

/// 阅读器侧板（导航 / 有声书 / 阅读设置 / 统计）的卡面色调：neutral = 中性卡面；
/// emphasis = 饱和强调色块（M3E 当前章 / 进度卡）；tertiary = 第三色块。Apple 不用
/// 彩色卡，一律按 neutral 画（[ReaderPanelSkin.resolveTone]）。
enum ReaderPanelCardTone { neutral, emphasis, tertiary }

/// 阅读器侧板视觉件在两套设计系统下的取值（O2：页面 / 组件不再自己读皮肤判据）。
///
/// 两个面板组件库（`reader_panel_kit.dart`、`reader_panel_chrome_kit.dart`）与统计 /
/// 有声书面板共用这一份：形状尺度（M3E 20 / 12；Apple 14 / 10）、当前项高亮、
/// 小节标题、命中高亮、卡面色调。结构不同的整块（进度条、空状态、关闭键……）在各
/// 组件里用 [FushiSkinSwitch] 分两套实现，不经这里。
///
/// 两个构造逐项照抄迁移前 `isGlassDesign ? apple : material` 的两侧取值。
@immutable
class ReaderPanelSkin implements FushiSkinStyle {
  const ReaderPanelSkin._({
    required this.cardRadius,
    required this.smallRadius,
    required this.raisedCardColor,
    required this.headerTitleWeight,
    required this.quoteRadius,
    required this.quoteCurrentFill,
    required this.quoteCurrentForeground,
    required this.listCurrentFill,
    required this.listCurrentForeground,
    required this.sectionLabelStyle,
    required this.sectionLabelWeight,
    required this.badgeIconFill,
    required this.badgeIconForeground,
    required this.kitHeaderTitleStyle,
    required this.splashFactory,
    required this.highlightColor,
    required this.highlightHit,
    required this.chartBarRadius,
    required this.coverRadius,
    required this.coverShadows,
    required this.quietAccent,
    required double? badgeCornerFactor,
    required Color? toneSecondary,
    required bool Function(ReaderPanelCardTone) keepsTone,
  }) : _badgeCornerFactor = badgeCornerFactor,
       _toneSecondary = toneSecondary,
       _keepsTone = keepsTone;

  /// 当前设计系统下的一套。
  static ReaderPanelSkin of(BuildContext context) =>
      fushiStyleBySkin<ReaderPanelSkin>(
        context,
        material: () => ReaderPanelSkin._material(context),
        apple: () => ReaderPanelSkin._apple(context),
      );

  factory ReaderPanelSkin._material(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme cs = theme.colorScheme;
    return ReaderPanelSkin._(
      cardRadius: 20,
      smallRadius: 12,
      raisedCardColor: cs.surfaceContainerHigh,
      headerTitleWeight: FontWeight.w800,
      quoteRadius: 16,
      quoteCurrentFill: cs.secondaryContainer,
      quoteCurrentForeground: cs.onSecondaryContainer,
      listCurrentFill: cs.secondaryContainer,
      listCurrentForeground: cs.onSecondaryContainer,
      sectionLabelStyle: theme.textTheme.labelLarge?.copyWith(
        color: cs.primary,
      ),
      sectionLabelWeight: FontWeight.w700,
      badgeIconFill: cs.primaryContainer,
      badgeIconForeground: cs.onPrimaryContainer,
      kitHeaderTitleStyle: theme.textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      splashFactory: null,
      highlightColor: null,
      highlightHit: TextStyle(
        backgroundColor: cs.tertiaryContainer,
        color: cs.onTertiaryContainer,
        fontWeight: FontWeight.w700,
      ),
      chartBarRadius: 8,
      coverRadius: 20,
      coverShadows: <BoxShadow>[
        BoxShadow(
          color: cs.shadow.withValues(alpha: 0.28),
          blurRadius: 16,
          offset: const Offset(0, 6),
        ),
      ],
      quietAccent: cs.primary,
      badgeCornerFactor: null,
      toneSecondary: null,
      keepsTone: (_) => true,
    );
  }

  factory ReaderPanelSkin._apple(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    return ReaderPanelSkin._(
      cardRadius: 14,
      smallRadius: 10,
      raisedCardColor: apple.secondaryGroupedBackground,
      headerTitleWeight: FontWeight.w700,
      quoteRadius: 12,
      quoteCurrentFill: apple.accent.withValues(alpha: 0.12),
      quoteCurrentForeground: apple.label,
      listCurrentFill: apple.accent.withValues(alpha: 0.14),
      listCurrentForeground: apple.accent,
      sectionLabelStyle: theme.textTheme.labelMedium?.copyWith(
        color: apple.secondaryLabel,
      ),
      sectionLabelWeight: FontWeight.w600,
      badgeIconFill: apple.fill,
      badgeIconForeground: apple.accent,
      kitHeaderTitleStyle: theme.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
        color: apple.label,
      ),
      splashFactory: NoSplash.splashFactory,
      highlightColor: apple.fill,
      highlightHit: TextStyle(
        backgroundColor: apple.accent.withValues(alpha: 0.22),
        fontWeight: FontWeight.w700,
      ),
      chartBarRadius: 4,
      coverRadius: 10,
      coverShadows: const <BoxShadow>[],
      quietAccent: apple.secondaryLabel,
      badgeCornerFactor: 0.25,
      toneSecondary: apple.secondaryLabel,
      keepsTone: (ReaderPanelCardTone tone) =>
          tone == ReaderPanelCardTone.neutral,
    );
  }

  /// 内卡圆角：M3E 20 / Apple 14。
  final double cardRadius;

  /// 小件（行内高亮、chip、按钮底、列表行、输入框、徽标）圆角：M3E 12 / Apple 10。
  final double smallRadius;

  /// 比面板底高一档的卡面色（M3E surfaceContainerHigh / Apple 分组二级底）。
  final Color raisedCardColor;

  /// 面板页头标题字重（M3E Emphasized w800 / Apple w700）。
  final FontWeight headerTitleWeight;

  /// 引文卡圆角（M3E 16 / Apple 12）。
  final double quoteRadius;

  /// 当前引文卡底与前景（M3E secondaryContainer / Apple 强调色 12% 淡底 + label）。
  final Color quoteCurrentFill;
  final Color quoteCurrentForeground;

  /// 当前列表项高亮底与前景（M3E secondaryContainer / Apple 强调色 14% 淡底 + 强调色字）。
  final Color listCurrentFill;
  final Color listCurrentForeground;

  /// 小节标题的字阶与色（M3E labelLarge primary / Apple labelMedium secondaryLabel），
  /// 字重由调用方定。
  final TextStyle? sectionLabelStyle;

  /// 面板组件库小节标题的字重（M3E w700 / Apple w600）。
  final FontWeight sectionLabelWeight;

  /// 页头图标徽标的底与字形（M3E primaryContainer / Apple fill + 强调色）。
  final Color badgeIconFill;
  final Color badgeIconForeground;

  /// 面板组件库页头标题（M3E titleLarge w700 / Apple titleMedium w600 label）。
  final TextStyle? kitHeaderTitleStyle;

  /// 可点卡的墨水效果：Apple 不画涟漪、按下是 fill 灰罩；M3E 跟主题（null）。
  final InteractiveInkFeatureFactory? splashFactory;
  final Color? highlightColor;

  /// 搜索命中高亮（M3E tertiaryContainer / Apple 强调色 22% 淡底），均加粗。
  final TextStyle highlightHit;

  /// 统计柱状图柱顶圆角（M3E 8 / Apple 4）。
  final double chartBarRadius;

  /// 有声书面板封面圆角与投影（M3E 大圆角 + 投影托起 / Apple 小圆角无投影）。
  final double coverRadius;
  final List<BoxShadow> coverShadows;

  /// 次要强调（章节读数标签）：M3E primary / Apple secondaryLabel。
  final Color quietAccent;

  final double? _badgeCornerFactor;
  final Color? _toneSecondary;

  /// 形状底徽标的外形：M3E 用装饰形状 [shape]（饼干 / 花瓣 / 圆）；Apple 一律圆角方块
  /// （圆角 = 边长 [size] 的 1/4，SF Symbols 风格的 tinted 底）。
  ShapeBorder badgeBorder({required ShapeBorder shape, required double size}) {
    final double? factor = _badgeCornerFactor;
    if (factor == null) return shape;
    return RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(size * factor),
    );
  }

  final bool Function(ReaderPanelCardTone) _keepsTone;

  /// 这一套设计系统实际画的卡面色调：Apple 不用彩色卡，一律 neutral。
  ReaderPanelCardTone resolveTone(ReaderPanelCardTone tone) =>
      _keepsTone(tone) ? tone : ReaderPanelCardTone.neutral;

  /// 卡面上的次要文字：M3E 取卡面前景 [foreground] 75%；Apple 一律 secondaryLabel。
  Color toneSecondary(Color foreground) =>
      _toneSecondary ?? foreground.withValues(alpha: 0.75);
}
