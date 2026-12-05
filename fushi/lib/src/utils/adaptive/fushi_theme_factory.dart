// 全应用唯一的「ColorScheme → ThemeData」工厂（架构重构 O2：两套设计系统的主题层
// 分支住在组件层，主题模型 `ThemeNotifier` 只持有偏好、把输入交过来）。
//
// MD3 Expressive 与 Apple（Cupertino）两套组件主题都在这里按 `glassDesign` 一次分好，
// 页面经 `Theme.of` 拿到的已经是本设计系统的那一套。
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, visibleForTesting;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_transitions.dart';
import 'package:fushi/src/utils/adaptive/predictive_back_page_transitions.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/adaptive/fushi_m3e_misc_themes.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_glass_surface.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 全局输入框主题（用户 2026-10-04：「所有输入框都很丑」的根因层）。
///
/// 凡是没经 `fushiMd3FieldDecoration` / `FushiTextFieldControl` 包装的输入
/// （裸 TextField、DropdownMenu、调用点手写 `OutlineInputBorder()` 的装饰——
/// 主题的 enabledBorder 会顶掉它们的 border）都落到这里，所以这里与
/// `fushiMd3FieldDecoration` 同口径：
/// - MD3：surfaceContainerHigh 柔和填充、圆角 12、静止无描边，聚焦 2px
///   primary，错误 error；
/// - Apple：tertiaryFill 实色、圆角 10、无描边（iOS roundedRect 文本框），
///   聚焦一圈半透明强调色（键盘 / 手柄导航落到框上时的焦点指示）；
/// - 墨水屏：保留描边方框——填充色在墨水屏上是抖动灰噪点，边界只能靠描边。
InputDecorationTheme _fushiInputDecorationTheme(
  ColorScheme cs, {
  required bool eink,
  required FushiAppleColors? apple,
}) {
  if (eink) {
    return InputDecorationTheme(
      border: OutlineInputBorder(
        borderRadius: FushiBorderRadius.control,
        borderSide: BorderSide(color: cs.outline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: FushiBorderRadius.control,
        borderSide: BorderSide(color: cs.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: FushiBorderRadius.control,
        borderSide: BorderSide(color: cs.primary, width: 2),
      ),
    );
  }
  final BorderRadius radius = BorderRadius.circular(apple != null ? 10 : 12);
  OutlineInputBorder outline([Color? color, double width = 0]) =>
      OutlineInputBorder(
        borderRadius: radius,
        borderSide: color == null
            ? BorderSide.none
            : BorderSide(color: color, width: width),
      );
  final Color focus = apple == null
      ? cs.primary
      : apple.accent.withValues(alpha: 0.5);
  final Color error = apple?.destructive ?? cs.error;
  return InputDecorationTheme(
    filled: true,
    fillColor: apple?.tertiaryFill ?? cs.surfaceContainerHigh,
    hoverColor: Colors.transparent,
    hintStyle: TextStyle(color: apple?.secondaryLabel ?? cs.onSurfaceVariant),
    prefixIconColor: apple?.secondaryLabel ?? cs.onSurfaceVariant,
    suffixIconColor: apple?.secondaryLabel ?? cs.onSurfaceVariant,
    border: outline(),
    enabledBorder: outline(),
    disabledBorder: outline(),
    focusedBorder: outline(focus, 2),
    errorBorder: outline(error, 1.5),
    focusedErrorBorder: outline(error, 2),
  );
}

/// 全应用唯一的「ColorScheme → ThemeData」工厂。
///
/// 主 app（`ThemeNotifier.theme` / `darkTheme`，输入由 [FushiThemeDataInputs] 给）、书内查词弹窗
/// （`resolveDictionaryPopupTheme`）与数据库就绪前的兜底界面
/// （`buildFushiFallbackTheme`）都从这里取组件主题；新代码不得再手写
/// `ThemeData(`（守卫 `test/models/theme_single_factory_guard_test.dart`）。
ThemeData buildFushiThemeData({
  required ColorScheme scheme,
  required TextTheme textTheme,
  bool eink = false,
  FushiGlassMaterial glass = FushiGlassMaterial.off,
  bool glassDesign = false,
  bool monochromeAccent = false,
  FushiShellTheme shell = const FushiShellTheme(),
}) {
  // 玻璃设计系统 = Apple 26 设计语言：表面 / 文字 / 描边换成 Apple 系统色，
  // 强调色取主题色相按 iOS 系统色重建（见 fushi_apple_palette.dart）。MD3 不受影响。
  final bool appleDesign = glassDesign && !eink;
  // 平滑圆角（外壳设置）：主题层这些 Material 表面（菜单、对话框、卡片、
  // 底部弹层、列表行、FAB）一起换成连续曲率圆角，全应用一次生效。墨水屏的
  // 描边表面保持普通圆角。
  final bool smoothCorners = shell.smoothCorners && !eink;
  OutlinedBorder roundedShape(
    BorderRadius radius, {
    BorderSide side = BorderSide.none,
  }) => smoothCorners
      ? RoundedSuperellipseBorder(
          borderRadius: radius * kShellSmoothRadiusScale,
          side: side,
        )
      : RoundedRectangleBorder(borderRadius: radius, side: side);
  final ColorScheme cs = appleDesign
      ? appleColorScheme(scheme, monochrome: monochromeAccent)
      : scheme;
  // 字阶先解析到与 Theme.of(context).textTheme 同一基底（Typography 2021 颜色档
  // + 几何档，inherit: false）：下面组件主题里的文字样式与框架默认样式、以及切换
  // 主题 / 明暗 / 设计系统时 AnimatedTheme 的插值都在同一基底上做 TextStyle.lerp，
  // 不再撞 inherit 不一致的断言（见 fushiResolveTextTheme）。
  final TextTheme tt = fushiResolveTextTheme(
    appleDesign ? appleTextTheme(textTheme) : textTheme,
    scheme: cs,
  );
  final FushiAppleColors? appleColors = appleDesign
      ? FushiAppleColors.of(cs.brightness, cs.primary)
      : null;
  // 玻璃设计系统：Flutter 自己构建 Material 的那些表面（对话框、菜单、下拉、
  // 提示条、tooltip、卡片、抽屉、裸 showModalBottomSheet、AppBar）在主题层统一
  // 染成半透明，全平台、全调用点一次生效。能挂 BackdropFilter 的表面（导航、
  // adaptiveModalSheet、FushiDialogFrame、悬浮按钮）由 FushiGlassSurface 另外加
  // 模糊；对话框背后的模糊由 showAppDialog 统一铺。墨水屏下恒实心。
  final bool glassy = glass != FushiGlassMaterial.off && !eink;
  Color? glassTint(Color color, double Function(Brightness) opacity) =>
      glassy ? color.withValues(alpha: opacity(cs.brightness)) : null;
  final Color? glassMenuColor = glassTint(
    cs.surfaceContainer,
    fushiGlassOverlayOpacity,
  );
  // MD3 菜单面板（2026-10-04 菜单统一）：surfaceContainer、圆角 12、轻阴影
  // （elevation 3）、无 tint；面板四周内缩 6，菜单行的圆角高亮块因此离面板
  // 边缘 6px。毛玻璃下面板半透明（glassMenuColor）。墨水屏补实描边。Apple
  // 设计系统的 MenuAnchor / 下拉由 fushi_glass_overlays.dart 自绘，覆盖这些值。
  final MenuStyle menuPanelStyle = MenuStyle(
    backgroundColor: WidgetStatePropertyAll<Color>(
      glassMenuColor ?? cs.surfaceContainer,
    ),
    surfaceTintColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    elevation: const WidgetStatePropertyAll<double>(3),
    shadowColor: WidgetStatePropertyAll<Color>(cs.shadow),
    padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
      EdgeInsets.all(6),
    ),
    shape: WidgetStatePropertyAll<OutlinedBorder>(
      roundedShape(
        FushiBorderRadius.menu,
        side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
      ),
    ),
  );
  // MD3 菜单行（MenuItemButton）：行高 44、左右 12、14 号 onSurface 字、
  // 20 号 onSurfaceVariant 图标；悬停 / 焦点 = secondaryContainer 圆角（8）块。
  final ButtonStyle menuRowStyle = ButtonStyle(
    minimumSize: const WidgetStatePropertyAll<Size>(Size(188, 44)),
    padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
      EdgeInsets.symmetric(horizontal: 12),
    ),
    shape: const WidgetStatePropertyAll<OutlinedBorder>(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(8)),
      ),
    ),
    backgroundColor: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
      if (states.contains(WidgetState.disabled)) return Colors.transparent;
      if (states.contains(WidgetState.hovered) ||
          states.contains(WidgetState.focused) ||
          states.contains(WidgetState.pressed)) {
        return cs.secondaryContainer;
      }
      return Colors.transparent;
    }),
    foregroundColor: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
      if (states.contains(WidgetState.disabled)) {
        return cs.disabledContent;
      }
      if (states.contains(WidgetState.hovered) ||
          states.contains(WidgetState.focused) ||
          states.contains(WidgetState.pressed)) {
        return cs.onSecondaryContainer;
      }
      return cs.onSurface;
    }),
    iconColor: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
      if (states.contains(WidgetState.disabled)) {
        return cs.disabledContent;
      }
      return cs.onSurfaceVariant;
    }),
    iconSize: const WidgetStatePropertyAll<double>(20),
    overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    textStyle: WidgetStatePropertyAll<TextStyle?>(
      tt.bodyMedium?.copyWith(fontSize: 14),
    ),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: cs,
    // MD3 设计系统的图标按钮走官方 M3 Expressive 实现（尺寸 / 宽度 / 形状变体、
    // 按压与 toggle 形变）。Apple 设计系统的按钮自绘、不读它；墨水屏保持 M3 原件
    // （Expressive 的容器色与形变在灰阶慢刷屏上只添噪声）。
    iconButtonTheme: appleDesign || eink
        ? null
        : const IconButtonThemeData(variant: StyleVariant.material3Expressive),
    textTheme: tt,
    primaryTextTheme: tt.apply(
      bodyColor: cs.onPrimary,
      displayColor: cs.onPrimary,
    ),
    // M3E 语义图标（FushiIcons，Material Symbols 可变字体）的全局轴默认：opsz 24
    // 对应常规 24dp 图标（框架兜底是 48，24dp 下笔画发细）；深色主题 GRAD -25 抵消
    // 浅色图标的光晕。颜色沿用框架默认（black87 / white），旧 MaterialIcons 与
    // CupertinoIcons 不是可变字体，这些轴对它们无效、像素不变。
    iconTheme: IconThemeData(
      color: cs.brightness == Brightness.dark
          ? kDefaultIconLightColor
          : kDefaultIconDarkColor,
      opticalSize: 24,
      grade: fushiSymbolGrade(cs.brightness),
    ),
    // E-ink: swap pages in one frame (single panel refresh, no smearing) and
    // drop ink ripples — a spreading translucent overlay is exactly the kind
    // of repeated partial refresh slow panels render worst.
    pageTransitionsTheme: eink
        ? const PageTransitionsTheme(
            builders: <TargetPlatform, PageTransitionsBuilder>{
              TargetPlatform.android: EinkNoPageTransitionsBuilder(),
              // iOS/macOS 不能用零转场：它们的返回手势由这份 builder 装载，
              // 直接 `return child` 等于把侧滑返回从整个 app 拆掉（iOS 又没有
              // 系统返回键），隐藏顶栏的页面就此退不出去。
              TargetPlatform.iOS: EinkCupertinoPageTransitionsBuilder(),
              TargetPlatform.macOS: EinkCupertinoPageTransitionsBuilder(),
              TargetPlatform.windows: EinkNoPageTransitionsBuilder(),
              TargetPlatform.linux: EinkNoPageTransitionsBuilder(),
              TargetPlatform.fuchsia: EinkNoPageTransitionsBuilder(),
            },
          )
        // Apple 设计系统：全平台 Cupertino 推入转场（右侧滑入、旧页视差左移 +
        // 压暗，边缘侧滑返回跟手），与 iOS 26 / macOS 26 的导航栈同一套运动。
        // Android 不再挂预测返回 builder：Cupertino 转场不接平台预测返回事件，
        // 系统返回键 / 手势照常 pop，也就不存在那套手势计数失配的口子。
        // 系统「减弱动态效果」下 FushiCupertinoPageTransitionsBuilder 退化成原地
        // 线性淡入（无推入视差），边缘侧滑返回仍装着（见该类注释）。
        //
        // 同样套 [FushiBackdropPageTransitionsBuilder]：用户自选的背景图片在 Apple
        // 下也要画（设置页提示「自定义图片所有设计都显示」）。此前这一支没套，
        // Apple 下整个 app 一页都不垫背景层，选了图也是白底。形状类预设在 Apple
        // 下由 [LibraryShapeBackdrop.enabledFor] 判为不画，那时背景层不改底色、
        // 不画装饰，与不套等价。
        : appleDesign
        ? const PageTransitionsTheme(
            builders: <TargetPlatform, PageTransitionsBuilder>{
              TargetPlatform.android: FushiBackdropPageTransitionsBuilder(
                FushiCupertinoPageTransitionsBuilder(),
              ),
              TargetPlatform.iOS: FushiBackdropPageTransitionsBuilder(
                FushiCupertinoPageTransitionsBuilder(),
              ),
              TargetPlatform.macOS: FushiBackdropPageTransitionsBuilder(
                FushiCupertinoPageTransitionsBuilder(),
              ),
              TargetPlatform.windows: FushiBackdropPageTransitionsBuilder(
                FushiCupertinoPageTransitionsBuilder(),
              ),
              TargetPlatform.linux: FushiBackdropPageTransitionsBuilder(
                FushiCupertinoPageTransitionsBuilder(),
              ),
              TargetPlatform.fuchsia: FushiBackdropPageTransitionsBuilder(
                FushiCupertinoPageTransitionsBuilder(),
              ),
            },
          )
        // Android 侧滑返回改走自带手势记账的转场：Flutter 自带实现把平台事件直接
        // 转成 navigator 的手势计数增减，平台重发起始事件 / 手势中途路由被 pop 都
        // 会让计数失配，而计数一旦卡住，每层路由都被 IgnorePointer——画面正常但整个
        // app 点不动（见 FushiPredictiveBackPageTransitionsBuilder 类注释）。
        // 其余平台必须逐个列出：PageTransitionsTheme 的 builders 是全量替换，漏一个
        // 平台它就回落到 ZoomPageTransitionsBuilder（iOS/macOS 会因此丢掉 Cupertino
        // 的边缘滑动返回）。
        //
        // 每个 builder 外面套一层 [FushiBackdropPageTransitionsBuilder]：每页垫
        // 页面底色 + 角落 M3E 形状背景（2026-10-25 用户拍板「整个应用都加」）。
        : const PageTransitionsTheme(
            builders: <TargetPlatform, PageTransitionsBuilder>{
              TargetPlatform.android: FushiBackdropPageTransitionsBuilder(
                FushiPredictiveBackPageTransitionsBuilder(),
              ),
              TargetPlatform.iOS: FushiBackdropPageTransitionsBuilder(
                FushiNativeCupertinoPageTransitionsBuilder(),
              ),
              TargetPlatform.macOS: FushiBackdropPageTransitionsBuilder(
                FushiNativeCupertinoPageTransitionsBuilder(),
              ),
              // 桌面：原地淡入、不位移（2026-10 动效重做）。Zoom 的整窗缩放位移
              // 随窗口尺寸线性增长，大屏上很重，见该 builder 类注释。
              TargetPlatform.windows: FushiBackdropPageTransitionsBuilder(
                FushiSharedAxisPageTransitionsBuilder(),
              ),
              TargetPlatform.linux: FushiBackdropPageTransitionsBuilder(
                FushiSharedAxisPageTransitionsBuilder(),
              ),
              TargetPlatform.fuchsia: FushiBackdropPageTransitionsBuilder(
                FushiSharedAxisPageTransitionsBuilder(),
              ),
            },
          ),
    // Apple 设计系统同样不要水波：iOS / macOS 的按压反馈是整块变暗 / 变淡，
    // 不是从触点扩散的墨水圈。一处主题改动把页面里残留的 InkWell（自绘卡片、
    // 行）一起收掉；按下的 highlight 改成极淡的 Apple 中性填充（tertiaryFill
    // 的一半），不再是 MD3 的 12% 前景色叠层。
    splashFactory: eink || appleDesign ? NoSplash.splashFactory : null,
    // E-ink：NoSplash 只去掉扩散水波，InkWell 的 hover（4% alpha）/ 按下
    // highlight（12% alpha）叠层照画——都是墨水屏上的抖动灰，且每次 hover
    // 进出都是一次局部刷新。按下反馈交给各组件自己的反色/描边，这里归零。
    // focusColor 不动：焦点环由 FushiFocusTarget 自绘。
    hoverColor: eink ? Colors.transparent : null,
    highlightColor: eink
        ? Colors.transparent
        : appleColors?.tertiaryFill.withValues(
            alpha: appleColors.tertiaryFill.a / 2,
          ),
    extensions: <ThemeExtension<dynamic>>[
      FushiEinkTheme(eink),
      FushiGlassTheme(glass, glassDesign: glassDesign && !eink),
      shell,
      if (appleColors != null) appleColors,
    ],
    // 玻璃下顶栏透明：透出外壳的系统窗口材质（Windows 11 Mica / macOS
    // vibrancy）或页面底色，不再自带一条实心色带。
    // MD3（2026-10 顶栏统一，M3 Expressive）：静止时透明（alpha 0 的
    // surface——状态栏图标明暗仍按 surface 估算，不会被纯透明色判成深色），
    // 内容滚到栏下面后换成 surfaceContainer 色块；不画阴影线、不叠 tint。
    // 标题 titleLarge（22 w400）onSurface，返回 / 抽屉图标 24 onSurface，
    // actions 图标 24 onSurfaceVariant。墨水屏 surfaceContainer 塌成页面底色，
    // 滚动前后观感不变。Apple 设计系统的顶栏由 FushiAppBar 自己给参数，这里
    // 的字阶 / 图标色不套给它。
    appBarTheme: AppBarTheme(
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      backgroundColor: glassy
          ? Colors.transparent
          : WidgetStateColor.resolveWith(
              (Set<WidgetState> states) =>
                  states.contains(WidgetState.scrolledUnder)
                  ? cs.surfaceContainer
                  : cs.surface.withValues(alpha: 0),
            ),
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      // 不在主题里钉 titleTextStyle：M3 默认就是 titleLarge / onSurface，而主题级
      // titleTextStyle 会同时盖掉 SliverAppBar.medium / .large 展开态的
      // headlineSmall / headlineMedium 大标题（Flutter 展开态取
      // `titleTextStyle ?? appBarTheme.titleTextStyle ?? 大标题默认`），
      // 大标题顶栏只剩一行 22 号小字压在 152 高的空带底部（BUG-3039：Android
      // MD3 设置页「设置」上方大片空白）。
      titleTextStyle: null,
      iconTheme: appleDesign
          ? null
          : IconThemeData(color: cs.onSurface, size: 24),
      actionsIconTheme: appleDesign
          ? null
          : IconThemeData(color: cs.onSurfaceVariant, size: 24),
    ),
    drawerTheme: DrawerThemeData(
      backgroundColor: glassTint(
        cs.surfaceContainerLow,
        fushiGlassOverlayOpacity,
      ),
    ),
    // MD3 Expressive rail（自绘 rail 已按此画；这里给仍用框架
    // NavigationRail 的地方同一套）：全圆角 secondaryContainer 药丸、
    // 24 图标、12 号 w500 标签；墨水屏反色药丸。
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: glassTint(cs.surface, fushiGlassFillOpacity),
      indicatorColor: eink ? cs.onSurface : cs.secondaryContainer,
      indicatorShape: const StadiumBorder(),
      selectedIconTheme: IconThemeData(
        color: eink ? cs.surface : cs.onSecondaryContainer,
        size: 24,
      ),
      unselectedIconTheme: IconThemeData(color: cs.onSurfaceVariant, size: 24),
      selectedLabelTextStyle: tt.labelMedium?.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: cs.onSurface,
      ),
      unselectedLabelTextStyle: tt.labelMedium?.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: cs.onSurfaceVariant,
      ),
    ),
    menuTheme: MenuThemeData(
      style: appleColors == null
          ? menuPanelStyle
          : fushiAppleMenuPanelStyle(
              apple: appleColors,
              background: glassMenuColor ?? cs.surfaceContainerHigh,
            ),
    ),
    menuButtonTheme: MenuButtonThemeData(style: menuRowStyle),
    menuBarTheme: MenuBarThemeData(
      style: glassMenuColor == null
          ? null
          : MenuStyle(
              backgroundColor: WidgetStatePropertyAll<Color>(glassMenuColor),
              surfaceTintColor: const WidgetStatePropertyAll<Color>(
                Colors.transparent,
              ),
            ),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(menuStyle: menuPanelStyle),
    // 滑块 / 轨道配色交回 M3 默认（选中：轨道 primary、滑块 onPrimary、勾
    // onPrimaryContainer；未选中：轨道 surfaceContainerHighest、滑块 outline）。
    // 以前覆写成「轨道 primaryContainer + 滑块 primary」是 M2 的配法，而 M3 的
    // 勾图标仍按 onPrimaryContainer 着色——亮色下深色勾压在 primary 滑块上几乎
    // 看不见。墨水屏下 primary=前景、onPrimary=底色，默认配色同样黑白分明。
    // 勾显式着 primary：M3 默认的 onPrimaryContainer 只在原生色阶里与 onPrimary
    // 明暗相反；自定义主题钉了主色时 onPrimary 与 onPrimaryContainer 是各自另算
    // 的可读色，可能同黑同白（深色模式钉深主色 / 亮色模式钉亮主色），勾就与
    // 滑块撞色消失。primary 与 onPrimary 的对比度由构造保证。
    switchTheme: SwitchThemeData(
      thumbIcon: WidgetStateProperty.resolveWith((states) {
        return states.contains(WidgetState.selected)
            ? Icon(Icons.check, size: 14, color: cs.primary)
            : null;
      }),
      trackOutlineColor: WidgetStateColor.resolveWith((states) {
        // E-ink: keep a solid outline on both states so the switch body
        // never depends on a fill the panel may dither.
        if (eink) return cs.outline;
        // 2026-10 开关统一：未选中也不描灰边——M3 默认那圈 outline 让关态开关
        // 像个空心输入框；轨道 surfaceContainerHighest + 滑块 outline（M3 默认
        // 角色色）已足够表达关态。
        return Colors.transparent;
      }),
      // 悬停 / 按下 / 焦点状态层压淡：M3 默认 8%–10% 的整圆状态层在成片的设置
      // 列表里一路扫过去很跳。墨水屏交回默认（与以前一致）。
      overlayColor: eink ? null : _fushiSoftStateLayer(cs),
    ),
    // 2026-10 复选 / 单选统一（与开关同一套柔和状态层）：复选框 18 见方、圆角 4
    // （M3 默认 2 太方）；未选中 2px onSurfaceVariant 边、选中 primary 底 +
    // onPrimary 勾都是 M3 默认角色色，不覆写。单选 20（外环 2px），选中圆点
    // 10（默认 9 在外环里显得空）。墨水屏全部交回默认（与以前一致）。
    checkboxTheme: eink
        ? null
        : CheckboxThemeData(
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(4)),
            ),
            overlayColor: _fushiSoftStateLayer(cs),
          ),
    radioTheme: eink
        ? null
        : RadioThemeData(
            innerRadius: const WidgetStatePropertyAll<double?>(5),
            overlayColor: _fushiSoftStateLayer(cs),
          ),
    // MD3 Expressive 导航栏（与自绘底栏同一套）：64 高、全圆角药丸、
    // 12 号 w500 标签（选中加粗一档、onSurface，未选中 onSurfaceVariant）。
    navigationBarTheme: NavigationBarThemeData(
      elevation: 0,
      height: 64,
      indicatorColor: eink ? cs.onSurface : cs.secondaryContainer,
      indicatorShape: const StadiumBorder(),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (Set<WidgetState> states) => tt.labelMedium?.copyWith(
          fontSize: 12,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w600
              : FontWeight.w500,
          color: states.contains(WidgetState.selected)
              ? cs.onSurface
              : cs.onSurfaceVariant,
        ),
      ),
      backgroundColor: glassTint(cs.surfaceContainer, fushiGlassFillOpacity),
    ),
    // MD3 弹出菜单：与 MenuAnchor 同一块面板（surfaceContainer、圆角 12、
    // elevation 3、无 tint、上下 6），14 号 onSurface 文字。
    popupMenuTheme: PopupMenuThemeData(
      shape: roundedShape(
        FushiBorderRadius.menu,
        side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
      ),
      color: glassMenuColor ?? cs.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shadowColor: cs.shadow,
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
      labelTextStyle: WidgetStateProperty.resolveWith((
        Set<WidgetState> states,
      ) {
        return tt.bodyMedium?.copyWith(
          fontSize: 14,
          color: states.contains(WidgetState.disabled)
              ? cs.disabledContent
              : cs.onSurface,
        );
      }),
    ),
    // MD3 对话框（2026-10-04 对话框统一）：surfaceContainerHigh 面板、圆角 28、
    // 无 tint 无阴影；标题 22 w600 onSurface、正文 14/1.5 onSurfaceVariant、
    // 动作区 24 内边距右对齐。墨水屏补实描边。毛玻璃下本体半透明，背后由
    // showAppDialog 铺整屏模糊。Apple 设计系统的对话框不走 Material
    // 表面（fushi_glass_overlays.dart 自绘），文字样式留空交给它自己。
    dialogTheme: DialogThemeData(
      shape: roundedShape(
        FushiBorderRadius.dialog,
        side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
      ),
      backgroundColor:
          glassTint(cs.surfaceContainerHigh, fushiGlassFillOpacity) ??
          cs.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      iconColor: appleDesign ? null : cs.secondary,
      titleTextStyle: appleDesign
          ? null
          : (tt.headlineSmall ?? const TextStyle()).copyWith(
              fontSize: 22,
              fontWeight: FontWeight.w600,
              height: 1.27,
              color: cs.onSurface,
            ),
      contentTextStyle: appleDesign
          ? null
          : (tt.bodyMedium ?? const TextStyle()).copyWith(
              fontSize: 14,
              height: 1.5,
              color: cs.onSurfaceVariant,
            ),
      actionsPadding: appleDesign
          ? null
          : const EdgeInsets.fromLTRB(24, 0, 24, 24),
    ),
    // MD3 列表行（2026-10-04 卡片 / 列表统一）：左右 16；悬停 / 按下状态层与
    // 选中底都是 12 圆角块（FushiListTileControl 再把行左右内缩 4，不顶到容器
    // 边），选中 = secondaryContainer 底 + onSecondaryContainer 前景（不再是
    // primary 彩字）。标题 bodyLarge onSurface、副标题 bodyMedium
    // onSurfaceVariant、行首图标 onSurfaceVariant 都是 M3 默认，不覆写。Apple
    // 设计系统的行自己画（_GlassListTileHost）；墨水屏 secondaryContainer 塌缩成
    // 背景色、选中底不可见，交回默认（与以前一致）。
    listTileTheme: appleDesign || eink
        ? const ListTileThemeData()
        : ListTileThemeData(
            contentPadding: const EdgeInsetsDirectional.symmetric(
              horizontal: 16,
            ),
            shape: roundedShape(const BorderRadius.all(Radius.circular(12))),
            selectedColor: cs.onSecondaryContainer,
            selectedTileColor: cs.secondaryContainer,
          ),
    inputDecorationTheme: _fushiInputDecorationTheme(
      cs,
      eink: eink,
      apple: appleColors,
    ),
    // BUG-1997：两个亮度用同一个粗细。原来深色是 `null`（退回 Material 默认 8），
    // 而全局 `thumbVisibility: true` + 桌面端自动包 Scrollbar 意味着那 8+2px 是
    // **常驻**覆盖在每个列表右侧的，压住并吞掉最右一列的操作按钮。仓库里 9 处
    // RawScrollbar 都硬写 3，说明 3 才是设计意图，深色只是漏钉。
    // M3E：粗细不变、全圆头 + onSurfaceVariant 状态递进拇指（fushi_m3e_misc_themes）。
    scrollbarTheme: fushiM3eScrollbarTheme(cs: cs, eink: eink),
    // 2026-10：M3 2024 版滑块（16 粗轨道 + 竖条拇指 + 拇指两侧留缝 + 尾端停止
    // 点），与下面的 2024 版进度条同一代视觉；RangeSlider 吃同一份主题。墨水屏
    // 保留 2023 版细轨圆钮与原配色（缝与停止点在低分辨率面板上会糊成灰点）。
    // 自带 SliderTheme 覆写 thumbShape / trackShape 的紧凑滑块（有声书面板）照旧
    // 用它们自己的形状；视频音量浮层只按界面缩放改轨道粗细与把手高度，形状沿用
    // 这份 2024 版（反馈 DYSX-jy-6K）。
    sliderTheme: eink
        ? SliderThemeData(
            thumbColor: cs.primary,
            activeTrackColor: cs.primary,
            inactiveTrackColor: cs.outlineVariant,
          )
        : SliderThemeData(
            // year2023 被标为 deprecated 只是为了提示「将来默认 false」；显式传
            // false 正是官方给的启用方式。
            // ignore: deprecated_member_use
            year2023: false,
            // 离散刻度（停止点）克制：默认是 onPrimary / onSecondaryContainer
            // 实色点，分格多时像一串珠子，压成半透明。
            activeTickMarkColor: cs.onPrimary.withValues(alpha: 0.6),
            inactiveTickMarkColor: cs.onSecondaryContainer.withValues(
              alpha: 0.38,
            ),
            // 数值气泡：M3 圆角矩形（2024 版默认就是它，钉住免得默认再变）。
            valueIndicatorShape: const RoundedRectSliderValueIndicatorShape(),
            rangeValueIndicatorShape:
                const RoundedRectRangeSliderValueIndicatorShape(),
            valueIndicatorColor: cs.inverseSurface,
            valueIndicatorTextStyle: tt.labelMedium?.copyWith(
              color: cs.onInverseSurface,
            ),
          ),
    // M3 Expressive 其余组件（2026-10-05 用户「所有组件都是 m3e」）：提示条 /
    // tooltip / 徽标 / 日期时间选择器 / 轮播的主题统一在 fushi_m3e_misc_themes.dart，
    // 这里只调用。提示条与 toast、plain tooltip 同一套「反色浮层」语言。
    snackBarTheme: fushiM3eSnackBarTheme(
      cs: cs,
      tt: tt,
      eink: eink,
      glassDesign: glassDesign,
      glassBackground: glassTint(cs.inverseSurface, fushiGlassOverlayOpacity),
    ),
    tooltipTheme: appleColors == null
        ? fushiM3eTooltipTheme(
            cs: cs,
            tt: tt,
            eink: eink,
            glassBackground: glassTint(
              cs.inverseSurface,
              fushiGlassOverlayOpacity,
            ),
          )
        : fushiAppleTooltipTheme(
            apple: appleColors,
            tt: tt,
            background:
                glassTint(cs.surfaceContainerHigh, fushiGlassOverlayOpacity) ??
                cs.surfaceContainerHigh,
          ),
    badgeTheme: fushiM3eBadgeTheme(cs: cs, tt: tt, eink: eink),
    datePickerTheme: fushiM3eDatePickerTheme(
      cs: cs,
      tt: tt,
      eink: eink,
      appleDesign: appleDesign,
    ),
    timePickerTheme: fushiM3eTimePickerTheme(
      cs: cs,
      tt: tt,
      eink: eink,
      appleDesign: appleDesign,
    ),
    carouselViewTheme: fushiM3eCarouselTheme(cs: cs, eink: eink),
    // 2026-10：M3 2024 版进度条——圆头、轨道与指示器之间留缝、确定态尾端有
    // 停止点，读数比 2023 版的一整条色带清楚。墨水屏保留 2023 版（缝与停止点在
    // 低分辨率面板上会糊成灰点）。
    // 2026-10 进度统一：Fushi*ProgressIndicator 包装在 MD3 下画 Material 3
    // Expressive 的波浪进度（自绘，见 fushi_expressive_progress.dart），尺寸 /
    // 线宽 / 缝 / 配色都从这里读；绕过包装的原生控件吃 2024 版（圆头、缝、
    // 停止点）。两者同一套参数：线宽 4、缝 4、轨道 secondaryContainer、已填段
    // primary。墨水屏保留 2023 版（缝与停止点在低分辨率面板上会糊成灰点，包装
    // 在墨水屏下也退回原控件）。
    progressIndicatorTheme: ProgressIndicatorThemeData(
      // year2023 被标为 deprecated 只是为了提示「将来默认 false」；显式传 false
      // 正是官方给的启用方式。
      // ignore: deprecated_member_use
      year2023: eink,
      linearTrackColor: eink ? null : cs.secondaryContainer,
      linearMinHeight: eink ? null : 4,
      trackGap: eink ? null : 4,
      borderRadius: const BorderRadius.all(Radius.circular(4)),
    ),
    // MD3 卡片（2026-10-04 卡片 / 列表统一）：surfaceContainerLow 填充分层、
    // 16 圆角、无阴影无 surface tint（elevation 0 之外再钉死两色，调用点传了
    // elevation 也不会冒出灰影 / 粉调）。
    cardTheme: CardThemeData(
      elevation: 0,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      color:
          glassTint(cs.surfaceContainerLow, fushiGlassContainerOpacity) ??
          cs.surfaceContainerLow,
      shape: roundedShape(
        const BorderRadius.all(Radius.circular(16)),
        // E-ink: surfaceContainerLow == the page background, so cards need a
        // solid outline to keep their boundary readable in pure black/white.
        side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
      ),
    ),
    // 裸 showModalBottomSheet 的底色；adaptiveModalSheet 自己挂玻璃表面、底色
    // 透明，不吃这里。没有模糊，所以用浮层档的不透明度。
    // MD3 底部弹层（2026-10-04 弹层统一）：surfaceContainerLow、上两角 28、
    // 拖动条 32×4 onSurfaceVariant@0.4、无 tint、遮罩 scrim@0.32；宽屏居中、
    // 最宽 640（MD3 规范）。墨水屏补实描边、遮罩不透明度交回默认。
    bottomSheetTheme: BottomSheetThemeData(
      showDragHandle: true,
      shape: roundedShape(
        const BorderRadius.vertical(top: Radius.circular(28)),
        side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
      ),
      dragHandleColor: cs.onSurfaceVariant.withValues(alpha: 0.4),
      dragHandleSize: const Size(32, 4),
      constraints: const BoxConstraints(maxWidth: 640),
      modalBarrierColor: eink ? null : cs.modalScrim,
      surfaceTintColor: Colors.transparent,
      backgroundColor: glassTint(
        cs.surfaceContainerLow,
        fushiGlassOverlayOpacity,
      ),
      modalBackgroundColor: glassTint(
        cs.surfaceContainerLow,
        fushiGlassOverlayOpacity,
      ),
    ),
    // 玻璃下悬浮按钮底色让位给外包的 FushiGlassFab（液态档折射、毛玻璃档模糊）。
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      elevation: 0,
      highlightElevation: 0,
      // Apple（iOS 26）：悬浮按钮是中性玻璃胶囊 / 圆钮 + 强调色图标，不是 MD3
      // 的 primaryContainer 圆角方块；降低透明度时回落二级分组实色底。
      backgroundColor: glassy
          ? Colors.transparent
          : appleDesign
          ? cs.surfaceContainerHigh
          : cs.primaryContainer,
      foregroundColor: appleDesign ? cs.primary : cs.onPrimaryContainer,
      shape: appleDesign
          ? const StadiumBorder()
          : roundedShape(
              FushiBorderRadius.control,
              // E-ink：primaryContainer == 页面底色、阴影又是透明的，FAB 只剩一枚
              // 悬空图标（首页后台刮削任务按钮）；描边把按钮体画回来。
              side: eink ? BorderSide(color: cs.outline) : BorderSide.none,
            ),
    ),
    // E-ink：M3 只用 `secondaryContainer` 填充表达选中段，而墨水屏方案把它
    // 塌缩成了页面底色——选中段与相邻段逐像素相同，全仓调用点又一律
    // `showSelectedIcon: false`，连勾选形状这条兜底都没有。`side` 由整条按钮
    // 的 states 解析（Flutter 的 `segmentStyleFor` 不把 side 下发到分段），
    // 做不出按段差异；反色填充是剩下唯一的通道，也是上游 HSA 的做法——它的
    // eink scheme 直接把 `secondaryContainer` 定义成前景色。失效态返回 null
    // 交回 M3 默认，不动既有的失效观感。填充/前景都不改几何，不影响分段条
    // 的宽度估算与 overflow 守卫。
    segmentedButtonTheme: eink
        ? SegmentedButtonThemeData(
            style: ButtonStyle(
              backgroundColor: WidgetStateProperty.resolveWith<Color?>((
                Set<WidgetState> states,
              ) {
                if (states.contains(WidgetState.disabled)) return null;
                return states.contains(WidgetState.selected)
                    ? cs.onSurface
                    : cs.surface;
              }),
              foregroundColor: WidgetStateProperty.resolveWith<Color?>((
                Set<WidgetState> states,
              ) {
                if (states.contains(WidgetState.disabled)) return null;
                return states.contains(WidgetState.selected)
                    ? cs.surface
                    : cs.onSurface;
              }),
              iconColor: WidgetStateProperty.resolveWith<Color?>((
                Set<WidgetState> states,
              ) {
                if (states.contains(WidgetState.disabled)) return null;
                return states.contains(WidgetState.selected)
                    ? cs.surface
                    : cs.onSurface;
              }),
            ),
          )
        : const SegmentedButtonThemeData(),
    // chip 统一（2026-10-04）：与全胶囊按钮、填充输入框同一语言——全胶囊、
    // 未选中 surfaceContainerHigh 柔和填充、无描边（以前是 r6 + outlineVariant
    // 描边，在胶囊按钮旁边又方又旧）。墨水屏填充色是抖动灰，保留描边表达边界。
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: eink ? BorderSide(color: cs.outlineVariant) : BorderSide.none,
      backgroundColor: eink ? null : cs.surfaceContainerHigh,
      // E-ink：同一个塌缩——`secondaryContainer` 等于页面底色，`showCheckmark`
      // 又关掉了 M3 唯一的形状信号，选中与未选中的 chip 逐像素相同（字体库那
      // 排「用途」FilterChip 就栽在这）。反色填充 + 配对 label 色补回信号；
      // labelStyle 必须从 `labelLarge` 派生，直接给裸 TextStyle 会把 chip 的
      // 字号字族一起替换掉。
      selectedColor: eink ? cs.onSurface : cs.secondaryContainer,
      labelStyle: eink
          ? (tt.labelLarge ?? const TextStyle()).copyWith(
              color: WidgetStateColor.resolveWith(
                (Set<WidgetState> states) =>
                    states.contains(WidgetState.selected)
                    ? cs.surface
                    : cs.onSurface,
              ),
            )
          // MD3：14 号 w500，未选中 onSurfaceVariant、选中
          // onSecondaryContainer（与选中底 secondaryContainer 配对）。
          : (tt.labelLarge ?? const TextStyle()).copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: WidgetStateColor.resolveWith(
                (Set<WidgetState> states) =>
                    states.contains(WidgetState.selected)
                    ? cs.onSecondaryContainer
                    : cs.onSurfaceVariant,
              ),
            ),
      checkmarkColor: eink ? null : cs.onSecondaryContainer,
      deleteIconColor: eink ? null : cs.onSurfaceVariant,
      // 全局不画对勾：ChoiceChip 是单选、靠填充表达选中；多选的 FilterChip
      // 由 FushiFilterChip 包装显式打开对勾（MD3 filter chip 规范）。
      showCheckmark: false,
    ),
    // 按钮统一（用户 2026-10-04：「按钮也很丑，统一优化」）：全族同高 40、
    // 全胶囊、左右 20 留白、14 号 semibold、18 号图标；描边按钮用更柔和的
    // outlineVariant。墨水屏保留原有的描边补偿。
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: const StadiumBorder(),
        minimumSize: const Size(64, 40),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        textStyle: tt.labelLarge?.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        iconSize: 18,
        elevation: 0,
        // E-ink：`FilledButton.tonal*` 的填充是 secondaryContainer == 页面底色，
        // 没有边就退化成一行裸文字、与旁边的 TextButton 无法区分；描边补回
        // 按钮体。实心 FilledButton 的填充本就是前景色，多一圈同色边无害。
        side: eink ? BorderSide(color: cs.outline) : null,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: const StadiumBorder(),
        minimumSize: const Size(64, 40),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        textStyle: tt.labelLarge?.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        iconSize: 18,
        foregroundColor: eink ? null : cs.onSurface,
        side: BorderSide(color: eink ? cs.outline : cs.outlineVariant),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: const StadiumBorder(),
        minimumSize: const Size(48, 40),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        textStyle: tt.labelLarge?.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        iconSize: 18,
      ),
    ),
    // MD3 设计系统的 ElevatedButton 走官方 M3 Expressive 实现（material_ui 1.11：
    // 尺寸 / 形状变体、按压形变与选中态），与 iconButtonTheme 同口径；Apple 与
    // 墨水屏保持 M3 原件。M3E 下不写 shape：静止态本就是全圆角，写死
    // StadiumBorder 会盖掉官方的按压 / 选中形变。其余尺寸、字重沿用 2026-10-04
    // 的按钮统一口径。
    elevatedButtonTheme: ElevatedButtonThemeData(
      variant: appleDesign || eink ? null : StyleVariant.material3Expressive,
      style: ElevatedButton.styleFrom(
        shape: appleDesign || eink ? const StadiumBorder() : null,
        minimumSize: const Size(64, 40),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        textStyle: tt.labelLarge?.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        iconSize: 18,
        elevation: 0,
        backgroundColor: eink ? null : cs.surfaceContainerHigh,
      ),
    ),
    // Apple 文本选区（用户 2026-10-04：黑白主题下选中文字被黑色选区盖住）：
    // 单色强调色不能直接当选区色；改用 macOS 默认的蓝灰选区，彩色强调色取淡色。
    textSelectionTheme: appleDesign
        ? TextSelectionThemeData(
            cursorColor: cs.primary,
            selectionColor: monochromeAccent
                ? (cs.brightness == Brightness.dark
                      ? const Color(0xFF3F638B)
                      : const Color(0xFFB4D5FE))
                : cs.primary.withValues(alpha: 0.28),
            selectionHandleColor: monochromeAccent
                ? const Color(0xFF0A84FF)
                : cs.primary,
          )
        : null,
    dividerTheme: DividerThemeData(
      color: cs.outlineVariant,
      // E-ink panels can't render a crisp half-pixel hairline; use a full
      // pixel so dividers stay solid black/white lines.
      // M3 / M3E 分隔线规格 1dp outlineVariant（此前 0.5 的发丝线在 1x 屏上
      // 被抗锯齿成半透明灰，与 M3E 色块分层的力度不匹配）。
      thickness: 1,
    ),
  );
}

/// 把已成型的 [base] 换成 [scheme] 重走一遍工厂：组件主题（菜单 / 对话框 / 弹层
/// / 提示条 / 滑条……的底色与前景）全按新 scheme 重算，字阶、设计系统、玻璃材质、
/// 墨水屏、外壳样式、平台沿用 [base]；[base] 上的其它主题扩展原样保留（新工厂
/// 产物同类型的扩展优先）。
///
/// 外壳样式（[FushiShellTheme]）必须显式传回工厂：工厂缺省是
/// `const FushiShellTheme()`，它产出的同类扩展在合并时排在后面、会盖掉 [base]
/// 上用户的那份——重新取色的子树（色块取色、歌词、视频面板、遥控页）里圆角
/// 平滑、侧栏样式、库页布局、色块摆放全被打回默认；平滑圆角还烤进了组件形状。
/// 单色强调色（`monochromeAccent`）不沿用：重新取色就是要换成新的强调色。
///
/// 为什么不能 `base.copyWith(colorScheme: scheme)`：工厂把 scheme 颜色**烤进**了
/// 各组件主题（popupMenuTheme.color = surfaceContainer 等），只换 colorScheme
/// 时那些组件仍是旧色——歌词模式按封面取色后，⋯ 菜单仍是全局主题的深蓝表面。
ThemeData rethemeFushiWithScheme(ThemeData base, ColorScheme scheme) {
  final FushiGlassTheme? glass = base.extension<FushiGlassTheme>();
  final ThemeData rebuilt = buildFushiThemeData(
    scheme: scheme,
    textTheme: base.textTheme,
    eink: base.extension<FushiEinkTheme>()?.einkMode ?? false,
    glass: glass?.material ?? FushiGlassMaterial.off,
    glassDesign: glass?.glassDesign ?? false,
    shell: base.extension<FushiShellTheme>() ?? const FushiShellTheme(),
  );
  return rebuilt.copyWith(
    platform: base.platform,
    // 不写显式类型实参：`<ThemeExtension<dynamic>>[]` 在 CFE 里会按 F-有界
    // 实参推成 ThemeExtension<ThemeExtension<dynamic>>，spread 编译不过。
    extensions: [...base.extensions.values, ...rebuilt.extensions.values],
  );
}

/// 选择类控件（开关 / 复选 / 单选）的柔和状态层：M3 默认 8%–10% 的整圆状态层
/// 在成片的设置列表里一路扫过去很跳，悬停压到 5%，按下 / 焦点保留 10%（焦点
/// 环另由 FushiFocusTarget 画）。选中态用 primary、未选中用 onSurface，与 M3
/// 同角色。
WidgetStateProperty<Color?> _fushiSoftStateLayer(ColorScheme cs) {
  return WidgetStateProperty.resolveWith((Set<WidgetState> states) {
    final Color base = states.contains(WidgetState.selected)
        ? cs.primary
        : cs.onSurface;
    final double opacity = FushiStateLayer.opacityFor(states, soft: true);
    return opacity == 0 ? null : base.withValues(alpha: opacity);
  });
}

/// Apple 设计系统兜底的菜单面板（裸 [MenuAnchor] / [DropdownMenu] 等没走
/// `showFushiMenu` 的残留调用点）：macOS 26 / iOS 26 菜单的小圆角浮层——
/// 抬高一档的系统面板色、0.5pt 分隔线描边、圆角 12、四周内缩 5，**无 M3
/// elevation 阴影与 tint**。毛玻璃下 [background] 已是半透明面板色。
@visibleForTesting
MenuStyle fushiAppleMenuPanelStyle({
  required FushiAppleColors apple,
  required Color background,
}) {
  return MenuStyle(
    backgroundColor: WidgetStatePropertyAll<Color>(background),
    surfaceTintColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    elevation: const WidgetStatePropertyAll<double>(0),
    shadowColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
      EdgeInsets.all(5),
    ),
    shape: WidgetStatePropertyAll<OutlinedBorder>(
      RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(Radius.circular(12)),
        side: BorderSide(color: apple.separator, width: 0.5),
      ),
    ),
  );
}

/// Apple 设计系统兜底的裸 [Tooltip]（没走 [FushiTooltip] 的残留调用点）：
/// macOS 帮助标签式的小浮层——系统面板色底、0.5pt 分隔线描边、圆角 6、
/// bodySmall 字阶 label 色文字，**无阴影**；悬停 / 收起时序与 MD3 相同（400 / 100ms）。
@visibleForTesting
TooltipThemeData fushiAppleTooltipTheme({
  required FushiAppleColors apple,
  required TextTheme tt,
  required Color background,
}) {
  return TooltipThemeData(
    waitDuration: const Duration(milliseconds: 400),
    exitDuration: const Duration(milliseconds: 100),
    constraints: const BoxConstraints(minHeight: 22),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: background,
      borderRadius: const BorderRadius.all(Radius.circular(6)),
      border: Border.all(color: apple.separator, width: 0.5),
    ),
    textStyle: (tt.bodySmall ?? const TextStyle()).copyWith(
      color: apple.label,
      fontWeight: FontWeight.w400,
    ),
  );
}

/// 主题工厂里由设计系统偏好决定的两项输入（是否 Apple 设计系统、生效玻璃画质），
/// 由 `DesignSystemPreference.designSystemInputs` 唯一派生。需要「按 app 当前设计
/// 系统另建一份主题」的地方（书内查词弹窗）整份传它，不在消费端重判设计系统。
@immutable
final class FushiDesignSystemInputs {
  const FushiDesignSystemInputs({
    this.glassDesign = false,
    this.glass = FushiGlassMaterial.off,
  });

  /// MD3（M3E）设计系统、玻璃关。
  static const FushiDesignSystemInputs material = FushiDesignSystemInputs();

  final bool glassDesign;
  final FushiGlassMaterial glass;

  @override
  bool operator ==(Object other) =>
      other is FushiDesignSystemInputs &&
      other.glassDesign == glassDesign &&
      other.glass == glass;

  @override
  int get hashCode => Object.hash(glassDesign, glass);
}

/// [buildFushiThemeData] 的全部输入；值相等即可复用同一份 ThemeData。
///
/// [platform] 不是工厂参数：`ThemeData` 构造时自己读 [defaultTargetPlatform]
/// 定 `ThemeData.platform`，所以它也是产物的隐式输入（测试里会用
/// `debugDefaultTargetPlatformOverride` 切换）。
@immutable
final class FushiThemeDataInputs {
  FushiThemeDataInputs({
    required this.scheme,
    required this.textTheme,
    required this.eink,
    required this.glass,
    required this.glassDesign,
    required this.shell,
    required this.monochromeAccent,
  }) : platform = defaultTargetPlatform;

  final ColorScheme scheme;
  final TextTheme textTheme;
  final bool eink;
  final FushiGlassMaterial glass;
  final bool glassDesign;
  final FushiShellTheme shell;
  final bool monochromeAccent;
  final TargetPlatform platform;

  /// 按这份输入走一遍 [buildFushiThemeData]。
  ThemeData build() => buildFushiThemeData(
    scheme: scheme,
    textTheme: textTheme,
    eink: eink,
    glass: glass,
    glassDesign: glassDesign,
    shell: shell,
    monochromeAccent: monochromeAccent,
  );

  @override
  bool operator ==(Object other) =>
      other is FushiThemeDataInputs &&
      other.scheme == scheme &&
      other.textTheme == textTheme &&
      other.eink == eink &&
      other.glass == glass &&
      other.glassDesign == glassDesign &&
      other.shell == shell &&
      other.monochromeAccent == monochromeAccent &&
      other.platform == platform;

  @override
  int get hashCode => Object.hash(
    scheme,
    textTheme,
    eink,
    glass,
    glassDesign,
    shell,
    monochromeAccent,
    platform,
  );
}
