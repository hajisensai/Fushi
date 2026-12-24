## BUG-6485 · box-select-loses-on-scroll
- **报告**：2026-12-25（用户：反馈 KWNTa51odc，拖框多选时滚一下滚轮，已选中的就掉了）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/media/selection/selection_gestures.dart:348`（修复前的 `_handleBoxStart` / `_handleBoxUpdate` / `_slotsIn`）：框的起点存的是视口坐标、命中只看此刻渲染树里的卡片，没有任何一处监听滚动。列表一滚，框不跟着内容走，下次鼠标移动按「基线 ∪ 框内」重算，滚出去的卡片就被退选。
- **[x] ① 已修复** — 框的几何改为内容坐标：起点钉在内容上，框选期间按内容坐标记下见过的每张卡，命中 = 记下的矩形与框求交；滚动后等这一帧排好版，用鼠标当前位置重算（不必等鼠标再动）。同时接上靠边自动滚动（`DragAutoScrollRegion`），长按扫选滚动后也按指针下的卡刷新区间。书架 / 漫画书架 / 视频库共用 `SelectionDragArea`，一起生效。
- **[x] ② 已加自动化测试** — `fushi/test/media/selection_gestures_test.dart`「边拖边滚（KWNTa51odc）」组：滚过几屏后已框的不掉、新滚进来的框住、滚回去退选；滚动与鼠标移动同帧不错位；框选 / 长按扫选拖到底边自动滚动。
- **备注**：框选期间横滑行自己横着滚走的卡会退选（它相对框确实移走了）。
