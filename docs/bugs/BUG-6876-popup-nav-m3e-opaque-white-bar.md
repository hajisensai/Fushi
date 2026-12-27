## BUG-6876 · Fushi 设计系统下快捷跳转按钮条铺整宽白底、两侧露出白色空白
- **报告**：2026-12-26（反馈 `fypA6aWBRE`：PC 与手机 Fushi 主题下快捷跳转按钮条是一个大长条，两边有白色空白；手机查词页抬离底边后白带悬空拦腰切断页面）
- **真实性**：✅ 真 bug。根因（基准 `origin/develop @ 82114bb99b`）：
  1. `fushi/assets/popup/popup.css:6153-6168, 6274-6276`：`.fushi-nav` 外层全宽容器与 `.fushi-nav.is-m3e` 展开态给整宽行铺了不透明 `background-color: var(--md-sys-color-surface, var(--background-color))`（而 `.is-apple` 与 `.is-m3e.is-folded` 均为透明外层 + `pointer-events: none` 只悬浮胶囊）。
  2. 查词页结果卡底色为 `surfaceContainerLow`（`fushi/lib/src/utils/components/fushi_material_components.dart:316`）、应用内弹窗为玻璃/淡染面且 WebView 挂 `html.fushi-glass-host` 透明底（`fushi/lib/src/utils/adaptive/popup_document_skin.dart:33`），外部查词 M3E 词典块 `.glossary-group` 也是圆角卡，整宽近纯白 `surface` 盖上去会在胶囊两侧拉出白色空白；手机查词页传 `bottomCoverInset` 抬高 `--fushi-nav-bottom` 后整条白带悬空切过正文。
- **[x] ① 已修复** — 修改 `fushi/assets/popup/popup.css`：`.fushi-nav` 与 `.fushi-nav.is-m3e` 外层改为 `background-color: transparent; pointer-events: none;`（对齐 M3E Floating Toolbar 与 `.is-apple`），`.fushi-nav-pill` 设为 `pointer-events: auto`，`.fushi-nav.is-m3e .fushi-nav-pill` 增加 `box-shadow: var(--md-sys-elevation-level3)` 与滚过的正文清晰分层；`.fushi-nav.is-eink` 维持不透明实底加顶线与 `pointer-events: auto`（折叠态仍透明穿透）、无阴影；保留 `.fushi-nav-spacer` 确保滚到底部时末行不被胶囊压住。同步更新扩展两份镜像 `vendor/popup.css` 与生成的两份 `vendor/content.css`。提交哈希：`66fd9b169f`。
  - 与侧边跳转把手（`657bfe1156`，按钮排从底部整行改成侧边把手 / 细竖条）合并后：整宽的底条已不存在，外层在三套外观、折叠与展开下都不铺底、不画线、`pointer-events: none`；看得见的面在 `.fushi-nav-pill::before` 上，M3E 的 `--md-sys-elevation-level3` 投影也落在这里，墨水屏由整行实底加顶线改为胶囊自己的实底加一圈 1px 实线、无投影；`.fushi-nav-spacer` 只在宿主有悬浮底栏时垫高。
- **[x] ② 已加自动化测试** —
  - `fushi/test/dictionary/popup_nav_buttons_harness.mjs`（真 Chrome 行为 + `elementFromPoint` 穿透验证：`m3e-floating-pill-*`、`apple-floating-pill-*`、`eink-solid-pill-*`，各跑 app 文档与扩展 shadow 两种宿主、折叠与展开两种形态，由 `fushi/test/dictionary/popup_nav_buttons_test.dart` 驱动）；
  - `fushi/test/pages/popup_css_style_guards_merged_test.dart`（`popup_nav_floating_pill` 组静态 CSS 守卫）。
- **备注**：已通过无头 Chrome（`popup_nav_buttons_harness.mjs` `FUSHI_NAV_SHOTS`）渲染截屏肉眼核验 M3E 桌面/触屏/扩展 shadow/墨水屏外观，无整宽白带且胶囊带阴影浮于正文之上；真机手机查词页与 PC 查词页待用户 / 真机复测确认。
