## BUG-5678 · fushi_web_browser_page.dart 3000 行外壳未拆分，actionsChanged / 地址栏焦点仍整壳重建
- **报告**：2026-12-01（架构重构 M3 内部发现，非用户报告）
- **真实性**：✅ 真 · 结构问题：`fushi/lib/src/pages/implementations/fushi_web_browser_page.dart` ~3078 行，外壳 State 订阅各 feature 的 `actionsChanged`（~:1028 `addListener(_rebuild)`）后整壳 setState，顶栏 / 标签条 / 侧栏 / 状态栏一起重建。另一个整壳重建源是地址栏焦点：`_addressFocus.addListener(_rebuild)`（~:1044），焦点变化只影响地址栏本身与工具栏收起判据，却让整壳 setState。M3 web-browser-shell-rebuild 已把最频繁的三个源（加载进度、查词面板开合、书签星标）收成局部 ValueListenable，`actionsChanged` 影响工具栏 / 状态栏 / 侧栏布局、地址栏焦点影响地址栏与收起逻辑，都要按区域拆出子 widget 才能缩小重建范围，本批未做（复审 PR #4724 点名补登地址栏焦点）。
- **[ ] ① 未修复** — 方案：把外壳拆成 toolbar / tab strip / side panel / status bar 子 widget，各自只订阅自己用到的 feature 动作；地址栏焦点由地址栏子树与收起逻辑各自订阅 `_addressFocus`，外壳不再 `addListener(_rebuild)`。
- **[ ] ② 未加自动化测试** — 计划：widget 测试：某 feature 的 actionsChanged 只重建工具栏子树、地址栏聚焦 / 失焦只重建地址栏子树（build 计数）。
- **备注**：
