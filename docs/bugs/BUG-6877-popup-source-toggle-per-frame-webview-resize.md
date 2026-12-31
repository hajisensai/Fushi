## BUG-6877 · 应用外查词展开 / 收起句子时逐帧改 WebView 高度，快捷跳转按钮条停顿与分步跳变
- **报告**：2026-12-26（反馈 `fypA6aWBRE`：Android 15 `SM-C5560` 应用外查词展开句子后快捷条被裁出视野约 2.5s 才跳出折叠钮 `↕`；收起句子后纹理卡在旧高度 400–500ms、随后分两步跳到底边）
- **真实性**：✅ 真 bug。根因（基准 `origin/develop @ 82114bb99b`）：
  1. `fushi/lib/src/pages/implementations/popup_dictionary_page.dart:1003-1021, 1100-1112`：`_buildSourceRegion` 包了 `FushiAnimatedSize(duration: FushiMotion.short, ...)`，与下方 `Expanded(child: _buildStack(...))` 同在 `Column` 中；
  2. `fushi/lib/src/pages/implementations/dictionary_popup_layer.dart:1009`（`popupWebViewOverflow`）的 `extra`（`webViewOverflowHeight`）只补偿整卡自适应收缩，不补偿源文本条高度变化；
  3. 展开/收起动画期间每帧都在改 `Expanded` 下的 `BoxConstraints` → 每帧都对原生 `DictionaryPopupWebView` 做布局 resize。Android `:popup` 进程走 TLHC（`fushi/lib/popup_main.dart:58`：`dictionaryPopupWebViewUsesHybridComposition = false` → `SurfaceAndroidViewController`），每帧连发 `setSize` 造成表面重建与 Chromium 排版排队滞后，叠加 `tools/popup/src/95-jump-bar.js:18, 310-318` 的 `320px` 折叠阈值硬切，表现为停顿数秒与分步跳变。
- **[x] ① 已修复** — `fushi/lib/src/pages/implementations/popup_dictionary_page.dart` 的 `_buildSourceRegion` 移除 `FushiAnimatedSize`（及不再使用的 motion/animated_size import），改为单次切到终态高度（收起返回 `SizedBox.shrink()`，展开返回 `BoundedSourceLookupViewport`），展开/收起仅触发 1 次下方 WebView resize、绝不逐帧改平台视图尺寸，且稳态布局高度等于真实可见高度不裁底。提交哈希：`66fd9b169f`。
- **[x] ② 已加自动化测试** — `fushi/test/pages/popup_dictionary_source_line_test.dart`（`fypA6aWBRE: toggling source text resizes the definition WebView once with no per-frame intermediate heights and keeps steady-state height equal to the visible area`）：在 `384×853` 手机视口下点击 `popup_source_toggle` 展开/收起并逐帧泵 400ms（25 × 16ms），断言 `DictionaryPopupWebView` 布局高度全程最多变化 1 次、稳态与可见层等高且不拆建 WebView `State`。
- **备注**：本机当前无连接 Android 真机或模拟器，Android `:popup` TLHC 真机观感待在 Android 真机复测确认。
