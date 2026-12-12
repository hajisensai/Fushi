## BUG-5939 · Windows 分数 DPI 下 WebView 纹理原点落在半像素，弹窗偶发发糊错位
- **报告**：2026-11-28（外部 PR #4634，作者 zymy8848：Windows 150% DPI 下播放视频查词时 WebView 词典弹窗偶发
  文字发糊、边缘锯齿、笔画周期性错位，外层 Flutter UI 清晰；集成时补登记）
- **真实性**：✅ 真 bug（作者在 RTX 4060 与 D3D11 WARP 上用应用同版 ANGLE 逐像素复现，集成方未复测 GPU 侧）。
  `packages/flutter_inappwebview_windows/lib/src/in_app_webview/custom_platform_view.dart` 的 `Texture` 走
  `FilterQuality.none`（`GL_NEAREST`）；分数 DPI 下外层 1 logical px 边框或小数定位把纹理绘制原点推到 `k + 0.5`
  物理像素（复现案例 `(33.5, 80.5)`），热槽按 BUG-3913 扩容到非 2 的幂容量（1280×1024 等）后，像素中心处的
  float32 纹理坐标舍入在四边形对角线两侧分化，一侧三角形周期性复制 / 跳像素。只在原点恰好落在
  `[k + 0.498, k + 0.501]` 且纹理已扩容时触发，所以偶发。
- **[x] ① 已修复** — `custom_platform_view.dart:179` `_snapAxisToPhysicalPixel` / `:208` `physicalPixelSnapOffset`：
  正向轴对齐 2D 变换（含祖先等比 / 非等比缩放）下按 top-left 填充规则 `ceil(originPhys - 0.5 - 1e-6)` 把纹理绘制原点
  对齐到整数物理像素，旋转 / 错切 / 透视 / 退化变换返回 `Offset.zero`；`_RenderPhysicalPixelSnap` 只挪绘制偏移、
  不动命中测试；`:978` `_syncTexturePixelSnap()` 在 `_reportWidgetPositionIfChanged` 的提前返回之前调用，祖先只平移
  未重绘时也重对齐。改在所有 WebView 共用的唯一纹理绘制点，`FilterQuality` 与 BUG-3913 容量策略不变。
- **[x] ② 已加自动化测试** — `packages/flutter_inappwebview_windows/test/physical_pixel_snap_test.dart`（半像素各 DPI、
  浮点微扰、祖先缩放、非轴对齐变换、渲染层树与祖先平移后重对齐）；源码守卫
  `fushi/test/build/webview_texture_capacity_guard_test.dart`。
- **备注**：PR #4634 合入时由 merge-ready 集成分支补登记本文件（PR 本身没带 docs/bugs 条目）。
