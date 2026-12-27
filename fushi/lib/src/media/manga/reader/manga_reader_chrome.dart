/// 漫画阅读器的界面件（chrome）：顶部悬浮条 [MangaReaderTopBar]、底部页码滑块胶囊
/// [MangaReaderBottomBar] + 悬浮工具栏 [MangaReaderToolbar]（两者由
/// [MangaReaderBottomChrome] 摆位）、换章加载指示 [MangaChapterSwitchingOverlay]、
/// 隐藏界面时的页码角标 [MangaHiddenPageBadge]、OCR 状态胶囊。
///
/// 2026-10 二次重设计：与小说阅读器统一成 **M3 Expressive 悬浮工具栏**（共享组件
/// `fushi_floating_toolbar.dart`）。内容全屏，chrome 是一组分离的悬浮胶囊而不是
/// 整条实体栏——
///  * 顶部：`(←)  (标题 · 状态)  ………  (动作 · ⋯)`，三块各自成胶囊；
///  * 底部：页码滑块胶囊叠在「按钮组胶囊 + FAB」上方（Mihon 同形，拇指区）；工具栏
///    纯图标（名称进 tooltip / 语义，用户 2026-10-06「漫画阅读器底栏也改成纯图标」），
///    放不下的按优先级降到顶栏；
///  * 顶栏动作默认全部平铺，只有宽度放不下时才按优先级把放不下的收进「⋯」（用户
///    2026-10-06「右上角的收起只有在空间不足的情况下收起，默认展开」）。
///  * Material 一律 M3 Expressive（surfaceContainer 胶囊 + 阴影、选中 =
///    secondaryContainer、FAB = primaryContainer 形状变形）；Apple 是恒深色档
///    （[FushiAppleDarkTier]）的浮动材质胶囊——漫画 chrome 恒压在页图上。墨水屏换
///    实色 + 描边、无阴影、无动效。
///
/// 两种形态由页面决定、本组件只管画：
///  * 固定（`floating == false`）：胶囊所在的整条区域占布局，页面把正文 WebView
///    往下 / 往上让 [mangaChromeTopInset] / [mangaChromeBottomInset]；
///  * 悬浮（`floating == true`）：盖在正文上，默认收起，正文中央点击唤出、再点
///    一下收起（**只认点击**：指针移动不唤出，唤出后也不自动收起）。
///
/// 显隐动效走 [MangaChromeReveal]（顶部向上、底部向下，M3E spatial 弹簧位移 +
/// 淡入，墨水屏 / 减弱动态效果下瞬间到位）。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_presence.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart'
    show FushiExpressiveLoadingIndicator;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart'
    show FushiJumpProgressMarks;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_trigger_host.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/notice_placement.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart'
    show ShelfCoverFrame;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/media/manga/manga_bubble_zoom_js.dart'
    show mangaAppleBubbleZoomButtonCss, mangaMaterialBubbleZoomButtonCss;

/// 胶囊离屏幕左 / 右边的距离（M3E floating toolbar 规格离窗口边 16，手机上收到
/// 12 给标题胶囊多留一点字宽）。
const double kMangaChromeEdgeInset = 12;

/// 顶部一排胶囊（返回 / 标题 / 动作组）的占位高：与小说阅读器同一条
/// [FushiFloatingTopBar] 的紧凑胶囊同高（MD3 56 按 [kFushiFloatingCapsuleScale]
/// 缩到 48 画；Apple 44 / 36），占位按未缩的 56 留，与小说
/// `kReaderFloatingHeaderExtent`（8 + 56 + 8）同一口径。
const double kMangaChromeTopPillHeight = kFushiFloatingToolbarCompactExtent;

/// 顶部胶囊上 / 下方留白。
const double kMangaChromeTopGap = 8;

/// 顶栏占位高（不含系统状态栏）= 上留白 + 胶囊 + 下留白。固定态正文让位的高度
/// 与画出的高度是**同一个常量**（EPUB 顶栏 BUG-2387 同款铁律）。
const double kMangaChromeBarHeight =
    kMangaChromeTopGap + kMangaChromeTopPillHeight + kMangaChromeTopGap;

/// 底部页码滑块胶囊的高度：放得下 M3 Expressive 滑块 44 高的竖条手柄。
const double kMangaChromeBottomPillHeight = 52;

/// 滑块胶囊与下方悬浮工具栏之间的间距。
const double kMangaChromeBottomStackGap = 8;

/// 底部悬浮工具栏的高度（M3E floating toolbar 规格 64，与小说阅读器底栏同高）。
const double kMangaChromeToolbarHeight = 64;

/// 底部胶囊下方留白（离系统手势区）。
const double kMangaChromeBottomGap = 16;

/// 底栏占位高（不含系统手势区）= 上留白 + 滑块胶囊 + 间距 + 工具栏 + 下留白。
const double kMangaChromeBottomBarHeight =
    kMangaChromeTopGap +
    kMangaChromeBottomPillHeight +
    kMangaChromeBottomStackGap +
    kMangaChromeToolbarHeight +
    kMangaChromeBottomGap;

/// 底部滑块胶囊 / 工具栏的最大宽度。
const double kMangaChromeBottomMaxWidth = 720;

/// 胶囊圆角（M3 Expressive 的 extra-large 28）。
const double kMangaChromePillRadius = 28;

/// 固定态下正文 WebView 顶部让出的高度（纯函数，单测钉住）。
///
///  * 悬浮 / 界面被隐藏（M 键）→ 0：正文全出血；
///  * 固定且界面可见 → 状态栏 + 顶栏占位高。正文让位的高度**必须**等于顶栏画出的
///    高度（同一个常量），否则页图第一行会压在栏下（EPUB 顶栏 BUG-2387 同款铁律）。
double mangaChromeTopInset({
  required bool floating,
  required bool chromeVisible,
  required double statusBarInset,
}) {
  if (floating || !chromeVisible) return 0;
  return statusBarInset + kMangaChromeBarHeight;
}

/// 固定态下正文 WebView 底部让出的高度（纯函数，单测钉住）。
///
/// 与 [mangaChromeTopInset] 同构、同理由：让位高度**必须**等于底栏画出的高度
/// （同一个常量 + 同一个系统手势区 inset），否则页图最后一行会压在栏下。
///
/// [contentReady] == false 时底栏不画（没有正文就没有可跳的页、工具栏动作也无
/// 意义），故也不让位。
double mangaChromeBottomInset({
  required bool floating,
  required bool chromeVisible,
  required bool contentReady,
  required double gestureInset,
}) {
  if (floating || !chromeVisible || !contentReady) return 0;
  return gestureInset + kMangaChromeBottomBarHeight;
}

/// 当前是否该画顶栏（纯函数）。
///
///  * 界面被用户隐藏（M 键，[chromeVisible] == false）→ 不画；
///  * 固定态 → 画；
///  * 悬浮态 → 唤出中（[transientVisible]）才画——**但没有正文时无条件画**
///    （[contentReady] == false：加载失败 / 本章未下载）。悬浮态的唤出手势是正文
///    WebView 的中央点击，没有正文就没有那条通道（顶边悬停热区已按「只认点击」
///    的口径删掉），返回键一收就再也叫不回来（iOS 没有系统返回键 +
///    `PopScope(canPop: false)` 关掉了侧滑，只能杀进程）。出口不随内容存亡，也不
///    随形态收起。
bool mangaChromeBarPainted({
  required bool floating,
  required bool chromeVisible,
  required bool transientVisible,
  required bool contentReady,
}) {
  if (!chromeVisible) return false;
  return !floating || transientVisible || !contentReady;
}

/// 「滚动收起界面」（JS `onMangaReaderHide`）落到哪一层显隐上。
enum MangaScrollHideEffect {
  /// 不动。
  none,

  /// 收起悬浮态点出来的临时底栏（不动 M 键的持久隐藏）。
  hideTransient,

  /// 切换固定态的界面显隐（与 M 键同一状态）。
  togglePersistent,
}

/// 「滚动收起界面」的落点（纯函数，[hide] = 往下滚）。
///
///  * 固定态：就是界面显隐——往下滚隐藏、往上滚显示，已在目标状态时不动；
///  * 悬浮态：只收起临时底栏，**绝不**改持久隐藏 [chromeVisible]。悬浮态唯一的唤出
///    手段是点正文中央，它在 [chromeVisible] 为 false 时是 no-op；此前滚动一收就把它
///    置 false，点击再也叫不出底栏（反馈 Yh8ukM6J_i：切到条漫后回不去）。往上滚在
///    悬浮态不唤出——点击是悬浮底栏唯一的开关。
MangaScrollHideEffect mangaScrollHideEffect({
  required bool floating,
  required bool chromeVisible,
  required bool hide,
}) {
  if (floating) {
    return hide
        ? MangaScrollHideEffect.hideTransient
        : MangaScrollHideEffect.none;
  }
  return chromeVisible == hide
      ? MangaScrollHideEffect.togglePersistent
      : MangaScrollHideEffect.none;
}

/// 漫画 chrome（工具栏 / 胶囊 / 气泡 / 角标）的设计系统契约：配色取值 + 两套结构
/// 不同处的行为。按设计系统只建一套（[MangaChromeSkin.of]），调用方只读取值、调
/// 行为，不拿「是哪套皮肤」去分支（O2；契约不对外给布尔，BUG-5867）。
///
///  * MD3：跟随 app 主题的 surfaceContainer 族（浮动工具栏本就是一块独立的
///    表面，压在任何底色的页图上都读得清）；墨水屏实色 + 描边、无阴影；
///  * Apple：chrome 恒压在页图上，取**深色档**系统色（[appleDarkColorsOf]），
///    不跟随 app 亮暗——浅色主题下的单色强调色是黑，画在深色玻璃上等于隐形。
@immutable
sealed class MangaChromeSkin implements FushiSkinStyle {
  const MangaChromeSkin({
    required this.foreground,
    required this.secondaryForeground,
    required this.accent,
    required this.onAccent,
    required this.warning,
    required this.container,
    required this.tonal,
    required this.onTonal,
    required this.outline,
    required this.groupDivider,
    required this.chipFill,
    required this.badgeFill,
    required this.hiddenBadgeFill,
    required this.sliderInactive,
    required this.sliderActive,
    required this.statusChipForeground,
    required this.badgeForeground,
    required this.hiddenBadgeForeground,
    required this.bubbleFill,
    required this.bubbleForeground,
  });

  /// 当前设计系统下的契约实现。
  static MangaChromeSkin of(BuildContext context) =>
      fushiStyleBySkin<MangaChromeSkin>(
        context,
        material: () => _MaterialMangaChromeSkin.resolve(context),
        apple: () => _AppleMangaChromeSkin.resolve(context),
      );

  final Color foreground;
  final Color secondaryForeground;

  /// 开关型动作开启态 / 当前页高亮的强调色（MD3 primary；Apple 深色档强调色）。
  final Color accent;
  final Color onAccent;

  /// 降级 / 告警读数色（BUG-1163：推理后端降级必须看得见）。
  final Color warning;

  /// 浮动胶囊的实色底（MD3 surfaceContainer；Apple 玻璃回落色）。
  final Color container;

  /// tonal 圆钮 / 状态胶囊底（MD3 secondaryContainer；Apple systemFill）。
  final Color tonal;
  final Color onTonal;

  /// 墨水屏描边。
  final Color outline;

  /// 顶栏动作组之间的竖分隔。
  final Color groupDivider;

  /// 页码胶囊的填充。
  final Color chipFill;

  /// OCR 进度浮标底。
  final Color badgeFill;

  /// 隐藏界面时页码角标底。
  final Color hiddenBadgeFill;

  /// 底栏 slider 未填段；null = 跟主题（MD3 原样）。
  final Color? sliderInactive;

  /// 底栏 slider 已填段；null = 跟主题（MD3 原样；Apple 压在深色玻璃上换深色档强调色）。
  final Color? sliderActive;

  /// 顶栏状态胶囊（非告警时）的字色。
  final Color statusChipForeground;

  /// OCR 进度浮标（非告警时）的字色。
  final Color badgeForeground;

  /// 隐藏界面时页码角标的字色。
  final Color hiddenBadgeForeground;

  /// 滑块拖动气泡的底色与字色。
  final Color bubbleFill;
  final Color bubbleForeground;

  /// 浮动胶囊的表面背景（[MangaChromeSurface] 画在子树背后的那一层）。
  Widget surfaceBackground(
    BuildContext context, {
    required double radius,
    required bool elevated,
  });

  /// OCR 进度浮标的胶囊表面（[warning] = 加速降级的告警态）。
  Widget badgeSurface({
    required double radius,
    required bool warning,
    required Widget child,
  });

  /// OCR 报错提示的表面。
  Widget errorSurface(Widget child);

  /// 底栏当前页读数的可点小胶囊（点开跳页框）。
  Widget pageReadoutChip({required VoidCallback onTap, required Widget child});

  /// 底栏页码滑块的外层装饰（尺寸档 / 刻度点 / 系统气泡）。
  Widget decorateSlider(BuildContext context, Widget slider);

  /// 滑块两侧的上 / 下一章按钮。
  Widget chapterButton({
    required Key key,
    required IconData icon,
    required String? tooltip,
    required VoidCallback onPressed,
  });

  /// 本页主操作（识别框开关）画成底栏 FAB 时返回它；没有 FAB 的设计系统返回 null。
  MangaChromeAction? primaryAsFab(MangaChromeAction primary);

  /// 本页主操作作为工具栏里一颗普通开关按钮时返回它；画成 FAB 的设计系统返回 null。
  MangaChromeAction? primaryInToolbar(MangaChromeAction primary);

  /// 气泡放大浮层角上按钮（「×」收起 / 「⤢」逐格读）的 CSS。
  String bubbleZoomButtonCss({required bool einkMode, required int motionMs});
}

/// M3E（含墨水屏）实现。
final class _MaterialMangaChromeSkin extends MangaChromeSkin {
  const _MaterialMangaChromeSkin({
    required this.scheme,
    required this.eink,
    required super.foreground,
    required super.secondaryForeground,
    required super.accent,
    required super.onAccent,
    required super.warning,
    required super.container,
    required super.tonal,
    required super.onTonal,
    required super.outline,
    required super.groupDivider,
    required super.chipFill,
    required super.badgeFill,
    required super.hiddenBadgeFill,
    required super.sliderInactive,
    required super.sliderActive,
    required super.statusChipForeground,
    required super.badgeForeground,
    required super.hiddenBadgeForeground,
    required super.bubbleFill,
    required super.bubbleForeground,
  });

  factory _MaterialMangaChromeSkin.resolve(BuildContext context) {
    final bool eink = isEinkTheme(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color onTonal = eink ? cs.onSurface : cs.onSecondaryContainer;
    return _MaterialMangaChromeSkin(
      scheme: cs,
      eink: eink,
      foreground: cs.onSurface,
      secondaryForeground: cs.onSurfaceVariant,
      accent: cs.primary,
      onAccent: cs.onPrimary,
      // BUG-1163：推理后端降级必须看得见——MD3 用 error 角色，墨水屏同样
      // 是高对比的深色字。
      warning: cs.error,
      container: eink ? cs.surface : cs.surfaceContainer,
      tonal: eink ? cs.surface : cs.secondaryContainer,
      onTonal: onTonal,
      outline: cs.outline,
      groupDivider: cs.outlineVariant,
      chipFill: eink ? cs.surface : cs.secondaryContainer,
      badgeFill: eink ? cs.surface : cs.secondaryContainer,
      hiddenBadgeFill: eink
          ? cs.surface
          : cs.surfaceContainer.withValues(alpha: 0.88),
      sliderInactive: null,
      sliderActive: null,
      statusChipForeground: onTonal,
      badgeForeground: onTonal,
      hiddenBadgeForeground: cs.onSurface,
      bubbleFill: eink ? cs.surface : cs.inverseSurface,
      bubbleForeground: eink ? cs.onSurface : cs.onInverseSurface,
    );
  }

  final ColorScheme scheme;

  /// 墨水屏：实色 + 描边、无阴影、无动效。只在本实现内部用。
  final bool eink;

  @override
  Widget surfaceBackground(
    BuildContext context, {
    required double radius,
    required bool elevated,
  }) => Material(
    color: container,
    elevation: eink || !elevated ? 0 : 3,
    shadowColor: scheme.shadow,
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(radius)),
      side: eink ? BorderSide(color: outline) : BorderSide.none,
    ),
    child: const SizedBox.expand(),
  );

  @override
  Widget badgeSurface({
    required double radius,
    required bool warning,
    required Widget child,
  }) => DecoratedBox(
    decoration: ShapeDecoration(
      color: warning
          ? Color.alphaBlend(this.warning.withValues(alpha: 0.14), container)
          : badgeFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(radius)),
        side: eink || warning
            ? BorderSide(color: warning ? this.warning : outline)
            : BorderSide.none,
      ),
      shadows: eink ? const <BoxShadow>[] : kElevationToShadow[2],
    ),
    child: child,
  );

  @override
  Widget errorSurface(Widget child) => DecoratedBox(
    decoration: ShapeDecoration(
      color: Color.alphaBlend(warning.withValues(alpha: 0.14), container),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(20)),
        side: BorderSide(color: warning),
      ),
      shadows: eink ? const <BoxShadow>[] : kElevationToShadow[2],
    ),
    child: child,
  );

  /// Material：secondaryContainer 底 + 按压水波。
  @override
  Widget pageReadoutChip({
    required VoidCallback onTap,
    required Widget child,
  }) => Material(
    color: chipFill,
    shape: StadiumBorder(
      side: eink ? BorderSide(color: outline) : BorderSide.none,
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      key: const ValueKey<String>('manga_page_jump_button'),
      onTap: onTap,
      child: child,
    ),
  );

  /// 一页一格的离散滑块在 40 页上会画出 40 颗刻度点：数值气泡由本栏自己画，
  /// 刻度点与系统气泡都关掉。共享 M3E 滑块尺寸档 xs（16 粗轨道 + 4×44 竖条把手，
  /// 按下 / 拖动时把手收窄到 2——与视频进度条、有声书进度同一套控件规格）。
  @override
  Widget decorateSlider(BuildContext context, Widget slider) => SliderTheme(
    data: fushiSliderSizeTheme(SliderTheme.of(context), FushiSliderSize.xs)
        .copyWith(
          tickMarkShape: SliderTickMarkShape.noTickMark,
          showValueIndicator: ShowValueIndicator.never,
        ),
    child: slider,
  );

  /// MD3：tonal 圆钮（M3 Expressive filled tonal icon button，按压形变）。
  @override
  Widget chapterButton({
    required Key key,
    required IconData icon,
    required String? tooltip,
    required VoidCallback onPressed,
  }) => FushiIconButtonControl.filledTonal(
    key: key,
    tooltip: tooltip,
    icon: FushiIcon(icon, size: 24),
    onPressed: onPressed,
  );

  /// M3E 的本页主操作是底栏 FAB（开 = 圆角方、关 = 圆，弹簧形变）。
  @override
  MangaChromeAction? primaryAsFab(MangaChromeAction primary) => primary;

  @override
  MangaChromeAction? primaryInToolbar(MangaChromeAction primary) => null;

  @override
  String bubbleZoomButtonCss({required bool einkMode, required int motionMs}) =>
      mangaMaterialBubbleZoomButtonCss(einkMode: einkMode, motionMs: motionMs);
}

/// Apple（深色档液态玻璃）实现。
final class _AppleMangaChromeSkin extends MangaChromeSkin {
  const _AppleMangaChromeSkin({
    required super.foreground,
    required super.secondaryForeground,
    required super.accent,
    required super.onAccent,
    required super.warning,
    required super.container,
    required super.tonal,
    required super.onTonal,
    required super.outline,
    required super.groupDivider,
    required super.chipFill,
    required super.badgeFill,
    required super.hiddenBadgeFill,
    required super.sliderInactive,
    required super.sliderActive,
    required super.statusChipForeground,
    required super.badgeForeground,
    required super.hiddenBadgeForeground,
    required super.bubbleFill,
    required super.bubbleForeground,
  });

  factory _AppleMangaChromeSkin.resolve(BuildContext context) {
    // 漫画 chrome 恒压在页图上：取恒深色档色板（单色强调色在深色档取白、
    // 有彩强调色按深色档重建明度，见 [appleDarkColorsOf]）。
    final FushiAppleColors dark = appleDarkColorsOf(context);
    return _AppleMangaChromeSkin(
      foreground: dark.label,
      secondaryForeground: dark.secondaryLabel,
      accent: dark.accent,
      onAccent: appleOnAccent(dark.accent),
      warning: dark.warning,
      container: const Color(0xFF1C1C1E),
      tonal: dark.fill,
      onTonal: dark.label,
      outline: dark.separator,
      groupDivider: dark.separator,
      // 工具栏里的项不带 bezel：页码 / 状态胶囊不铺 systemFill 灰底，悬停由
      // FushiPlainButton 给。
      chipFill: Colors.transparent,
      badgeFill: dark.fill,
      hiddenBadgeFill: const Color(0x991C1C1E),
      sliderInactive: dark.fill,
      // Apple 滑块默认取主题强调色，压在深色玻璃上换成深色档的强调色。
      sliderActive: dark.accent,
      statusChipForeground: dark.secondaryLabel,
      badgeForeground: dark.label,
      hiddenBadgeForeground: dark.secondaryLabel,
      bubbleFill: const Color(0xF21C1C1E),
      bubbleForeground: dark.label,
    );
  }

  /// 深色档液态玻璃（iOS / macOS 上页图是原生平台视图，着色器采不到像素，走
  /// BackdropFilter 回退 + 实色兜底）。
  @override
  Widget surfaceBackground(
    BuildContext context, {
    required double radius,
    required bool elevated,
  }) {
    final bool overPlatformView = fushiGlassOverPlatformView(context);
    return GlassContainer(
      useOwnLayer: true,
      quality: fushiGlassQuality(context, prominent: true),
      settings: overPlatformView
          ? fushiGlassSettingsOverPlatformView(context)
          : fushiGlassSettings(context),
      shape: LiquidRoundedSuperellipse(borderRadius: radius),
      platformViewBackdrop: overPlatformView,
      child: const SizedBox.expand(),
    );
  }

  @override
  Widget badgeSurface({
    required double radius,
    required bool warning,
    required Widget child,
  }) => MangaChromeSurface(radius: radius, child: child);

  @override
  Widget errorSurface(Widget child) =>
      MangaChromeSurface(radius: 20, child: child);

  /// Apple：无底、按下变淡。
  @override
  Widget pageReadoutChip({
    required VoidCallback onTap,
    required Widget child,
  }) => FushiPlainButton(
    key: const ValueKey<String>('manga_page_jump_button'),
    onPressed: onTap,
    borderRadius: const BorderRadius.all(Radius.circular(999)),
    child: child,
  );

  @override
  Widget decorateSlider(BuildContext context, Widget slider) => slider;

  /// 玻璃胶囊里的按钮不带底（玻璃叠玻璃会出两圈折射边）。
  @override
  Widget chapterButton({
    required Key key,
    required IconData icon,
    required String? tooltip,
    required VoidCallback onPressed,
  }) => FushiIconButtonControl(
    key: key,
    tooltip: tooltip,
    color: foreground,
    icon: FushiIcon(icon, size: 24),
    onPressed: onPressed,
  );

  /// Apple 没有 FAB。
  @override
  MangaChromeAction? primaryAsFab(MangaChromeAction primary) => null;

  /// 识别框开关是工具栏里一颗普通开关按钮（开 = 强调色字形，悬浮工具栏的 Apple
  /// 选中态），位置按用户的工具栏布局。
  @override
  MangaChromeAction? primaryInToolbar(MangaChromeAction primary) => primary;

  @override
  String bubbleZoomButtonCss({required bool einkMode, required int motionMs}) =>
      mangaAppleBubbleZoomButtonCss(einkMode: einkMode, motionMs: motionMs);
}

/// 浮在页图上的一块胶囊表面：MD3 = surfaceContainer + elevation 3（墨水屏实色 +
/// 描边、无阴影）；Apple = 深色档液态玻璃（iOS / macOS 上页图是原生平台视图，
/// 着色器采不到像素，走 BackdropFilter 回退 + 实色兜底）。
///
/// 结构恒定：表面永远画在子树**背后**的兄弟层（[Stack] + [Positioned.fill]），
/// 子树永远挂在同一个位置——切换设计系统 / 亮暗只换背景叶子，不增删父包装层
/// （否则会触发 `_elements.contains` 断言、丢掉按钮的焦点与悬停态）。
class MangaChromeSurface extends StatelessWidget {
  const MangaChromeSurface({
    super.key,
    required this.child,
    this.radius = kMangaChromePillRadius,
    this.elevated = true,
  });

  final Widget child;
  final double radius;

  /// 是否带投影（固定态的胶囊贴在让出的区域里，不必再「浮」起来）。
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final Widget background = MangaChromeSkin.of(
      context,
    ).surfaceBackground(context, radius: radius, elevated: elevated);
    return FushiMenuTriggerHost(
      child: Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: <Widget>[
          Positioned.fill(child: IgnorePointer(child: background)),
          // 玻璃底由库自己淡，叠在上面的按钮跟同一条进度（见 [MangaChromeReveal]）。
          FushiGlassPresenceFade(child: child),
        ],
      ),
    );
  }
}

/// chrome 的显隐动效：显示时 fade + slide 进场（[fromTop] 自上而下 / 否则自下而
/// 上），隐藏时反向退场，退场播完才卸载子树。
///
/// 位移走 M3 Expressive 的 spatial 弹簧（与小说阅读器悬浮工具栏同一套
/// [FushiSpring] 物理：进场带一点回弹的落位，退场同一弹簧收回）；透明度钳在
/// 0..1，所以回弹只体现在位移上。墨水屏与系统「减弱动态效果」下
/// （[fushiMotionEnabled] == false）瞬间到位。退场途中子树 [IgnorePointer] +
/// [ExcludeFocus]：正在消失的按钮不该再被点到或 Tab 到。首次挂载即可见时不播
/// 进场（打开书时栏已在位）。
class MangaChromeReveal extends StatefulWidget {
  const MangaChromeReveal({
    super.key,
    required this.visible,
    required this.child,
    this.fromTop = true,
  });

  final bool visible;
  final bool fromTop;
  final Widget child;

  @override
  State<MangaChromeReveal> createState() => _MangaChromeRevealState();
}

/// 漫画 chrome 显隐用的弹簧：M3E default spatial（阻尼比 0.8 档，轻微回弹）。与
/// 小说阅读器 `FushiChromeReveal` 同参，两种阅读器的栏落位手感一致。
final SpringDescription kMangaChromeRevealSpring =
    SpringDescription.withDampingRatio(mass: 1, stiffness: 520, ratio: 0.82);

class _MangaChromeRevealState extends State<MangaChromeReveal>
    with SingleTickerProviderStateMixin {
  late final FushiSpring _spring = FushiSpring(
    vsync: this,
    initial: widget.visible ? 1 : 0,
    spring: kMangaChromeRevealSpring,
  );

  /// 退场 / 进场时的位移（逻辑像素）。
  static const double _travel = 24;

  @override
  void didUpdateWidget(MangaChromeReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    _spring.animateTo(
      widget.visible ? 1 : 0,
      animate: fushiMotionEnabled(context),
    );
  }

  @override
  void dispose() {
    _spring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _spring.animation,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double t = _spring.value;
        // 弹簧收回时会略微越过 0（欠阻尼）；越过即视为退场播完，卸载子树。
        if (!widget.visible && t <= 0.001) {
          return const SizedBox.shrink();
        }
        final double direction = widget.fromTop ? -1 : 1;
        return IgnorePointer(
          ignoring: !widget.visible,
          child: ExcludeFocus(
            excluding: !widget.visible,
            // 玻璃安全的淡出（[fushiChromeFade]）：Apple 的玻璃栏不能包进 Opacity。
            child: fushiChromeFade(
              context,
              t.clamp(0.0, 1.0),
              // 登记成通知要让开的 chrome（用户 2026-11-22：有声模式下制卡结果卡
              // 压在底部播放条上）。包在位移外面，见 [FushiNoticeObstacle]。
              FushiNoticeObstacle(
                presence: t.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, (1 - t) * _travel * direction),
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 漫画 chrome 里的一颗动作放在哪儿（与小说阅读器同一套信息架构：阅读中高频的
/// 在底部悬浮工具栏，其余在右上角动作胶囊）。
enum MangaChromeSlot {
  /// 右上角动作胶囊：状态型 / 页面级 / 低频动作（整卷 OCR 取消、窗口全屏、全部
  /// 设置、识别本卷、回到开头、隐藏界面）。**默认全部平铺**，宽度放不下时按
  /// [MangaChromeAction.priority] 从低到高收进「⋯」（[MangaReaderTopBar]）。
  top,

  /// 底部悬浮工具栏（拇指区）：阅读中高频动作（章节 / 页面一览 / 阅读模式 /
  /// 单双页 / 翻页方向 / 快捷设置）。窄屏放不下时按 [MangaChromeAction.priority]
  /// 从低到高降到右上角动作胶囊。
  toolbar,

  /// 「更多」菜单：恒在右上角「⋯」里（用户在工具栏布局里放进「更多」的按钮），
  /// 不参与平铺测宽。
  overflow,
}

/// chrome 里的一颗动作。[active] 是「开关型」动作的当前态（选中底 + 更多菜单
/// 打勾）。
class MangaChromeAction {
  const MangaChromeAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.key,
    this.slot = MangaChromeSlot.toolbar,
    this.priority = 0,
    this.active = false,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Key? key;

  /// 放在哪儿（见 [MangaChromeSlot]）。
  final MangaChromeSlot slot;

  /// 保留优先级：越大越晚被收起（底部工具栏放不下时越晚降到顶栏；顶栏放不下时
  /// 越晚收进「⋯」，也越靠左）。
  final int priority;

  /// 开关型动作当前处于开启态：选中底色，「⋯」菜单里带勾。
  final bool active;

  /// 忙碌中：图标位画 Expressive 加载指示（例如整卷 OCR 进行中）。
  final bool busy;

  /// 转成共享悬浮工具栏的项描述（小说阅读器同一组件）。
  FushiToolbarItem toToolbarItem() => FushiToolbarItem(
    key: key,
    icon: icon,
    label: label,
    selected: active && !busy,
    busy: busy,
    onPressed: onPressed,
  );
}

/// 工具栏一颗按钮占的宽（48 的图标按钮；纯图标，不再有带标签的等宽格）。
const double kMangaToolbarItemWidth = 48;

/// FAB 尺寸（M3E 工具栏配对 FAB 的 56 档）。
const double kMangaToolbarFabSize = 56;

/// 悬浮工具栏按 [groups] 画出来的宽度（纯函数，单测钉住）：两端内边距 + 按钮 +
/// 项间距 + FAB（含间距）。纯图标工具栏把各组摊平成一排、不画组间分隔线（与小说
/// 阅读器底栏一致），所以组只是声明顺序，不占宽。
double mangaToolbarWidth({
  required List<List<MangaChromeAction>> groups,
  bool hasFab = false,
}) {
  int count = 0;
  for (final List<MangaChromeAction> g in groups) {
    count += g.length;
  }
  double width = 2 * kFushiFloatingToolbarPadding;
  if (count > 0) {
    width +=
        count * kMangaToolbarItemWidth +
        (count - 1) * kFushiFloatingToolbarItemGap;
  }
  if (hasFab) width += kFushiFloatingToolbarFabGap + kMangaToolbarFabSize;
  return width;
}

/// [planMangaChrome] 的结果：每颗动作最终画在哪儿。
@immutable
class MangaChromePlan {
  const MangaChromePlan({
    required this.top,
    required this.toolbar,
    this.overflow = const <MangaChromeAction>[],
  });

  /// 右上角动作胶囊的全部动作，按 [MangaChromeAction.priority] 从高到低（同优先级
  /// 保持声明顺序）：[MangaChromeSlot.top] + 底部工具栏放不下降下来的。顶栏按真实
  /// 宽度决定平铺几颗，其余进「⋯」（[MangaReaderTopBar]）。
  final List<MangaChromeAction> top;

  /// 底部悬浮工具栏的分组（空组已剔除；画出来时摊平成一排）。
  final List<List<MangaChromeAction>> toolbar;

  /// 恒在「⋯」里的动作（[MangaChromeSlot.overflow]，按声明顺序）。
  final List<MangaChromeAction> overflow;
}

/// 按**真实宽度**把动作分到右上角动作胶囊 / 底部工具栏（纯函数，单测钉住）。
///
///  1. [groups] 是页面声明的全部动作（按组、组内按序）；[MangaChromeSlot.top] 恒在
///     右上角（**保持声明顺序**——那是用户在工具栏布局里排的顺序）；
///     [MangaChromeSlot.overflow] 恒在「⋯」里；
///  2. [MangaChromeSlot.toolbar] 动作排进底部纯图标工具栏；
///  3. 工具栏（含 FAB）超出可用宽（屏宽 − 两侧边距，封顶
///     [kMangaChromeBottomMaxWidth]）时，按 [MangaChromeAction.priority] 从低到高
///     （同优先级先降靠后的）逐个降到右上角，直到放得下；降空也不报错。降下来的
///     动作按优先级插进右上角：插在第一颗优先级更低（或同优先级的原顶栏动作）之前
///     ——顶栏动作本身按优先级从高到低声明时（出厂布局），结果与「整体按优先级稳定
///     排序」逐字相同。
///
/// 右上角那一排**默认全部平铺**——要不要收进「⋯」不在这里定，由顶栏按自己拿到的
/// 真实宽度、经共享的 [FushiTopBarOverflowFit] 决定。
MangaChromePlan planMangaChrome({
  required double width,
  required List<List<MangaChromeAction>> groups,
  bool hasFab = false,
}) {
  final List<MangaChromeAction> actions = <MangaChromeAction>[
    for (final List<MangaChromeAction> g in groups) ...g,
  ];
  final double available = math.min(
    kMangaChromeBottomMaxWidth,
    math.max(0, width - 2 * kMangaChromeEdgeInset),
  );
  final List<List<MangaChromeAction>> kept = <List<MangaChromeAction>>[
    for (final List<MangaChromeAction> g in groups)
      if (g.any((MangaChromeAction a) => a.slot == MangaChromeSlot.toolbar))
        <MangaChromeAction>[
          for (final MangaChromeAction a in g)
            if (a.slot == MangaChromeSlot.toolbar) a,
        ],
  ];
  final Set<MangaChromeAction> demoted = <MangaChromeAction>{};
  while (mangaToolbarWidth(groups: kept, hasFab: hasFab) > available) {
    MangaChromeAction? victim;
    for (final List<MangaChromeAction> g in kept) {
      for (final MangaChromeAction a in g) {
        if (victim == null || a.priority <= victim.priority) victim = a;
      }
    }
    if (victim == null) break;
    for (final List<MangaChromeAction> g in kept) {
      g.remove(victim);
    }
    kept.removeWhere((List<MangaChromeAction> g) => g.isEmpty);
    demoted.add(victim);
  }
  // 右上角：顶栏动作保持声明顺序（用户排的），降下来的按优先级插进去：插在第一颗
  // 优先级更低、或同优先级的原顶栏动作之前（同优先级的先降者在前）。
  final List<MangaChromeAction> top = <MangaChromeAction>[
    for (final MangaChromeAction a in actions)
      if (a.slot == MangaChromeSlot.top) a,
  ];
  final Set<MangaChromeAction> pinnedTop = top.toSet();
  for (final MangaChromeAction a in actions) {
    if (!demoted.contains(a)) continue;
    int at = top.length;
    for (int i = 0; i < top.length; i++) {
      final MangaChromeAction other = top[i];
      if (other.priority < a.priority ||
          (other.priority == a.priority && pinnedTop.contains(other))) {
        at = i;
        break;
      }
    }
    top.insert(at, a);
  }
  return MangaChromePlan(
    top: top,
    toolbar: kept,
    overflow: <MangaChromeAction>[
      for (final MangaChromeAction a in actions)
        if (a.slot == MangaChromeSlot.overflow) a,
    ],
  );
}

/// 顶部悬浮条：`(←)  (标题 / 副标题 · 状态)  ………  ( ↶ ↷ | 动作 · ⋯ )`。
///
/// **就是小说阅读器的那条顶栏**（[FushiFloatingTopBar]，反馈 -JpWlEuH5N「漫画与
/// 小说阅读器顶栏统一」）：同一个组件、同一套胶囊尺寸（MD3 紧凑 56 按
/// [kFushiFloatingCapsuleScale] 缩、Apple 44 / 36）、同一套「默认平铺、放不下从
/// 最低优先级起收进 ⋯」测宽、同一种 Apple 标题垫底胶囊
/// （[FushiFloatingTopBar.titleBacking]：顶栏压在页图上，标题必须垫底才看得清）。
/// 本类只负责漫画这边的装配：
///
///  * [MangaChromeAction] → [FushiToolbarItem]（忙碌态 = 图标位转圈）；
///  * 状态件（分镜状态胶囊 / debug 命中信息）挂进标题胶囊尾部；
///  * 跳转记录的返回 / 前进恒平铺（[FushiFloatingTopBar.pinnedActions]）；
///  * 外框：系统状态栏 + [kMangaChromeBarHeight] 的固定占位（固定态正文让位的
///    高度与画出的高度同一个常量）、左右 [kMangaChromeEdgeInset]，与小说顶栏一样
///    铺满全宽、桌面宽屏也不限宽居中（反馈 se4AshgQ7s）；Apple 走深色层级（页图上
///    的 chrome）。
///
/// 标题胶囊可点（[onTitleTap]：书架在线条目 = 章节目录，本地卷 = 页面一览——与
/// 小说「点标题 = 打开导航」同一口径）。
class MangaReaderTopBar extends StatelessWidget {
  const MangaReaderTopBar({
    super.key,
    required this.title,
    required this.onBack,
    required this.backTooltip,
    required this.floating,
    this.subtitle,
    this.onTitleTap,
    this.titleTooltip,
    this.status,
    this.actions = const <MangaChromeAction>[],
    this.overflowActions = const <MangaChromeAction>[],
    this.jumpItems = const <FushiToolbarItem>[],
  });

  /// 主标题（章节名 / 卷名）；空串且无副标题、无状态件时不画标题胶囊。
  final String title;

  /// 副标题（作品名）；null / 空串不画第二行。
  final String? subtitle;
  final VoidCallback onBack;
  final String backTooltip;

  /// 点标题胶囊：章节目录 / 页面一览；null = 标题不可点。
  final VoidCallback? onTitleTap;
  final String? titleTooltip;

  /// 标题胶囊尾部的状态件（分镜状态胶囊 / debug 命中信息）。
  final Widget? status;

  /// 右侧动作，按优先级从高到低（[MangaChromePlan.top]）。放得下的平铺，其余
  /// 进「⋯」。
  final List<MangaChromeAction> actions;

  /// 恒在「⋯」里的动作（[MangaChromePlan.overflow]）：排在放不下的 [actions]
  /// 之后；非空时「⋯」常驻，测宽时把它算进去。
  final List<MangaChromeAction> overflowActions;

  /// 「跳转记录」的返回 / 前进图标（[jumpHistoryToolbarItems]）：动作区最前面
  /// 一组、恒平铺（所有者 2026-11-02「窄屏也放得下、不收起」）——名额不够时让
  /// 标题胶囊收窄、普通动作收进「⋯」。
  final List<FushiToolbarItem> jumpItems;

  /// 悬浮态：胶囊浮在页图上；固定态：胶囊画在让出的区域里（两种形态外观一致，
  /// 只差正文让不让位）。
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final double statusBar = MediaQuery.paddingOf(context).top;
    return FushiAppleDarkTier(
      child: Padding(
        padding: EdgeInsets.only(top: statusBar),
        child: SizedBox(
          height: kMangaChromeBarHeight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              kMangaChromeEdgeInset,
              kMangaChromeTopGap,
              kMangaChromeEdgeInset,
              kMangaChromeTopGap,
            ),
            child: Align(
              alignment: Alignment.topCenter,
              // 栏高固定（固定态正文按同一常量让位）：两行标题在极大字号
              // （2.0）下会竖向撑破，所以顶栏字号封顶 1.3 倍（工具栏标签同款
              // 口径），更大的字号只放大正文。
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.3,
                child: FushiFloatingTopBar(
                  leading: <FushiToolbarItem>[
                    fushiBackToolbarItem(
                      context,
                      key: const ValueKey<String>('manga_reader_back_button'),
                      label: backTooltip,
                      onPressed: onBack,
                    ),
                  ],
                  title: title,
                  subtitle: subtitle ?? '',
                  titleTrailing: status,
                  onTitleTap: onTitleTap,
                  titleTooltip: titleTooltip,
                  titleBacking: true,
                  pinnedActions: jumpItems,
                  actions: <List<FushiToolbarItem>>[
                    <FushiToolbarItem>[
                      for (final MangaChromeAction a in actions)
                        a.toToolbarItem(),
                    ],
                  ],
                  menu: <FushiToolbarItem>[
                    for (final MangaChromeAction a in overflowActions)
                      a.toToolbarItem(),
                  ],
                  overflowKey: kMangaChromeOverflowKey,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 漫画顶栏「⋯」按钮的键（测试与焦点驱动集成测试按它定位）。菜单项的键是
/// `<动作键>_menu_item`（[fushiToolbarMenuItemKey]）。
const ValueKey<String> kMangaChromeOverflowKey = ValueKey<String>(
  'manga_chrome_overflow',
);

/// 底部悬浮工具栏：M3E floating toolbar（纯图标按钮胶囊 + 配对 FAB），居中。
///
/// 直接复用共享的 [FushiFloatingToolbar]（与小说阅读器底栏同一组件、同一形态）：
/// 纯图标 48dp 按钮，名称进 tooltip 与无障碍语义（Semantics label = 原文案），各组
/// 摊平成一排、不画组间竖分隔线（用户 2026-10-06「漫画阅读器底栏也改成纯图标」）。
/// [fab] 是本页主操作（识别框开关：开 = 圆角方、关 = 圆，M3E 形状变形），挂在胶囊
/// 外侧（键 `manga_reader_toolbar` 只包工具栏胶囊本身）。
class MangaReaderToolbar extends StatelessWidget {
  const MangaReaderToolbar({super.key, required this.groups, this.fab});

  final List<List<MangaChromeAction>> groups;
  final Widget? fab;

  @override
  Widget build(BuildContext context) {
    final List<FushiToolbarItem> items = <FushiToolbarItem>[
      for (final List<MangaChromeAction> g in groups)
        for (final MangaChromeAction a in g) a.toToolbarItem(),
    ];
    final Widget? fabWidget = fab;
    return SizedBox(
      height: kMangaChromeToolbarHeight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (items.isNotEmpty)
            KeyedSubtree(
              key: const ValueKey<String>('manga_reader_toolbar'),
              child: FushiFloatingToolbar(
                groups: <List<FushiToolbarItem>>[items],
              ),
            ),
          if (fabWidget != null) ...<Widget>[
            if (items.isNotEmpty)
              const SizedBox(width: kFushiFloatingToolbarFabGap),
            fabWidget,
          ],
        ],
      ),
    );
  }
}

/// 底部 chrome 的整块：`滑块胶囊` 叠在 `悬浮工具栏 + FAB` 上方，居中、限宽，
/// 自己让出系统手势区。高度恒为手势区 + [kMangaChromeBottomBarHeight]（固定态正文
/// 让位量与画出高度同源）；没有滑块（单页书）时那一行留空，工具栏不跳位。
class MangaReaderBottomChrome extends StatelessWidget {
  const MangaReaderBottomChrome({
    super.key,
    required this.slider,
    required this.toolbar,
  });

  final Widget slider;
  final Widget toolbar;

  @override
  Widget build(BuildContext context) {
    final double bottomInset = MediaQuery.paddingOf(context).bottom;
    return FushiAppleDarkTier(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: SizedBox(
          height: kMangaChromeBottomBarHeight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              kMangaChromeEdgeInset,
              kMangaChromeTopGap,
              kMangaChromeEdgeInset,
              kMangaChromeBottomGap,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                SizedBox(
                  height: kMangaChromeBottomPillHeight,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: kMangaChromeBottomMaxWidth,
                      ),
                      child: slider,
                    ),
                  ),
                ),
                const SizedBox(height: kMangaChromeBottomStackGap),
                SizedBox(
                  height: kMangaChromeToolbarHeight,
                  child: Center(child: toolbar),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 顶栏标题旁的小状态胶囊（分镜导航状态 / debug 命中信息）。MD3 = tonal 全圆角
/// 胶囊；Apple = systemFill 淡底。[warning] 时用告警色（BUG-1163：降级必须看得见）。
class MangaChromeStatusChip extends StatelessWidget {
  const MangaChromeStatusChip({
    super.key,
    required this.text,
    this.warning = false,
  });

  final String text;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final MangaChromeSkin colors = MangaChromeSkin.of(context);
    final Color fg = warning ? colors.warning : colors.statusChipForeground;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: ShapeDecoration(
        color: warning ? fg.withValues(alpha: 0.16) : colors.tonal,
        shape: StadiumBorder(
          side: isEinkTheme(context) ? BorderSide(color: fg) : BorderSide.none,
        ),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: fg,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

/// 贴边浮标藏到屏幕外的那段宽度：胶囊右侧圆角整段推出屏幕，露在屏内的只剩
/// 左侧圆角 + 平直右缘，看上去是从屏幕边上长出来的小标签。
const double kMangaOcrDockedTuck = 14;

/// 整卷 OCR 进度胶囊（`OCR 19/182 · DirectML`），挂在页面右上角、顶栏下沿。
///
/// 不放进顶栏：悬浮顶栏默认收起、用户也会隐藏界面，进度却要一直看得见（对齐
/// Mangatan / Chimahon）。MD3 = secondaryContainer tonal 胶囊 + Expressive 加载
/// 指示（形变多边形）+ 有总数时底部一条波浪进度；Apple = 深色档玻璃胶囊。
/// [warning] 用告警色（加速降级，BUG-1163：降级必须看得见）。
///
/// [docked] = 贴边形态（反馈 IpdWk54b_G）：只画加载指示 + [shortText] + 细进度条，
/// 贴屏幕右缘，尽量少挡画面；完整读数 [text] 仍作语义标签。
///
/// 浮标只承载**进度**；OCR 报错走 [MangaOcrErrorNotice]，进度浮标被用户隐藏
/// 时报错照常可见。完整形态只是读数，不吃指针事件；贴边形态可交互（反馈
/// PKvHQ-OBcS）：触屏点一下拉出完整胶囊、[kMangaOcrDockedPeekDuration] 后或再点
/// 一下收回，桌面鼠标悬停拉出、移开收回。贴边浮标那一小块因此会吃掉指针事件。
class MangaOcrProgressBadge extends StatefulWidget {
  const MangaOcrProgressBadge({
    super.key,
    required this.text,
    this.shortText,
    this.busy = true,
    this.warning = false,
    this.progress,
    this.docked = false,
  });

  /// 完整读数（完整形态显示它；贴边形态只作语义标签）。
  final String text;

  /// 贴边形态显示的短读数（如 `12/40`）；null = 贴边时只画加载指示。
  final String? shortText;
  final bool busy;
  final bool warning;

  /// 0..1 的整卷进度；null = 不画进度条（排队中 / 不知道总数）。
  final double? progress;

  /// 贴屏幕右缘的紧凑形态。
  final bool docked;

  @override
  State<MangaOcrProgressBadge> createState() => _MangaOcrProgressBadgeState();
}

/// 触屏点开贴边浮标后自动收回的时长。
const Duration kMangaOcrDockedPeekDuration = Duration(seconds: 3);

class _MangaOcrProgressBadgeState extends State<MangaOcrProgressBadge> {
  bool _hovered = false;
  bool _pinned = false;
  Timer? _pinTimer;

  bool get _expanded => widget.docked && (_hovered || _pinned);

  @override
  void didUpdateWidget(MangaOcrProgressBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.docked) {
      _pinTimer?.cancel();
      _hovered = false;
      _pinned = false;
    }
  }

  @override
  void dispose() {
    _pinTimer?.cancel();
    super.dispose();
  }

  void _togglePinned() {
    _pinTimer?.cancel();
    setState(() => _pinned = !_pinned);
    if (_pinned) {
      _pinTimer = Timer(kMangaOcrDockedPeekDuration, () {
        if (mounted) setState(() => _pinned = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget badge = FushiAppleDarkTier(
      child: Builder(
        builder: (BuildContext context) {
          final MangaChromeSkin colors = MangaChromeSkin.of(context);
          final Color fg = widget.warning
              ? colors.warning
              : colors.badgeForeground;
          return FushiAnimatedSize(
            alignment: Alignment.centerRight,
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            child: widget.docked && !_expanded
                ? _buildDocked(context, colors, fg)
                : _buildFull(context, colors, fg),
          );
        },
      ),
    );
    if (!widget.docked) return IgnorePointer(child: badge);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _togglePinned,
        child: badge,
      ),
    );
  }

  String get text => widget.text;
  String? get shortText => widget.shortText;
  bool get busy => widget.busy;
  bool get warning => widget.warning;
  double? get progress => widget.progress;

  Widget _surface(MangaChromeSkin colors, double radius, Widget content) =>
      colors.badgeSurface(radius: radius, warning: warning, child: content);

  Widget _buildFull(BuildContext context, MangaChromeSkin colors, Color fg) {
    final double? value = progress;
    final Widget content = Padding(
      padding: EdgeInsets.fromLTRB(busy ? 6 : 14, 6, 14, value == null ? 6 : 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (busy) ...<Widget>[
                FushiExpressiveLoadingIndicator(size: 24, color: fg),
                const SizedBox(width: 4),
              ],
              // Flexible 让 maxLines / 省略号在有界宽度里真正生效。
              Flexible(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (value != null) ...<Widget>[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 120),
              child: FushiLinearProgressIndicator(
                value: value.clamp(0.0, 1.0),
                color: fg,
                backgroundColor: fg.withValues(alpha: 0.22),
              ),
            ),
          ],
        ],
      ),
    );
    // IntrinsicWidth：胶囊宽随读数走，进度条（stretch）跟读数一样宽，
    // 而不是在 Align 的宽松约束里撑满 360。
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: IntrinsicWidth(child: _surface(colors, 20, content)),
    );
  }

  Widget _buildDocked(BuildContext context, MangaChromeSkin colors, Color fg) {
    final double? value = progress;
    final String? label = shortText;
    final Widget content = Padding(
      // 右侧多留 [kMangaOcrDockedTuck]：那段连同右侧圆角一起推出屏幕。
      padding: EdgeInsets.fromLTRB(
        busy ? 4 : 10,
        4,
        8 + kMangaOcrDockedTuck,
        value == null ? 4 : 6,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (busy) FushiExpressiveLoadingIndicator(size: 18, color: fg),
              if (busy && label != null) const SizedBox(width: 2),
              if (label != null)
                Text(
                  label,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
            ],
          ),
          if (value != null) ...<Widget>[
            const SizedBox(height: 4),
            // 贴边标签只有短读数那么宽：用平直细条（wavy: false 高度恰为线宽），
            // 波浪的上下振幅余量在这么窄的标签里只会把它撑高。
            FushiLinearProgressIndicator(
              value: value.clamp(0.0, 1.0),
              color: fg,
              backgroundColor: fg.withValues(alpha: 0.22),
              wavy: false,
            ),
          ],
        ],
      ),
    );
    // 胶囊整体右移 tuck：右侧圆角落在本框外被 ClipRect 剪掉，框本身贴屏幕右缘。
    return Semantics(
      label: text,
      button: true,
      excludeSemantics: true,
      onTap: _togglePinned,
      child: ClipRect(
        child: Transform.translate(
          offset: const Offset(kMangaOcrDockedTuck, 0),
          child: IntrinsicWidth(child: _surface(colors, 14, content)),
        ),
      ),
    );
  }
}

/// 漫画阅读器的 OCR 报错提示（没有可用引擎等），挂在右上角、进度浮标旁。
///
/// 与 [MangaOcrProgressBadge] 是两个独立部件：报错不是进度的一种状态，用户把进度
/// 浮标隐藏 / 贴边后报错照样完整显示（反馈 IpdWk54b_G，「报错是报错，和进度条
/// 没关系」）。告警色 + 警告图标，文案折两行把原因和解决办法说全；只是读数，
/// 不吃指针事件。
class MangaOcrErrorNotice extends StatelessWidget {
  const MangaOcrErrorNotice({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: FushiAppleDarkTier(
        child: Builder(
          builder: (BuildContext context) {
            final MangaChromeSkin colors = MangaChromeSkin.of(context);
            final Color fg = colors.warning;
            final Widget content = Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 14, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  FushiIcon(FushiIcons.warning, size: 18, color: fg),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            );
            return Semantics(
              liveRegion: true,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: colors.errorSurface(content),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// slider 的物理左端对应第几页（纯函数，单测钉住）。
///
/// RTL（日漫右开本）下页序在视觉上从右往左推进，slider 必须跟着镜像，否则「把滑块
/// 往前推」会倒着翻页。镜像只发生在**显示**层：[MangaReaderBottomBar] 收到的和回调
/// 出去的永远是 0-based 真实页号。
///
/// 返回值是给 [Slider] 用的 0..max 位置值。
double mangaSliderPosition({
  required int pageIndex,
  required int pageCount,
  required bool rtl,
}) {
  if (pageCount <= 1) return 0;
  final int clamped = pageIndex.clamp(0, pageCount - 1);
  return (rtl ? pageCount - 1 - clamped : clamped).toDouble();
}

/// 页号在页码滑块轴上的 0..1 位置（0 = 物理左端；RTL 镜像同 [mangaSliderPosition]），
/// 给「跳转记录」刻度用。1 页及以下没有轴，返回 null。
double? mangaJumpMarkFraction({
  required int pageIndex,
  required int pageCount,
  required bool rtl,
}) {
  if (pageCount <= 1) return null;
  return mangaSliderPosition(
        pageIndex: pageIndex,
        pageCount: pageCount,
        rtl: rtl,
      ) /
      (pageCount - 1);
}

/// [mangaSliderPosition] 的逆：slider 位置 → 0-based 真实页号。
int mangaSliderPageIndex({
  required double position,
  required int pageCount,
  required bool rtl,
}) {
  if (pageCount <= 1) return 0;
  final int slot = position.round().clamp(0, pageCount - 1);
  return rtl ? pageCount - 1 - slot : slot;
}

/// 底部页码滑块胶囊：`( ⏮  3  ━━━━━┃──────  40  ⏭ )`，拖动跳页。浮在底部悬浮
/// 工具栏上方（[MangaReaderBottomChrome] 负责摆位与让出手势区），本组件只画胶囊。
///
/// 此前跳页的唯一入口是顶栏页码胶囊弹出的输入框——要跳到「大概三分之二处」必须先
/// 知道总页数再心算页号。slider 是漫画阅读器的标配（Mihon / Tachiyomi / Kindle 都
/// 有），缺它是用户「本体比 Mihon 薄」的具体一条。
///
/// Material：M3 Expressive 滑块（16 粗轨道 + 4×44 竖条手柄、无刻度点）；Apple：
/// 细线滑块。两端是 tonal 圆钮的上一章 / 下一章（[onPreviousChapter] / [onNextChapter] 为 null 时不画——
/// 本地卷没有「章」）。RTL 下两颗按钮随 slider 一起镜像：左钮恒指向物理左端。
/// 拖动中在手柄上方画一枚数值气泡（`页 / 总页`），有 [pagePreview] 时气泡里带
/// 那一页的缩略图。当前页读数（LTR 在左、RTL 在右）可点（[onPageTap]）：弹出跳页输入框——顶栏不再放页码
/// 胶囊，跳页入口与滑块收在同一块胶囊里。
///
/// 拖动中只更新本地预览，**松手才真跳页**（[onPageCommitted]）：漫画翻页要
/// loadData 重建窗口文档，按住滑块扫过 40 页会连发 40 次重建。
class MangaReaderBottomBar extends StatefulWidget {
  const MangaReaderBottomBar({
    super.key,
    required this.pageCount,
    required this.pageListenable,
    required this.currentPage,
    required this.rtl,
    required this.onPageCommitted,
    this.onPageTap,
    this.pageTapTooltip,
    this.onPreviousChapter,
    this.onNextChapter,
    this.previousChapterTooltip,
    this.nextChapterTooltip,
    this.pagePreview,
    this.bubbleLabel,
    this.jumpMarks,
  });

  /// 整卷总页数；<= 1 时整条栏不画（一页的书没有跳页需求）。
  final int pageCount;

  /// 翻页通知源：只重画本栏，不重建整页（正文是原生 WebView）。
  final Listenable pageListenable;

  /// 当前 0-based 页号，每次 [pageListenable] 触发时重新取。
  final int Function() currentPage;

  /// 右开本：slider 镜像（见 [mangaSliderPosition]）。
  final bool rtl;

  /// 松手时回调，参数是 0-based 真实页号。
  final ValueChanged<int> onPageCommitted;

  /// 点左侧当前页读数：弹出跳页框；null = 读数不可点。
  final VoidCallback? onPageTap;
  final String? pageTapTooltip;

  /// 上一章 / 下一章（阅读顺序）；null = 不画对应按钮。
  final VoidCallback? onPreviousChapter;
  final VoidCallback? onNextChapter;
  final String? previousChapterTooltip;
  final String? nextChapterTooltip;

  /// 拖动气泡里的缩略图（0-based 页号）；返回 null 只画页码。
  final ImageProvider? Function(int pageIndex)? pagePreview;

  /// 气泡文案（0-based 页号 -> 文案）；null = `页 / 总页`。双页模式下页面传
  /// 跨页对的区间（`12-13 / 40`），与页码读数同口径。
  final String Function(int pageIndex)? bubbleLabel;

  /// 「跳转记录」落点刻度（只看不点），值是**滑块轴上**的 0..1 位置（0 = 物理
  /// 左端，RTL 已由页面折算，见 [mangaJumpMarkFraction]）。只含同一话内的点；
  /// null / 两侧皆空 = 不画。
  final ({List<double> back, List<double> forward})? jumpMarks;

  @override
  State<MangaReaderBottomBar> createState() => _MangaReaderBottomBarState();
}

class _MangaReaderBottomBarState extends State<MangaReaderBottomBar> {
  /// 拖动中的 slider 位置；null = 没在拖，读 [MangaReaderBottomBar.currentPage]。
  double? _dragPosition;

  /// slider 轨道两端的内缩（与 [FushiSlider.padding] 同源），气泡按它换算 x。
  static const double _sliderInset = 12;

  @override
  Widget build(BuildContext context) {
    if (widget.pageCount <= 1) return const SizedBox.shrink();
    return FushiAppleDarkTier(
      child: Builder(
        builder: (BuildContext context) {
          final MangaChromeSkin colors = MangaChromeSkin.of(context);
          return FushiFloatingPill(
            key: const ValueKey<String>('manga_reader_slider_pill'),
            color: fushiFloatingToolbarPalette(context).container,
            padding: EdgeInsets.zero,
            child: SizedBox(
              height: kMangaChromeBottomPillHeight,
              child: ListenableBuilder(
                listenable: widget.pageListenable,
                builder: (BuildContext context, Widget? _) =>
                    _buildRow(context, colors),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildRow(BuildContext context, MangaChromeSkin colors) {
    final TextTheme text = Theme.of(context).textTheme;
    final int pageCount = widget.pageCount;
    final double maxPosition = (pageCount - 1).toDouble();
    final double position =
        _dragPosition ??
        mangaSliderPosition(
          pageIndex: widget.currentPage(),
          pageCount: pageCount,
          rtl: widget.rtl,
        );
    final int shownPage =
        mangaSliderPageIndex(
          position: position,
          pageCount: pageCount,
          rtl: widget.rtl,
        ) +
        1;
    final TextStyle? readout = text.labelLarge?.copyWith(
      color: colors.foreground,
      fontWeight: FontWeight.w600,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    // 物理左钮 / 右钮：LTR 左 = 上一章；RTL 页序从右往左推进，左 = 下一章。
    final VoidCallback? leftAction = widget.rtl
        ? widget.onNextChapter
        : widget.onPreviousChapter;
    final VoidCallback? rightAction = widget.rtl
        ? widget.onPreviousChapter
        : widget.onNextChapter;
    final String? leftTooltip = widget.rtl
        ? widget.nextChapterTooltip
        : widget.previousChapterTooltip;
    final String? rightTooltip = widget.rtl
        ? widget.previousChapterTooltip
        : widget.nextChapterTooltip;
    final Widget currentReadout = _pageReadout(
      colors,
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 28),
        child: Text(
          '$shownPage',
          key: const ValueKey<String>('manga_slider_current_page'),
          textAlign: TextAlign.center,
          style: readout,
        ),
      ),
    );
    final Widget totalReadout = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 28),
      child: Text(
        '$pageCount',
        key: const ValueKey<String>('manga_slider_page_count'),
        textAlign: TextAlign.center,
        style: readout?.copyWith(
          color: colors.secondaryForeground,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
    return Row(
      children: <Widget>[
        if (leftAction != null)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: _chapterButton(
              colors,
              key: const ValueKey<String>('manga_reader_chapter_left_button'),
              icon: Icons.skip_previous_rounded,
              tooltip: leftTooltip,
              onPressed: leftAction,
            ),
          )
        else
          const SizedBox(width: 10),
        // 读数跟着页序走：LTR 当前页在左、总页数在右；RTL（右开本）第 1 页在
        // 物理右端，当前页读数也在右、总页数在左（#oOre-vefJy）。
        if (widget.rtl) totalReadout else currentReadout,
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              return Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: <Widget>[
                  _slider(context, colors, position, maxPosition),
                  if (widget.jumpMarks case (
                    back: final List<double> back,
                    forward: final List<double> forward,
                  ) when back.isNotEmpty || forward.isNotEmpty)
                    // 与滑块轨道同宽（两侧同一 [_sliderInset]）、竖直居中。
                    Positioned.fill(
                      key: const ValueKey<String>('manga_slider_jump_marks'),
                      left: _sliderInset,
                      right: _sliderInset,
                      child: FushiJumpProgressMarks(
                        back: back,
                        forward: forward,
                      ),
                    ),
                  if (_dragPosition != null)
                    _bubble(
                      context,
                      colors,
                      width: constraints.maxWidth,
                      height: constraints.maxHeight,
                      fraction: maxPosition <= 0
                          ? 0
                          : (position / maxPosition).clamp(0.0, 1.0),
                      pageIndex: shownPage - 1,
                    ),
                ],
              );
            },
          ),
        ),
        if (widget.rtl) currentReadout else totalReadout,
        if (rightAction != null)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: _chapterButton(
              colors,
              key: const ValueKey<String>('manga_reader_chapter_right_button'),
              icon: Icons.skip_next_rounded,
              tooltip: rightTooltip,
              onPressed: rightAction,
            ),
          )
        else
          const SizedBox(width: 10),
      ],
    );
  }

  /// 当前页读数：可点时是一枚 tonal 小胶囊（Material：secondaryContainer 底 +
  /// 按压水波；Apple：无底、按下变淡），点开跳页框。
  Widget _pageReadout(MangaChromeSkin colors, Widget label) {
    final VoidCallback? onTap = widget.onPageTap;
    if (onTap == null) return label;
    final Widget padded = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: label,
    );
    final Widget chip = colors.pageReadoutChip(onTap: onTap, child: padded);
    final String? tooltip = widget.pageTapTooltip;
    return tooltip == null ? chip : FushiTooltip(message: tooltip, child: chip);
  }

  Widget _slider(
    BuildContext context,
    MangaChromeSkin colors,
    double position,
    double maxPosition,
  ) {
    // 本栏其余部分（气泡、跳转刻度、读数）都按「物理左端起」的 [position]
    // 算；滑块控件本身在 RTL 下包一层 Directionality.rtl、吃逻辑页号（物理
    // 位置的镜像）：这样已读的那段高亮轨道从物理右端（第 1 页）长到把手，
    // 而不是从左端长出一截「未读」高亮（#oOre-vefJy）。拖动 / 方向键方向随之
    // 由控件自己镜像。
    final bool rtl = widget.rtl;
    double toPhysical(double v) => rtl ? maxPosition - v : v;
    Widget slider = FushiSlider(
      key: const ValueKey<String>('manga_page_slider'),
      value: toPhysical(position.clamp(0, maxPosition)),
      max: maxPosition,
      // 已填 / 未填段颜色由契约给（MD3 跟主题；压在深色玻璃上换深色档色）。
      activeColor: colors.sliderActive,
      inactiveColor: colors.sliderInactive,
      // M3 Expressive（2024）滑块：粗轨道 + 竖条手柄。
      year2023: false,
      padding: const EdgeInsets.symmetric(horizontal: _sliderInset),
      // 每一格恰好一页：divisions 缺省时滑块落在页与页之间、拖动读数会跳，
      // 方向键单步也会退化成量程的 5%/10%（200 页一按跳 20 页）。Apple 滑块
      // 两端都要分格——它的刻度点在格距不足 8px 时自己不画，长卷不会糊成一串。
      // 0 / 1 页没有可跳的格（整条栏本就不画），保持 null。
      divisions: widget.pageCount <= 1 ? null : widget.pageCount - 1,
      onChanged: (double v) => setState(() => _dragPosition = toPhysical(v)),
      onChangeEnd: (double v) {
        setState(() => _dragPosition = null);
        widget.onPageCommitted(
          mangaSliderPageIndex(
            position: toPhysical(v),
            pageCount: widget.pageCount,
            rtl: rtl,
          ),
        );
      },
    );
    if (rtl) {
      slider = Directionality(textDirection: TextDirection.rtl, child: slider);
    }
    return colors.decorateSlider(context, slider);
  }

  Widget _chapterButton(
    MangaChromeSkin colors, {
    required Key key,
    required IconData icon,
    required String? tooltip,
    required VoidCallback onPressed,
  }) {
    return colors.chapterButton(
      key: key,
      icon: icon,
      tooltip: tooltip,
      onPressed: onPressed,
    );
  }

  /// 拖动中的数值气泡：手柄正上方，`页 / 总页` + 可选缩略图。纯读数、不吃指针。
  Widget _bubble(
    BuildContext context,
    MangaChromeSkin colors, {
    required double width,
    required double height,
    required double fraction,
    required int pageIndex,
  }) {
    final ImageProvider? preview = widget.pagePreview?.call(pageIndex);
    const double bubbleWidth = 104;
    final double usable = math.max(0, width - 2 * _sliderInset);
    final double centerX = _sliderInset + usable * fraction;
    final bool eink = isEinkTheme(context);
    final Color fill = colors.bubbleFill;
    final Color fg = colors.bubbleForeground;
    return Positioned(
      left: centerX - bubbleWidth / 2,
      bottom: height + 14,
      width: bubbleWidth,
      child: IgnorePointer(
        child: _MangaBubbleEntrance(
          child: DecoratedBox(
            key: const ValueKey<String>('manga_slider_bubble'),
            decoration: ShapeDecoration(
              color: fill,
              shape: RoundedRectangleBorder(
                borderRadius: const BorderRadius.all(Radius.circular(16)),
                side: eink
                    ? BorderSide(color: colors.outline)
                    : BorderSide.none,
              ),
              shadows: eink ? const <BoxShadow>[] : kElevationToShadow[3],
            ),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (preview != null) ...<Widget>[
                    AspectRatio(
                      aspectRatio: 0.7,
                      child: ShelfCoverFrame(
                        child: Image(
                          image: preview,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          errorBuilder:
                              (
                                BuildContext context,
                                Object error,
                                StackTrace? stack,
                              ) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                  ],
                  Text(
                    widget.bubbleLabel?.call(pageIndex) ??
                        '${pageIndex + 1} / ${widget.pageCount}',
                    key: const ValueKey<String>('manga_slider_bubble_text'),
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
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

/// 气泡出现的 M3E 弹簧：从手柄处 0.6 倍缩放 + 淡入弹出（拖动开始那一下）；减弱
/// 动态效果 / 墨水屏下直接出现。
class _MangaBubbleEntrance extends StatefulWidget {
  const _MangaBubbleEntrance({required this.child});

  final Widget child;

  @override
  State<_MangaBubbleEntrance> createState() => _MangaBubbleEntranceState();
}

class _MangaBubbleEntranceState extends State<_MangaBubbleEntrance>
    with SingleTickerProviderStateMixin {
  late final FushiSpring _spring = FushiSpring(
    vsync: this,
    spring: kMangaChromeRevealSpring,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _spring.animateTo(1, animate: fushiMotionEnabled(context));
  }

  @override
  void dispose() {
    _spring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _spring.animation,
      child: widget.child,
      builder: (BuildContext context, Widget? child) {
        final double t = _spring.value;
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.scale(
            scale: 0.6 + 0.4 * t,
            alignment: Alignment.bottomCenter,
            child: child,
          ),
        );
      },
    );
  }
}

/// 换章装载中的加载指示（BUG-3221）：半透明遮罩 + 居中卡片（进度环 + 目标章名）。
///
/// 章末不再弹「下一章」卡片——翻过末页本来就直接换章，卡片只是多余的一步；换章
/// 真正缺的是「正在加载」的反馈，否则用户以为没翻动、会多滑几下。
///
/// 淡入淡出走 [fushiMotionDuration]（墨水屏 / 系统减弱动态时归零）。整层
/// **不吃指针**：换章期间的翻页输入由页面直接丢弃，这里只负责让人看见，不挡返回键
/// 与顶栏。页图可能白底也可能黑底，所以文字放在自带底色的容器里，不直接压在遮罩上。
class MangaChapterSwitchingOverlay extends StatelessWidget {
  const MangaChapterSwitchingOverlay({
    super.key,
    required this.visible,
    required this.label,
    this.chapterName,
  });

  final bool visible;

  /// 「正在加载章节…」：进度环的无障碍名称，也是没有章名时的可见文字。
  final String label;

  /// 正在换去的章名。
  final String? chapterName;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return IgnorePointer(
      child: AnimatedOpacity(
        key: const ValueKey<String>('manga_chapter_switching'),
        opacity: visible ? 1 : 0,
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
        child: ColoredBox(
          color: scheme.scrim.withValues(alpha: 0.32),
          child: Center(
            child: visible
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh,
                      borderRadius: FushiM3eShape.containerLargeRadius,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 20,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          FushiCircularProgressIndicator(semanticsLabel: label),
                          const SizedBox(height: 12),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 240),
                            child: Text(
                              chapterName ?? label,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}

/// 隐藏界面（M 键）时角落里常驻的页码角标。
///
/// 隐藏界面是为了让页图全出血，但代价是**连自己读到第几页都看不见**了——用户只能
/// 把界面调出来看一眼再关掉。角标半透明、不吃指针（[IgnorePointer]），不破坏全出血。
class MangaHiddenPageBadge extends StatelessWidget {
  const MangaHiddenPageBadge({
    super.key,
    required this.pageListenable,
    required this.label,
  });

  final Listenable pageListenable;

  /// 页码文案（如 `3 / 40`）；返回 null 不画。
  final String? Function() label;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ListenableBuilder(
        listenable: pageListenable,
        builder: (BuildContext context, Widget? _) {
          final String? shown = label();
          if (shown == null) return const SizedBox.shrink();
          final MangaChromeSkin colors = MangaChromeSkin.of(context);
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: ShapeDecoration(
              color: colors.hiddenBadgeFill,
              shape: StadiumBorder(
                side: isEinkTheme(context)
                    ? BorderSide(color: colors.outline)
                    : BorderSide.none,
              ),
            ),
            child: Text(
              shown,
              key: const ValueKey<String>('manga_hidden_page_badge'),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: colors.hiddenBadgeForeground,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          );
        },
      ),
    );
  }
}
