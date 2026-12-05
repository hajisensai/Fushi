import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/video/video_m3e_chrome.dart';
import 'package:fushi/src/media/video/video_subtitle_list_layout.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show rethemeFushiWithScheme;
import 'package:fushi/src/reader/reader_panel_kit.dart'
    show ReaderBadgeShape, ReaderShapeBadge;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiDividerControl;

// 播放器设置类浮层（设置侧板 / 字幕轨 / 音轨 / 画质 / 章节 / 弹幕匹配 / 字幕调整
// 抽屉 / 剧集轨道）的 M3 Expressive 配色。
//
// 这些面板浮在画面上，与顶 / 底栏胶囊、音量 / 倍速浮层是同一层「播放器 chrome」，
// 配色跟随 app 的日间 / 深色模式（2026-10-14 用户：日间模式下面板是固定深色、
// 旁边的面板切换竖条却是浅色，一深一浅）：内部控件读以 app 主色为种子、与 app
// 同亮度的着色方案（[videoM3eChromeScheme]），面板切换竖条也套同一份主题
// （video_side_panel.dart），二者恒同色。
//
// 为什么不是 `Theme.of(context).copyWith(colorScheme: …)`：主题工厂把 scheme 颜色
// **烤进**了组件主题（列表选中底、开关轨道、菜单底……），只换 colorScheme 时那些
// 组件仍是 app 的浅色值；这里经 [rethemeFushiWithScheme] 重走工厂，字阶也按新前景
// 重新着色。Apple 设计系统与墨水屏不经这里（各自保持原样）。

/// 播放器浮层面板按设计系统分的页面契约（O2：面板不读皮肤，三套实现经
/// [fushiContractBySkin] 选一套）：
///
/// - M3E（非墨水屏）：与 app 同亮度的着色中性面板（[videoM3ePanelTheme]），列表行
///   是内缩的圆角选中块；
/// - 墨水屏：保持主题原样，平铺行，标题与内容之间留一条细分隔线；
/// - Apple：iOS 26 sheet / macOS 检查器口径，平铺行 + 强调色选中前景。
sealed class VideoPanelSkin implements FushiSkinContract {
  const VideoPanelSkin();

  static VideoPanelSkin of(BuildContext context) =>
      fushiContractBySkin<VideoPanelSkin>(
        context,
        material: () => isEinkTheme(context)
            ? const _EinkVideoPanelSkin()
            : const _TintedVideoPanelSkin(),
        apple: () => const _AppleVideoPanelSkin(),
      );

  /// 面板内容要套的主题（着色面板换成 [videoM3ePanelTheme]，其余原样）。
  ThemeData panelTheme(ThemeData base) => base;

  /// 面板配色方案（着色面板换成 [videoM3ePanelScheme]，其余原样）——给画在面板
  /// 主题之外、要显式传 [ColorScheme] 的子树（剧集轨道）。
  ColorScheme panelScheme(ColorScheme base) => base;

  /// 把 [child] 放进面板主题（着色面板套 [panelTheme]，其余原样返回）。
  Widget wrapPanel(BuildContext context, Widget child) => child;

  /// 整页承载面板内容时的页底（网页视频页加载 / 失败态）；null = 主题页底。
  Color? stateBackdrop(ColorScheme cs) => null;

  /// 面板页头：[label] 是标题文字；着色面板在前面加一枚饼干形图标徽标
  /// （[icon] 为 null 时不加），其余只要标题。[context] 要在面板表面内部。
  Widget headerLabel(
    BuildContext context, {
    required Widget label,
    required IconData? icon,
    required bool compact,
  }) => label;

  /// 贴底抽屉页头与内容之间的分隔（只有表面层次塌成同色的墨水屏给一条细线，
  /// 其余靠留白分区返回 null）。
  Widget? headerSeparator() => null;

  /// 控件布局编辑浮层里槽位静止时的底色与描边（[cs] 是浮层主题配色）。
  ({Color fill, Color border}) layoutSlotRest(
    BuildContext context,
    ColorScheme cs,
  ) => (fill: cs.surface.withValues(alpha: 0.86), border: cs.outlineVariant);

  /// 字幕列表 [VideoSubtitleListLayout.auto] 时落到哪种版式（着色面板 = M3E
  /// 贴边列，其余 = 经典列）。
  VideoSubtitleListLayout get defaultSubtitleListLayout =>
      VideoSubtitleListLayout.classic;

  /// 面板列表行的选中前景（null = 交给列表主题）。
  Color? selectedForeground(BuildContext context) => null;

  /// 面板里纵向列表的内边距。
  EdgeInsets get listPadding => const EdgeInsets.symmetric(vertical: 8);

  /// 面板圆角。
  double panelRadius(BuildContext context) => 28;

  /// 面板标题字阶（[context] 要在面板表面内部，读面板主题）。
  TextStyle? titleStyle(BuildContext context) => Theme.of(
    context,
  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700);

  /// 面板页头内边距。
  EdgeInsets headerPadding(BuildContext context, {required bool compact}) =>
      // MD3：左右 28 = 面板内容的 page + gap 水平缩进，标题与下方内容同一左缘；
      // 贴底面板顶上已有把手，页头收紧。
      compact
      ? const EdgeInsets.fromLTRB(20, 4, 20, 4)
      : const EdgeInsets.fromLTRB(28, 20, 28, 8);

  /// 贴底抽屉顶上的抓手条颜色。
  Color grabberColor(BuildContext context) =>
      Theme.of(context).colorScheme.outline;

  /// 侧板拖动把手颜色。
  Color dragHandleColor(BuildContext context) =>
      Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.4);
}

final class _TintedVideoPanelSkin extends VideoPanelSkin {
  const _TintedVideoPanelSkin();

  @override
  ThemeData panelTheme(ThemeData base) => videoM3ePanelTheme(base);

  @override
  ColorScheme panelScheme(ColorScheme base) => videoM3ePanelScheme(base);

  @override
  Widget wrapPanel(BuildContext context, Widget child) =>
      Theme(data: panelTheme(Theme.of(context)), child: child);

  /// 深色模式与播放页同一块黑底、日间模式是面板方案的浅色 surface。
  @override
  Color? stateBackdrop(ColorScheme cs) => videoM3ePanelBackdrop(cs);

  @override
  Widget headerLabel(
    BuildContext context, {
    required Widget label,
    required IconData? icon,
    required bool compact,
  }) {
    if (icon == null) return label;
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Row(
      children: <Widget>[
        ReaderShapeBadge(
          icon: icon,
          size: compact ? 32 : 40,
          shape: ReaderBadgeShape.cookie9,
          color: cs.primaryContainer,
          iconColor: cs.onPrimaryContainer,
          iconSize: compact ? 18 : 22,
        ),
        const SizedBox(width: 14),
        Expanded(child: label),
      ],
    );
  }

  /// 与面板同色的中性浮层块（无描边），拖入时由调用方换成 tonal 色块。
  @override
  ({Color fill, Color border}) layoutSlotRest(
    BuildContext context,
    ColorScheme cs,
  ) => (
    fill: videoM3eFloatingColor(Theme.of(context).colorScheme),
    border: Colors.transparent,
  );

  @override
  VideoSubtitleListLayout get defaultSubtitleListLayout =>
      VideoSubtitleListLayout.m3e;

  /// M3E 左右留 8，选中行的圆角色块浮在面板里、不贴边。
  @override
  EdgeInsets get listPadding => const EdgeInsets.fromLTRB(8, 4, 8, 16);
}

final class _EinkVideoPanelSkin extends VideoPanelSkin {
  const _EinkVideoPanelSkin();

  @override
  Widget? headerSeparator() => const FushiDividerControl(height: 1);
}

final class _AppleVideoPanelSkin extends VideoPanelSkin {
  const _AppleVideoPanelSkin();

  /// Apple 沿用强调色（M3E / 墨水屏交给列表主题）。
  @override
  Color? selectedForeground(BuildContext context) =>
      Theme.of(context).colorScheme.primary;

  @override
  double panelRadius(BuildContext context) =>
      fushiAppleCompact(context) ? 18 * fushiAppleMacScale(context) : 28;

  /// 17 / 15 号 semibold（iOS sheet 导航标题 / macOS 检查器标题）。
  @override
  TextStyle? titleStyle(BuildContext context) => TextStyle(
    fontSize: fushiAppleCompact(context)
        ? 15 * fushiAppleMacScale(context)
        : 17,
    fontWeight: FontWeight.w600,
    height: 1.25,
    color: appleColorsOf(context).label,
  );

  @override
  EdgeInsets headerPadding(BuildContext context, {required bool compact}) =>
      fushiAppleCompact(context) || compact
      ? const EdgeInsets.fromLTRB(18, 14, 18, 4)
      : const EdgeInsets.fromLTRB(20, 18, 20, 6);

  @override
  Color grabberColor(BuildContext context) =>
      appleColorsOf(context).tertiaryLabel;

  @override
  Color dragHandleColor(BuildContext context) =>
      appleColorsOf(context).tertiaryLabel;
}

/// 面板内的配色：以 app 主色为种子、与 app 同亮度的方案（[videoM3eChromeScheme]，
/// 按主色 + 亮度缓存），与阅读器侧板同一套表面层级——面板底 surfaceContainerLow、
/// 分组卡 surfaceContainer 往上，选中页签 / 行首图标块 / 开关都带主题色相
/// （2026-10-14 用户：播放器设置「很多地方都是灰色、没有着色」，要像阅读器设置
/// 那样）。日间模式下是浅色面板、深色模式下是深色面板（同日跟进：面板要吃 app
/// 的日间 / 深色模式）。播放器顶 / 底栏胶囊仍是中性表面，只有面板换成着色方案。
///
/// **表面族取 app 方案本身**（反馈 DGApb0CQgE）：只有强调色（primary / secondary /
/// tertiary 及其容器）用 seed 方案，surface / surfaceContainer* / onSurface* /
/// outline* / inverse* 全部照抄 [cs]。app 方案的表面阶梯已经过主题工厂处理——自定义
/// 主题钉了底色时由 `deriveSurfaceRolesFrom` 从它推出同族阶梯，纯黑模式走纯黑阶梯；
/// 此前整份方案只拿 `cs.primary` 重新 `fromSeed`，字幕轨抽屉等面板于是是 seed 的
/// tone 95 / 90（如 #FFF0F1 / #FFD9DF），与用户钉的页面底色不同族。
ColorScheme videoM3ePanelScheme(ColorScheme cs) =>
    videoM3eChromeScheme(cs).copyWith(
      surface: cs.surface,
      surfaceDim: cs.surfaceDim,
      surfaceBright: cs.surfaceBright,
      surfaceContainerLowest: cs.surfaceContainerLowest,
      surfaceContainerLow: cs.surfaceContainerLow,
      surfaceContainer: cs.surfaceContainer,
      surfaceContainerHigh: cs.surfaceContainerHigh,
      surfaceContainerHighest: cs.surfaceContainerHighest,
      onSurface: cs.onSurface,
      onSurfaceVariant: cs.onSurfaceVariant,
      outline: cs.outline,
      outlineVariant: cs.outlineVariant,
      inverseSurface: cs.inverseSurface,
      onInverseSurface: cs.onInverseSurface,
      surfaceTint: cs.surfaceTint,
      shadow: cs.shadow,
      scrim: cs.scrim,
    );

/// 面板表面色：着色方案的 surfaceContainerLow（[opaque] 时不透明，否则与播放器
/// 浮层同一不透明度——[videoM3eSurfaceAlpha]，画面隐约透出）。
Color videoM3ePanelSurfaceColor(ColorScheme cs, {required bool opaque}) {
  final Color base = videoM3ePanelScheme(cs).surfaceContainerLow;
  return opaque ? base : base.withValues(alpha: videoM3eSurfaceAlpha(cs));
}

/// 整页承载面板主题内容时的页底（网页视频页的加载 / 失败态）：深色模式与播放页
/// 同一块黑底；日间模式换成面板方案的 surface——面板主题此时是浅底深字，压在
/// 黑底上会黑压黑。
Color videoM3ePanelBackdrop(ColorScheme cs) => cs.brightness == Brightness.light
    ? videoM3ePanelScheme(cs).surface
    : Colors.black;

final Expando<ThemeData> _panelThemeCache = Expando<ThemeData>(
  'videoM3ePanelTheme',
);

/// 按**值**命中的最近几份结果（实例缓存未命中时的第二层）。
///
/// `Theme.of` 每次返回的是 `ThemeData.localize` 的产物，而那层 memo 只是 5 格
/// FIFO：主题稍多（面板主题自己也要 localize）就被挤掉，同一份 app 主题每次
/// rebuild 换一个新实例。只按实例缓存时面板每次 setState（时间轴滚动 30fps）都
/// 重走整套主题工厂；产物里的组件主题带闭包、`==` 不等，`Theme` 于是逐帧通知，
/// 面板内所有 `Theme.of` 依赖者跟着重建——横向 `Scrollable` 也在其中，
/// `didChangeDependencies` 把 [ScrollPosition] 整个换掉。
final List<(ThemeData, ThemeData)> _panelThemeByValue =
    <(ThemeData, ThemeData)>[];
const int _panelThemeByValueSize = 4;

/// [base] 换成面板中性配色后重走主题工厂的结果（按 [base] 实例缓存，实例未命中
/// 再按值找，保证同一份 app 主题恒得到同一个面板主题实例）。
ThemeData videoM3ePanelTheme(ThemeData base) {
  final ThemeData? cached = _panelThemeCache[base];
  if (cached != null) return cached;
  for (final (ThemeData seenBase, ThemeData seenTheme) in _panelThemeByValue) {
    if (seenBase == base) {
      _panelThemeCache[base] = seenTheme;
      return seenTheme;
    }
  }
  final ColorScheme scheme = videoM3ePanelScheme(base.colorScheme);
  final ThemeData recolored = base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    ),
  );
  final ThemeData theme = rethemeFushiWithScheme(recolored, scheme);
  _panelThemeCache[base] = theme;
  if (_panelThemeByValue.length >= _panelThemeByValueSize) {
    _panelThemeByValue.removeAt(0);
  }
  _panelThemeByValue.add((base, theme));
  return theme;
}

/// 把 [child] 放进面板中性主题（M3E）；Apple / 墨水屏原样返回。
class VideoM3ePanelTheme extends StatelessWidget {
  const VideoM3ePanelTheme({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      VideoPanelSkin.of(context).wrapPanel(context, child);
}

/// 面板列表行的选中前景：Apple 沿用强调色（原样）；M3E / 墨水屏交给列表主题
/// （M3E = onSecondaryContainer 压 secondaryContainer 选中块，墨水屏 = 默认 primary）。
Color? videoPanelSelectedForeground(BuildContext context) =>
    VideoPanelSkin.of(context).selectedForeground(context);

/// 面板里纵向列表的内边距：M3E 左右留 8，选中行的圆角色块浮在面板里、不贴边；
/// Apple / 墨水屏保持原来的上下 8。
EdgeInsets videoPanelListPadding(BuildContext context) =>
    VideoPanelSkin.of(context).listPadding;
