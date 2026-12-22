import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/system_transparency.dart';
import 'package:fushi/src/utils/window_caption_channel.dart';

/// macOS 标准标题栏高度（逻辑像素）。`main.dart` 无条件启用透明标题栏 +
/// full-size content view（`WindowManipulator`，Mica / vibrancy 窗口材质需要），Flutter 内容会整块
/// 延伸到红黄绿交通灯按钮下方；而 macOS full-size content view 下 embedder 不把
/// 交通灯上报为 `MediaQuery.padding.top`（上报 0），所以普通 `SafeArea` 挡不住。
/// Material 桌面壳需要用它给 `SafeArea.minimum` 预留顶部内边距，让交通灯落在这条
/// 保留带里、不再压住导航 rail / 返回按钮（BUG-869）。交通灯直径 12pt、约在
/// y=[6,18]，28pt 足以完全让位。
const double kMacTitleBarHeight = 28.0;

/// 墨水屏模式标志的 ThemeExtension 载体。挂在 ThemeNotifier._buildThemeData 的
/// extensions 里，使任意 widget 可经 `Theme.of(context)` 感知 eink（用于把入场
/// 淡入/滑出等 Flutter 侧动画时长归零），零新增数据流、随主题重建自动更新。
@immutable
class FushiEinkTheme extends ThemeExtension<FushiEinkTheme> {
  const FushiEinkTheme(this.einkMode);

  final bool einkMode;

  @override
  FushiEinkTheme copyWith({bool? einkMode}) {
    return FushiEinkTheme(einkMode ?? this.einkMode);
  }

  @override
  FushiEinkTheme lerp(
    covariant ThemeExtension<FushiEinkTheme>? other,
    double t,
  ) {
    return this;
  }
}

/// True 当墨水屏模式开启（读不到扩展时为 false，测试裸 ThemeData 零破坏）。
bool isEinkTheme(BuildContext context) {
  return Theme.of(context).extension<FushiEinkTheme>()?.einkMode ?? false;
}

/// Apple（Cupertino）设计系统下悬浮控件层（按钮、栏、菜单、对话框）的玻璃画质
/// 档位，即设置 › 外观 ›「玻璃画质」。与颜色主题正交：颜色仍由 ColorScheme
/// 决定，这里只决定表面是实色还是哪一档 `liquid_glass_widgets` 玻璃。
///
/// 判据只有一处：[glassMaterialOf]（已扣除墨水屏 / 增强对比度 / 着色器支持）；
/// 消费端只读它，不自己再看偏好。MD3（M3E）恒为 [off]。
enum FushiGlassMaterial {
  /// 实色：无模糊、无着色器（2026-10-12 起 Apple 外观的观感）。系统「降低透明度
  /// / 增强对比度」、墨水屏下强制此档。
  off,

  /// 精简：`GlassQuality.minimal`，零自定义着色器，BackdropFilter 模糊 +
  /// iOS 27 中性色调（`GlassThemeVariant.minimalLight` / `minimalDark`）。默认档。
  minimal,

  /// 标准：`GlassQuality.standard`，轻量着色器（高光边 + 折射），Skia 也能跑。
  standard,

  /// 高级：静态主表面（栏、对话框、菜单）与库的英雄控件用
  /// `GlassQuality.premium`（完整 iOS 27 材质），其余 standard。premium 需要
  /// 引擎支持着色器 ImageFilter（Impeller），否则 [glassMaterialOf] 降为 [standard]。
  premium;

  /// 偏好 `glass_quality` 缺省 / 读不懂时的档位。
  static const FushiGlassMaterial defaultTier = FushiGlassMaterial.minimal;

  /// 偏好值（`glass_quality`，存枚举名）→ 枚举；缺省 / 未知值回落 [defaultTier]。
  static FushiGlassMaterial fromPrefValue(String? value) {
    for (final FushiGlassMaterial m in FushiGlassMaterial.values) {
      if (m.name == value) return m;
    }
    return defaultTier;
  }

  /// 是否走库的着色器路径（standard / premium）。
  bool get usesShader =>
      this == FushiGlassMaterial.standard || this == FushiGlassMaterial.premium;
}

/// 玻璃材质的 ThemeExtension 载体，与 [FushiEinkTheme] 同一写法：挂在
/// `buildFushiThemeData` 的 extensions 里，随主题重建自动更新。
@immutable
class FushiGlassTheme extends ThemeExtension<FushiGlassTheme> {
  const FushiGlassTheme(this.material, {this.glassDesign = false});

  /// 玻璃画质档位（off / minimal / standard / premium），已扣除系统降低透明度。
  final FushiGlassMaterial material;

  /// 是否「玻璃」设计系统：为 true 时共享组件与控件包装渲染
  /// `liquid_glass_widgets` 组件族（与 MD3 并列的另一套组件），即使
  /// [material] 因降低透明度 / 高对比度回退为 off，组件族也不变——只是
  /// 玻璃变成实心。见 [isGlassDesign]。
  final bool glassDesign;

  @override
  FushiGlassTheme copyWith({FushiGlassMaterial? material, bool? glassDesign}) {
    return FushiGlassTheme(
      material ?? this.material,
      glassDesign: glassDesign ?? this.glassDesign,
    );
  }

  @override
  FushiGlassTheme lerp(
    covariant ThemeExtension<FushiGlassTheme>? other,
    double t,
  ) {
    return this;
  }
}

/// 引擎是否支持着色器 ImageFilter（液态玻璃的前提）。测试可覆盖。
@visibleForTesting
bool Function() debugShaderFilterSupported = () =>
    ImageFilter.isShaderFilterSupported;

/// 当前上下文实际生效的玻璃画质档位——全应用唯一判据。墨水屏（半透明 = 灰阶
/// 抖动 + 残影）与系统「增强对比度」（[MediaQueryData.highContrast]）下一律回退
/// [FushiGlassMaterial.off]（系统「降低透明度」已在主题层扣除）；读不到扩展
/// （测试裸 ThemeData、查词弹窗主题）同样是 off。[FushiGlassMaterial.premium]
/// 在不支持着色器 ImageFilter 的引擎上降为 standard（standard 的轻量着色器是
/// 普通片元着色器，不需要 ImageFilter.shader，Skia 上照样能跑）。
FushiGlassMaterial glassMaterialOf(BuildContext context) {
  final FushiGlassMaterial material =
      Theme.of(context).extension<FushiGlassTheme>()?.material ??
      FushiGlassMaterial.off;
  if (material == FushiGlassMaterial.off) return material;
  if (isEinkTheme(context)) return FushiGlassMaterial.off;
  if (MediaQuery.maybeHighContrastOf(context) ?? false) {
    return FushiGlassMaterial.off;
  }
  if (material == FushiGlassMaterial.premium && !debugShaderFilterSupported()) {
    return FushiGlassMaterial.standard;
  }
  return material;
}

/// 窗口级系统材质（Windows 11 Mica / macOS `NSVisualEffectView` vibrancy）是否
/// 请求开启。
///
/// 与 [glassMaterialOf]（组件悬浮面画不画玻璃）**解耦**：所有者 2026-10-13
/// 拍板 Apple（Cupertino）设计系统组件悬浮面实色，但窗口级材质保留——所以这里
/// 不看材质档（[FushiGlassTheme.material] 已钉成 off），只看三件事：设计系统
/// （[glassDesign]，墨水屏下 [isGlassDesign] 恒 false）、系统「降低透明度」
/// （[reduceTransparency]）与「增强对比度」（[highContrast]）。平台支不支持由
/// 原生侧判，结果回写 `WindowCaptionChannel.systemBackdropActive`。
bool fushiWindowBackdropRequested({
  required bool glassDesign,
  required bool reduceTransparency,
  required bool highContrast,
}) {
  return glassDesign && !reduceTransparency && !highContrast;
}

/// [fushiWindowBackdropRequested] 的 BuildContext 版：系统「降低透明度」读
/// [SystemTransparency] 镜像（它变化时 ThemeNotifier 通知、根 build 重跑）。
bool windowBackdropRequestedOf(BuildContext context) {
  return fushiWindowBackdropRequested(
    glassDesign: isGlassDesign(context),
    reduceTransparency: SystemTransparency.reduceTransparency.value,
    highContrast: MediaQuery.maybeHighContrastOf(context) ?? false,
  );
}

/// 按当前设计系统向原生 runner 下发系统窗口材质（Windows 11 Mica / macOS
/// NSVisualEffectView vibrancy），[dark] 是已落定主题的明暗。根 build 每次换主题都
/// 调一次。判据只用 [windowBackdropRequestedOf]（设计系统 + 降低透明度 + 增强对比度），
/// 刻意不看组件材质档 [glassMaterialOf]（所有者 2026-10-13：Apple 浮层是实色、材质
/// 钉成 off，但窗口级 Mica / vibrancy 保留）。守卫见
/// `test/widgets/window_backdrop_decoupling_test.dart`。
void syncWindowSystemBackdrop(BuildContext context, {required bool dark}) {
  WindowCaptionChannel.setSystemBackdrop(
    mica: windowBackdropRequestedOf(context),
    dark: dark,
  );
}

/// 当前上下文是否走「玻璃」设计系统的组件族（`liquid_glass_widgets`）。
/// 与 [glassMaterialOf] 正交：后者决定表面透不透明，这里决定渲染 MD3 还是
/// 玻璃组件。墨水屏下恒 false（墨水屏的可读性调校全建在 MD3 组件上）；
/// 读不到扩展（测试裸 ThemeData、查词弹窗主题）同样 false。
bool isGlassDesign(BuildContext context) =>
    isGlassDesignTheme(Theme.of(context));

/// [isGlassDesign] 的 ThemeData 版：手里只有主题、没有 BuildContext 的装配点（例如
/// 生成 WebView 注入样式）用它，与 [isGlassDesign] 同一判据。
bool isGlassDesignTheme(ThemeData theme) {
  if (theme.extension<FushiEinkTheme>()?.einkMode ?? false) return false;
  return theme.extension<FushiGlassTheme>()?.glassDesign ?? false;
}

/// 当前上下文的**内容层**——列表行、分组列表、设置分组、首页小组件 / 分区卡与迷你
/// 列表行——是否用 Apple（iOS inset grouped）那一套实现。
///
/// 2026-12-15 用户拍板：Fushi 设计（M3E 皮，[isGlassDesign] 为 false）的列表与首页
/// 也直接用 Apple 的实现（iOS 行度量、chevron、按下变淡、iOS 分组卡 / 小组件卡、iOS
/// 字阶），只保留 Fushi 的主题色当强调色——[appleColorsOf] 在 Fushi 主题下按
/// `colorScheme.primary` 重建强调色。普通输入框、下拉触发器与分组输入行随内容层
/// （2026-12-22：与 Cupertino 列表放在一起，M3 的下划线字段不搭）。选择类
/// 控件与模态浮层见 [usesAppleControls]；导航、栏、按钮仍按 [isGlassDesign] 分两套，
/// 与本判据正交。
///
/// 判据：挂了 Fushi 主题扩展（[FushiGlassTheme]，`buildFushiThemeData` 必挂）且不是
/// 墨水屏。Apple 设计系统下恒为真（[isGlassDesign] 蕴含本判据）；墨水屏走 M3E（可读性
/// 调校全建在 M3E 组件上）；读不到扩展（测试裸 ThemeData、查词弹窗主题）与
/// [isGlassDesign] 同口径按 M3E。功能页不直接读它，经 `fushiStyleByContentSkin` /
/// `FushiContentSkinSwitch` 分派。
bool usesAppleContentLayer(BuildContext context) =>
    usesAppleContentLayerTheme(Theme.of(context));

/// 菜单与下拉是否用从触发按钮里长出、收回时并回按钮的流体形变（库的 `GlassMenu`）。
/// 两套设计共用形变，材质各自决定：Apple 按玻璃画质档，Fushi 恒为不透明实色
/// （2026-12-22 用户要求「流体状、不加玻璃」）。墨水屏维持静态 M3E 菜单。
bool usesFluidMenu(BuildContext context) => usesAppleContentLayer(context);

/// 选择类控件（开关 / 滑条 / 勾选 / 单选 / 分段）与模态浮层（对话框 / 底部弹层）
/// 是否走 Cupertino 实现（用户 2026-12-22「按建议」：Fushi 设计也换，只保留主题色当
/// 强调色）。分类胶囊、导航、按钮、栏仍按 [isGlassDesign] 分两套；墨水屏走 M3E。
bool usesAppleControls(BuildContext context) => usesAppleContentLayer(context);

/// [usesAppleContentLayer] 的 ThemeData 版，同一判据。
bool usesAppleContentLayerTheme(ThemeData theme) {
  if (theme.extension<FushiEinkTheme>()?.einkMode ?? false) return false;
  return theme.extension<FushiGlassTheme>() != null;
}

/// eink 下把不定态进度（`value == null`）钉成 0：不定态是一条永不停歇的往复
/// 动画，墨水屏上等于整条进度带持续局部刷新（残影 + 闪烁）；旁边的文案已经在
/// 说「正在下载 / 同步中」，静止的空轨道足够表达。非 eink 原样返回。
double? einkSafeProgressValue(BuildContext context, double? value) {
  return isEinkTheme(context) ? (value ?? 0) : value;
}
