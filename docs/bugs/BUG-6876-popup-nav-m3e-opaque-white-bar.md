## BUG-6876 · Fushi 设计系统下快捷跳转按钮条铺整宽白底、两侧露出白色空白
- **报告**：2026-12-26（反馈 `fypA6aWBRE`：PC 与手机 Fushi 主题下快捷跳转按钮条是一个大长条，两边有白色空白；手机查词页抬离底边后白带悬空拦腰切断页面）
- **真实性**：✅ 真 bug。根因（基准 `origin/develop @ 82114bb99b`）：
  1. `fushi/assets/popup/popup.css:6153-6168, 6274-6276`：`.fushi-nav` 外层全宽容器与 `.fushi-nav.is-m3e` 展开态给整宽行铺了不透明 `background-color: var(--md-sys-color-surface, var(--background-color))`（而 `.is-apple` 与 `.is-m3e.is-folded` 均为透明外层 + `pointer-events: none` 只悬浮胶囊）。
  2. 查词页结果卡底色为 `surfaceContainerLow`（`fushi/lib/src/utils/components/fushi_material_components.dart:316`）、应用内弹窗为玻璃/淡染面且 WebView 挂 `html.fushi-glass-host` 透明底（`fushi/lib/src/utils/adaptive/popup_document_skin.dart:33`），外部查词 M3E 词典块 `.glossary-group` 也是圆角卡，整宽近纯白 `surface` 盖上去会在胶囊两侧拉出白色空白；手机查词页传 `bottomCoverInset` 抬高 `--fushi-nav-bottom` 后整条白带悬空切过正文。
- **[x] ① 已修复** — `develop` 已把底部整宽按钮条整条换成侧边小把手（提交 `657bfe115`）：`fushi/assets/popup/popup.css` 的 `.fushi-nav` 只定位，不铺底色、`pointer-events: none`，底色只画在 `.fushi-nav-pill::before` 上，墨水屏同样没有整宽底板。本条原先在旧的底部条上做的「透明外层 + 悬浮胶囊」（PR #5878）随旧结构一起作废，集成时样式取 `develop` 版本。
- **[x] ② 已加自动化测试** — `fushi/test/dictionary/popup_nav_buttons_harness.mjs` 的 `no-full-width-bar-*` 四个真 Chrome 场景（M3E / 墨水屏 × 整页 / 影子根，收起与展开各量一次）：外层透明无顶线，胶囊有底色且接点击，胶囊旁边和上边的点击落到正文；由 `fushi/test/dictionary/popup_nav_buttons_test.dart` 驱动。
- **备注**：Android 真机观感未复验。
