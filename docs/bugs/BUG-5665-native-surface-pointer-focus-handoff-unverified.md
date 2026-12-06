## BUG-5665 · 原生表面指针手势后的焦点交还仍靠页面逐个 cause 触发，宿主层统一交还未经 Windows 真机核实
- **报告**：2026-12-01（架构审计 ui-design-system / native-surface-focus-reclaim-per-page 修正方案的遗留项）
- **真实性**：✅ 真缺口（结构性，不是单点崩溃）。OS 焦点从 FlutterView 转到原生 surface 是平台视图层
  的事件，但「何时回收」仍由页面在 `FocusReclaimCause.gesture` / `popupRendered` /
  `surfaceRemounted` 这几个时刻各自调 `PageFocusOwnership.reclaim`
  （`fushi/lib/src/focus/page_focus_ownership.dart`）。审计的修正方案要求先在 Windows 真机核实：
  composition 模式下 WebView2 拿到焦点后，fork 的 `flutter_inappwebview_windows`
  （`packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview.cpp`）能否在
  pointer-up 后按「命中的是否可编辑 DOM 元素」决定交不交还焦点——可编辑元素（浏览器页、texthooker、
  登录页）必须留住 OS 焦点，否则网页输入框打不了字。2026-10-23 的实测
  （`fushi/integration_test/srs_review_os_focus_itest.dart`）只覆盖了 SRS 卡面：composition 宿主下
  点进卡面后 OS 焦点仍在 FLUTTERVIEW。
- **[ ] ① 未修复** — 本轮（arch/focus-motion）已做不依赖真机的部分：OS 视图焦点恢复收进
  `fushi/lib/src/focus/native_surface_focus_arbiter.dart` 单一实现，`PageFocusOwnership.reclaim`
  判据放行后两层一起恢复（原 `srs_review_page.dart` 的单点实现收编）；守卫
  `fushi/test/focus/native_surface_focus_guard_test.dart` 要求每个原生表面宿主都归类。剩下的
  「宿主层在 pointer-up 统一交还、页面不再按 gesture / popupRendered 手动触发」要等真机核实 fork
  行为后再做（用户 2026-12 取消了本轮真机验证）。
- **[ ] ② 未加自动化测试** — 需要 Windows 真机集成测试（读 `GetGUIThreadInfo.hwndFocus`），参照
  `srs_review_os_focus_itest.dart` 扩到阅读器 / 视频 / 网页视频页与 windowed-hosting 模式。
- **备注**：做的时候 `FocusReclaimCause.gesture` / `popupRendered` 两个 cause 及其页面回收点应随之
  删除，只留页面语义判据（canOwn）。
