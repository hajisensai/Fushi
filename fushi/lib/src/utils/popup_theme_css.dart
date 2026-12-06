// 查词弹窗主题 CSS 变量的单一真源。
//
// 三个消费方从同一 ColorScheme 派生同一组弹窗 CSS 变量，此前各自手抄一份并已
// 出现漂移风险（BUG-688 / BUG-736 均由「漏抄一处」引发）：
//   1. BrowserExtensionHost.browserExtensionThemeColors()（浏览器扩展经查词响应 `theme` 字段下发）；
//   2. popup_settings_injection.dart 的 _themeVariablesJs（in-app / app 外弹窗注入体）；
//   3. dictionary_popup_webview.dart 的 _themeVariablesJs（热槽 WebView 主题重注）。
// 本文件收敛「颜色→CSS 字符串」的格式化 helper 与核心变量的取值公式；变量名字面量
// 仍保留在各调用点（多份源码扫描守卫钉死了那些字面量，见
// browser_extension_theme_var_parity_guard_test / popup_dictionary_columns_test 等）。
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';

/// [c] 的不透明 CSS `rgb(r, g, b)` 串。算法保持 `(分量 * 255.0).round().clamp(0, 255)`
/// 逐字节等价（与历史各手抄版一致），不得改成 `.toARGB32()` 等别的取整路径。
String cssRgb(Color c) =>
    'rgb(${(c.r * 255.0).round().clamp(0, 255)}, '
    '${(c.g * 255.0).round().clamp(0, 255)}, '
    '${(c.b * 255.0).round().clamp(0, 255)})';

/// spec 2026-07-10 §6 — [c] 的裸 `r, g, b` 三元组，供 popup.css 的
/// `rgba(var(--fushi-card-bg-rgb), var(--fushi-card-bg-alpha))` 组装半透明卡
/// 背景（`--background-color` 是不透明 `rgb()`，纯 CSS 无法给它加 alpha）。
String cssRgbTriplet(Color c) =>
    '${(c.r * 255.0).round().clamp(0, 255)}, '
    '${(c.g * 255.0).round().clamp(0, 255)}, '
    '${(c.b * 255.0).round().clamp(0, 255)}';

/// [c] 的 `rgba(r, g, b, 0.35)` 串——查到词高亮色（primary @0.35 alpha）的固定配方。
String cssRgba035(Color c) => 'rgba(${cssRgbTriplet(c)}, 0.35)';

/// 弹窗卡面色：跟随当前主题的 MD3 `scheme.surface`。
///
/// 2026-08-23 的「对齐 Niratan」曾把这里钉成纯白 #FFF / 纯黑 #000
/// （Niratan DictionaryPopupMaterial.GetOpaqueSurfaceColor 的取值），但那是
/// Niratan 自己的色彩体系；Fushi 全应用走 MD3 种子色，弹窗突然变纯
/// 白/纯黑会与它贴着的阅读器、视频页、设置页底色割裂（用户反馈：
/// 背景色不对，抜的时候抜过头了）。因此只保留那批改动里的窗体观感
/// （伴随投影窗 / 系统灰描边 / 悬停浮现滚动条），底色回到主题真值。
///
/// 用户手动指定的词典底色 [override]（overrideDictionaryColor）优先级不变；
/// 四个消费方（AppModel 扩展 theme map、两个 in-app 注入器、热槽 WebView
/// 初始 HTML）统一走本 helper，防再漂移（BUG-688/736 同型教训）。
Color popupCardSurface({required ColorScheme scheme, Color? override}) =>
    override ?? scheme.surface;

/// 三个弹窗表面共用的核心主题变量（变量名 → CSS 值，保序）。
///
/// 调用点差异通过参数表达，不在此分支：
/// - [backgroundColor]：`popupCardSurface(...)`（跟随主题 `scheme.surface`，
///   词典底色覆盖优先）；
/// - [surfaceContainerHigh]：in-app 两个注入器传 `scheme.surfaceContainerHigh`，
///   浏览器扩展侧历史行为是 `overrideDictionaryColor ?? scheme.surfaceContainerHigh`；
/// - [dictionaryColumns]：`popupDictionaryColumns` 偏好。
/// 扩展独有的 `--fushi-color-scheme` / `--fushi-popup-*` / `--fushi-swipe-close`
/// 与 in-app 独有的 `data-theme` 属性、文档 class 仍留在各调用点。
Map<String, String> buildPopupThemeCssVars({
  required ColorScheme scheme,
  required Color backgroundColor,
  required Color surfaceContainerHigh,
  required int dictionaryColumns,
}) {
  return <String, String>{
    '--fushi-primary-highlight': cssRgba035(scheme.primary),
    '--text-color': cssRgb(scheme.onSurface),
    '--background-color': cssRgb(backgroundColor),
    '--fushi-card-bg-rgb': cssRgbTriplet(backgroundColor),
    '--md-surface-container': cssRgb(scheme.surfaceContainer),
    '--md-surface-container-high': cssRgb(surfaceContainerHigh),
    '--md-on-surface': cssRgb(scheme.onSurface),
    '--md-on-surface-variant': cssRgb(scheme.onSurfaceVariant),
    '--md-outline-variant': cssRgb(scheme.outlineVariant),
    '--md-primary': cssRgb(scheme.primary),
    '--md-on-primary': cssRgb(scheme.onPrimary),
    // M3E 视觉层（popup.css `html.fushi-m3e` / m3e-tokens.css 的 --md-sys-color-*）
    // 要的饱和 container 色块与反色 / 分层表面角色。缺席时 CSS 按 --md-primary 推导回退。
    '--md-primary-container': cssRgb(scheme.primaryContainer),
    '--md-on-primary-container': cssRgb(scheme.onPrimaryContainer),
    '--md-secondary-container': cssRgb(scheme.secondaryContainer),
    '--md-on-secondary-container': cssRgb(scheme.onSecondaryContainer),
    '--md-tertiary': cssRgb(scheme.tertiary),
    '--md-on-tertiary': cssRgb(scheme.onTertiary),
    '--md-tertiary-container': cssRgb(scheme.tertiaryContainer),
    '--md-on-tertiary-container': cssRgb(scheme.onTertiaryContainer),
    '--md-surface-container-low': cssRgb(scheme.surfaceContainerLow),
    '--md-surface-container-highest': cssRgb(scheme.surfaceContainerHighest),
    '--md-outline': cssRgb(scheme.outline),
    '--md-inverse-surface': cssRgb(scheme.inverseSurface),
    '--md-inverse-on-surface': cssRgb(scheme.onInverseSurface),
    '--md-error': cssRgb(scheme.error),
    '--fushi-radius-card': '${FushiRadii.cardValue.toInt()}px',
    '--dict-columns': '$dictionaryColumns',
  };
}

/// 查词弹窗的「显示偏好」：popup.js 读的同名 `window.*` 全局。app 内弹窗由
/// popup_settings_injection 直接注入；浏览器扩展只能经查词响应的 `theme` 通道拿，
/// 由 [buildPopupDisplayPrefsThemeVars] 编成字符串键，扩展 `vendor/dict-media.js` 的
/// `applyFushiPopupDisplayPrefs` 解回同名全局（BUG-4935）。
typedef PopupDisplayPrefs = ({
  bool dedupPitch,
  bool harmonicFrequency,
  bool showExpressionTags,
  bool collapseDictionaries,
  bool compactGlossaries,
  int autoExpandRows,
  List<String> collapsedDictionaryNames,
  List<String> expandedDictionaryNames,
  List<String> kanjiCollapsedDictionaryNames,
  List<String> kanjiExpandedDictionaryNames,
});

/// [prefs] 编成扩展 theme 通道的键值（非 CSS 变量、仅扩展 JS 消费，与 `--fushi-swipe-close`
/// 同法）：布尔 `'1'` / `'0'`，行数十进制整数，词典名单 JSON 数组。
///
/// BUG-4935：此前这批偏好只有「音调去重」一项接进了 theme，`autoExpandRows` /
/// `collapseDictionaries` / `harmonicFrequency` 等在扩展里恒 undefined——词典全部展开、
/// 词频不聚合，与 app 内设置无关。所有显示偏好收口到这一个编码点，扩展侧一个解码点。
Map<String, String> buildPopupDisplayPrefsThemeVars(PopupDisplayPrefs prefs) =>
    <String, String>{
      '--fushi-dedup-pitch': prefs.dedupPitch ? '1' : '0',
      '--fushi-harmonic-frequency': prefs.harmonicFrequency ? '1' : '0',
      '--fushi-expression-tags': prefs.showExpressionTags ? '1' : '0',
      '--fushi-collapse-dicts': prefs.collapseDictionaries ? '1' : '0',
      '--fushi-compact-glossaries': prefs.compactGlossaries ? '1' : '0',
      '--fushi-auto-expand-rows': '${prefs.autoExpandRows}',
      '--fushi-collapsed-dicts': jsonEncode(prefs.collapsedDictionaryNames),
      '--fushi-expanded-dicts': jsonEncode(prefs.expandedDictionaryNames),
      '--fushi-kanji-collapsed-dicts': jsonEncode(
        prefs.kanjiCollapsedDictionaryNames,
      ),
      '--fushi-kanji-expanded-dicts': jsonEncode(
        prefs.kanjiExpandedDictionaryNames,
      ),
    };
