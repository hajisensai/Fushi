## BUG-6010 · 右键菜单统一守卫的两处漏报口 + 一处同类锚点仍在调用点换算
- **报告**：2026-12-09（来源：PR #5064 审查，非阻塞改进；反馈 FE1HAf43Nb / LfgX1EKRTa 同类）
- **真实性**：✅ 守卫漏报口是静态可证的（下列写法今天在 lib/ 里没有实例，守卫过但会放过将来的回归）：
  - **规则 3 的合规判据过宽**：`fushi/test/widgets/glass/context_menu_unified_guard_test.dart` 里 `menuBased = reached.any(...)`——右键入口可达集里**任何地方**出现一次 `activeContextMenuAnchor` 或 `_menuPresenters` 调用，整个入口就被放行，哪怕另一条无条件分支直接 `showAppDialog` / `adaptiveModalSheet`。加上 `_reachable` 按「标识符同名」把同单元所有同名声明都拉进可达集（不看接收者、不看是否真被调用），可达集偏大，进一步放大误放行。
  - **规则 1 只认 `RelativeRect` 构造**：调用点若自取 `Overlay.of(context)` / `Navigator.of(context).overlay` 先 `globalToLocal` / `localToGlobal(ancestor: overlay)`，再把结果当窗口坐标交给 `fushiMenuPointerPosition` / `fushiMenuGlobalRectPosition` / `showFushiContextMenu(globalPosition:)`，缩放 ≠ 1 时就是二次换算、菜单偏出去；守卫看不到。
  - **同类锚点仍在调用点换算**：`fushi/lib/src/pages/implementations/media_item_dialog_page.dart:557-563` 的 `showMediaItemActions` 右键分支自取根 Navigator 的 Overlay `globalToLocal` 后交给 `_MediaItemContextMenuRoute(anchor:)`。今天推进的是同一个 Navigator、坐标系一致，所以不偏；但它是「锚点在路由外换算」这一类的最后一个大入口，没收进「路由在自己所在 Overlay 换算」的单一实现。
  - 顺带：`fushi/lib/src/pages/implementations/video_fushi_page.dart:14905-14918` 的文档注释仍描述旧的 `localToGlobal(..., ancestor: overlay)` 手算法，与 14945 行起的实际实现（`showFushiContextMenu` 只给窗口坐标）矛盾。
- **[ ] ① 未修复** — 根本方向：规则 3 改为「每条到达模态出口的路径上必须有 `activeContextMenuAnchor` 分流或先经菜单出口」（至少要求模态调用位于读锚点的条件分支的 else 侧），`_reachable` 只沿真实调用 / 函数引用走；规则 1 增加「同一函数里出现 Overlay 渲染盒换算且结果流入 `globalPosition:` / `fushiMenu*Position(`」的检测；`_MediaItemContextMenuRoute` 改为收窗口坐标、在路由 `buildPage` 里用自己的 Overlay 换算（与 `_FushiMenuRoute` 同口径）；更新 video_fushi_page 的过期注释。
- **[ ] ② 未加自动化测试** — 守卫自检补三条反例：入口里无条件 `showAppDialog` + 另一分支 `showFushiContextMenu`（应红）；`Overlay.of(c).context.findRenderObject()` 的 `globalToLocal` 结果传进 `showFushiContextMenu(globalPosition:)`（应红）；`showMediaItemActions` 在整体缩放 1.5 下右键锚点贴指针（组件测试）。
- **备注**：与 BUG-5998（跨文件 `onSecondaryTap:` 回调守卫追不到）同属一个守卫的覆盖面问题，可一并做成按解析后 AST / 符号索引追踪。
