## BUG-6960 · 手机端条漫滚动不如原生列表顺滑
- **报告**：2026-12-28（用户：手机上看已下载的条漫，滚动不如 Chimahon 顺滑）
- **真实性**：✅ 真 bug。BUG-1701 为了不让捏合与滚动互抢，把 `touch-action:none` 加到条漫文档上，单指滚动从此由页内 JS 在主线程 `scrollBy` 模拟（`fushi/lib/src/media/manga/manga_overlay_html.dart` 的 `_panBy` / `_startFlick`），当时就注明惯性手感没有真机复测。后果：
  1. 滚动不经合成线程，页面主线程一忙就掉帧；快甩的滑行距离也比 Android 标准曲线短得多（按公式 8000 px/s 约 2700 对 7200 px）。
  2. `scrollBy` 的落点取整，每帧零点几像素的步子被丢掉或放大：慢拖不跟手，自动滚动实测 58.6 px/s（设置 40）。触控板那条路（BUG-5555）自己累计了余量，触摸拖动 / 惯性 / 自动滚动没有。
  3. 滚动收起界面每滚 13 px 就向 Dart 报一次，栏早已收起也照报，每次都占 Android 主线程并回一次 `evaluateJavascript`。
  4. 固定工具栏随滚动显隐会改 WebView 高度，条漫按节流上报的旧位置重投影，滚动途中画面往回跳。
- **[x] ① 已修复** — `b7b9ce62d1`：条漫未放大时单指滚动归浏览器（`touch-action:pan-x pan-y`），放大后切回 JS；第二指的 touchstart 被 `preventDefault`，捏合仍独占，滚动途中落下第二指也能转捏合；JS 自己滚的四条路统一走 `_scrollByExact` 带余量；收起界面同一段滚动同方向只报一次；只有高度变化的 resize 不重投影；点一下刹住滑行不再当单击。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/manga_webtoon_native_scroll_test.dart`：经 DevTools 协议向真 Chromium 注入真触摸，8 例；旧代码上红 5 例。
- **备注**：Android 真机（120 Hz，release 构建）同一组脚本手势录屏逐帧量位移：匀速移动中画面原地不动的帧，快甩 20.8% → 0%，慢拖 16.9% → 0～0.2%（同一部条漫、同一话；旧版是已安装的发布包，新版是本分支加 #5974 的旁装包，两边都关着 HCPP，各录两次）。捏合未在真机验。iOS（WKWebView）未测。
