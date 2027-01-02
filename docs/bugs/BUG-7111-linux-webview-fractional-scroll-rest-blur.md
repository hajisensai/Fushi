## BUG-7111 · Linux：小说滚动停在某些位置时整页文字发虚
- **报告**：2026-12-18（应用内反馈 vq4DgbYF_a，Linux Flatpak、100% 缩放、竖排滚动模式，带录屏；接单 issue #6351）
- **真实性**：✅ 真 bug，只在 Linux。用真实阅读器页面（连续 / 分页 / VN × 横竖排）在 WebKitGTK 2.52.6 上复现。
  - 录屏里发虚的静止画面正好是清晰画面沿滚动方向平移半个像素的线性插值（偏移 79.5px，插值系数 0.500，残差 < 1 灰阶）。
  - 鼠标一格的滚动量在这台机器上是 79.5px。`fushi/assets/reader_engine/mode_continuous.js` `tryScrollAlongAxis` 用 `window.scrollBy` 滚这一格；WebKit 把整数位置（79）给页面，把带小数的原始增量交给合成层。WPE / GTK 2.52 起（上游 309315@main、bug 309252，`ScrollingTreeScrollingNodeDelegateCoordinated::adjustedScrollPosition`）合成层不再取整，已画好的图块就停在 79.5 上被插值。再滚一格到 159 又清晰，所以表现为「看位置」。
  - 页面读到的一直是整数，所以在阅读器里按 `scrollTop × devicePixelRatio` 判断要不要对齐（外部 PR #6393）永远不会触发。Chromium 与 Apple 的 WebKit 自己取整，不受影响。
- **[x] ① 已修复** — `packages/flutter_inappwebview_linux/linux/plugin_scripts_js/scroll_rest_alignment_js.h`：滚动结束（`scrollend`）时把页面的整数位置重新交给合成层，滚动途中的小数不动。在 Linux 网页视图的边界上做一次，阅读器、查词弹窗、漫画、歌词、浏览页的文档、内嵌页和内部滚动容器都覆盖；独立的悬浮查词卡片进程（`fushi/linux/lookup_card`，WebKitGTK）注入同一份。影响范围与清理条件写在文件头。
- **[x] ② 已有自动化测试** — `fushi/test/build/linux_webview_scroll_rest_alignment_test.dart`（node 里跑真脚本 + 注入点守卫，去掉修复即红）；真引擎像素对照 `tool/reader_pitch_headless/webkitgtk_scroll_rest_probe.py`（不带脚本清晰度损失约 26%，带脚本 0）。
- **备注**：三种模式用真阅读器页面前后对照过：连续模式横竖排由糊变清，分页与 VN 逐像素不变。没有在 Flatpak 包（WPE 2.52.5，同一份合成代码）的真机 app 里复测。影子树里的滚动容器不覆盖（`scrollend` 传不出来）。
