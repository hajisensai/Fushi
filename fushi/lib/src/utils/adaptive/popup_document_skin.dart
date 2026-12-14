import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_native_material.dart';

/// 查词弹窗 WebView 文档挂不挂 M3 Expressive 视觉层 `html.fushi-m3e`：Material 设计
/// 系统（主题上没挂 Apple 色板扩展 [FushiAppleColors]）且不是墨水屏。源文本条
/// （`SourceLookupTextPanel`）的命中高亮口径也只按这一份判，与卡内命中同色（BUG-3267）。
bool popupDocumentM3eLayer(ThemeData theme, {required bool eink}) =>
    !eink && theme.extension<FushiAppleColors>() == null;

/// 查词弹窗 WebView 文档上随设计系统挂的 class（`popup.css` 吃它们）：
/// `fushi-glass-host`（压在玻璃材质上）、`fushi-solid-backdrop`（背后采不到、文档
/// 浮层用实底）、`fushi-apple`（Apple 外观层）、`fushi-m3e`（M3 Expressive 视觉层）。
/// 返回逐枚 `classList.toggle` 的 JS——用 toggle 不用 add：in-app 热槽 WebView 跨渲染
/// 持久，切设计系统 / 墨水屏后重注入必须能摘掉。
///
/// 「当前是哪套设计系统」只在这里（设计系统层）判，功能层的注入模板只拼接结果；
/// 判据是主题上挂没挂 Apple 色板扩展 [FushiAppleColors]（只挂在 Apple 主题上）——
/// 注入在弹窗 widget 测试里会被未 initialise 的裸 AppModel 调到，主题才是这里已有
/// 的真相源。
String popupDocumentSkinClassJs(
  ThemeData theme, {
  required bool globalLookup,
  required bool mobileExternal,
  required bool eink,
}) {
  // 弹窗卡面由 Flutter [FushiPopupSurface] 画（app 内两套设计系统都是压在正文上的
  // 玻璃——与浏览器扩展同一材质；独立窗是不透明面板），WebView 文档背景透明、词条
  // 直接落在材质上，并与扩展同一套强调色淡染（popup.css `html.fushi-glass-host`）。
  // 桌面全局查词窗（.global-lookup）卡面是文档自己的 body，不挂；墨水屏不挂。
  // toggle 同 eink：热槽跨渲染持久，开墨水屏后必须摘掉。
  final bool glassHost = !globalLookup && !eink;
  // 背后能不能真模糊（宿主能力声明）：iOS / macOS 的弹窗 WebView 是原生平台视图，
  // Flutter 画在它背后的面板与正文都采不到，文档里的浮层（音频源菜单）用实底；
  // 其它平台菜单的 backdrop-filter 真能模糊下面的词条——包括 Android：它的 WebView
  // 虽是 Hybrid Composition（Flutter 面板因此恒不透明，见 fushiPopupBackdropSampleable），
  // 菜单模糊的是同一文档里的词条，在 Chromium 自己的合成器里完成，与 Flutter 无关。
  // 宿主在 WebView 下方垫了原生系统材质（NSVisualEffectView / UIVisualEffectView，
  // [fushiNativePopupMaterialAvailable]）时，背后是真模糊，走与其它平台同一档。
  final bool solidBackdrop =
      (theme.platform == TargetPlatform.iOS ||
          theme.platform == TargetPlatform.macOS) &&
      !(glassHost &&
          !mobileExternal &&
          fushiNativePopupMaterialAvailable(
            theme: theme,
            highContrast: WidgetsBinding
                .instance
                .platformDispatcher
                .accessibilityFeatures
                .highContrast,
          ));
  // Apple 设计系统（色板扩展 [FushiAppleColors] 只挂在 Apple 主题上）：popup.css 的
  // `html.fushi-apple:not(.eink)` 整层（词条卡、SF 字形按钮、行尾 chevron、强调色淡染）。
  // 与下面的 M3E 层对称，只看设计系统本身、不随玻璃宿主：桌面全局查词窗与 app 外窗
  // 同样是 Apple 外观，与浏览器扩展的 Cupertino 风格同一层（用户 2026-11-29「浏览器、
  // 全局、app 内查词样式统一，以浏览器为主，区分 Material / Cupertino」；此前只随玻璃
  // 宿主挂，全局查词窗在 Apple 下两层都不挂、落回基础样式，BUG-5623）。墨水屏不挂；
  // toggle 同上要能摘除。
  final bool appleDesign = !eink && theme.extension<FushiAppleColors>() != null;
  // M3 Expressive 视觉层（用户 2026-10-05：Material 设计系统一律 M3E）：popup.css 的
  // `html.fushi-m3e` 段把卡片 / 标签 / 动作按钮 / 提示 / 菜单换成 M3E 色块与形状。
  // 只看设计系统本身（不随玻璃宿主）：桌面全局查词窗与 app 外窗同样是 Material。
  // 墨水屏与 Apple 设计系统不挂。减弱动态效果（系统无障碍「关闭动画」）挂
  // fushi-reduced-motion，CSS 侧归零按压位移与过渡（CSS 不能写 @media，见生成器）。
  final bool m3e = popupDocumentM3eLayer(theme, eink: eink);
  return "document.documentElement.classList.toggle('fushi-glass-host', $glassHost);\n"
      "document.documentElement.classList.toggle('fushi-solid-backdrop', $solidBackdrop);\n"
      "document.documentElement.classList.toggle('fushi-apple', $appleDesign);\n"
      "document.documentElement.classList.toggle('fushi-m3e', $m3e);\n";
}
