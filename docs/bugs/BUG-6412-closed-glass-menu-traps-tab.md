## BUG-6412 · 合着的锚点菜单把 Tab 键盘焦点困住，走不到主导航
- **报告**：2026-12-24（PR #5622 托管 CI：Windows / macOS 的 `app_smoke_test.dart:99`「First nav tab must be reachable by focus」）
- **真实性**：✅ 真 bug（产品，不是测试）。`fushi/lib/src/utils/components/glass/fushi_glass_menu.dart` 的 `FushiGlassMenuState` 把菜单包在自己的 `FocusScope` 里；锚点菜单（`FushiGlassMenuAnchor`，Fushi 与 Apple 外观的 `FushiMenuAnchor` 都走它）合着时也一直挂在按钮上。空的焦点作用域自己可聚焦、可遍历，Tab 走到它就停在作用域节点上，里面又没有下一项，之后每次 Tab 都原地不动。开了「键盘 / 手柄焦点导航」的用户，在任何带这种菜单按钮的页面按 Tab 走过那枚按钮就卡死，后面的控件和主导航都到不了。冒烟日志末尾 `primaryFocus=FushiGlassMenu scope=FushiGlassMenu` 就是这个状态。#5496 引入。
- **[x] ① 已修复** — 作用域只在菜单开着时可聚焦（`open()` 打开、`_closed()` 关掉后再把焦点还给触发按钮）；节点改用 `FocusScope.withExternalFocusNode`，由状态自己管属性。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/glass/fushi_glass_overlays_test.dart`「closed menu does not trap Tab」（Apple / Fushi 两种外观，含开合一次之后）；真 app 由 `fushi/integration_test/app_smoke_test.dart` 覆盖。
- **备注**：同一条冒烟还红在漏订审计：首页读了「本版新内容」的三个偏好却没写进 `_homeDashboardScope`。控制器自己写入时会通知、整表替换时页面恒重建，所以用户没有看到旧值；现把它的状态写进声明，`home_dashboard_page_test.dart` 补了带控制器的用例（此前测试里没有这个控制器，审计走不到）。
