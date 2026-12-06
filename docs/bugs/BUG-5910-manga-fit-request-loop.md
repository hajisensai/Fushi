## BUG-5910 · 漫画阅读器在 0×0 视口解析文档，所有页原图 + 降采样图一齐请求，黑屏并撑爆 Java 堆
- **报告**：2026-12-06（用户：Android 旗舰机上 3.4.2-debug 打开互联漫画黑屏很久；再开 TTS 后 `OutOfMemoryError`，
  1.1～1.2 MB 的分配死在 `StandardMessageCodec.readBytes` ← `MethodChannel$IncomingResultHandler.reply`，Java 堆满 256 MB；
  关掉「画质增强」后好转）
- **真实性**：✅ 真 bug，间歇性（时序竞争）。阅读器 WebView 在 `onWebViewCreated` 里 `loadData`，偶尔在 Flutter 给它尺寸
  **之前**就解析完文档，此时 `innerWidth = 0`：
  - `fushi/lib/src/media/manga/manga_overlay_html.dart:1576`（旧）`_layoutSourceBox` 以 `window.innerWidth` 算适配宽，得 ≤ 0，
    `__fitScale` ≤ 0，`_fitWidthFor` 返回 0；
  - 同文件 `:1509-1520`（旧）`_refitPage` 在宽度为 0 时退回原图 URL，`:1685` 初次布局对每一页都走这条；
  - 跨页容器是 `flex:0 0 100vw`，0 宽时所有页叠在同一处，`loading="lazy"` 认为全部可见 → 全书原图（实测 182 张）一起请求；
  - `:762`（旧）在线流式页（`data-fit-pending`）的原图直接写进 HTML 的 `src`，0×0 时同样全量加载；
  - 真实尺寸到来后 resize → `_scheduleRefit` 再给每页请求一份降采样图（又 182 张）。
  每个回复的 `byte[]` 被 `shouldInterceptRequest` 包成 `ByteArrayInputStream` 留在 Java 堆里直到 Chromium 读完，在途回复一多就 OOM；
  当前页排在队尾，于是长时间黑屏。开「画质增强」时转码更慢、更大，更容易撞上。
  复现：真机抓包（新 WebView 打开瞬间 `/json/list` 轮询录制）+ 无头 Edge 把阅读器文档放进 0×0 iframe、8 s 后改成手机尺寸——
  旧文档 182 原图 + 182 降采样，修复后 0 原图、5 张降采样（尺寸到达后 0.02 s 发出第一张）。
- **[x] ① 已修复** — 视口未就绪（`innerWidth`/`innerHeight` 任一为 0）时阅读器脚本不布局、不挂任何页图：新增 `_viewportReady()`，
  `_layoutSourceBox` / `_refitPage` 都先过这道门；初次布局改为 `_layoutPagesWhenReady()`，0×0 时延后到第一次真实 resize 再做；
  页图在 HTML 里一律只写 `data-src`、从不写 `src`（流式页也一样），由脚本在有尺寸后决定挂原图还是降采样图；
  `_fitWidthFor` 算不出正宽度时不再退回原图，而是等下一次布局。
  同族（转屏 / 改窗口大小）：浏览器对显示过的页图不再懒加载，改 `src` 立刻去取，旧实现转屏时给每张读过的页各发一张
  新档图（读 40 跨页后转屏 48 张）。现在预热窗口（分页 ±2 跨页、长条视口上下各一屏，`_pageInWarmWindow`）外已有
  画面的页不换档，记成过期（`__fitStale` / `_staleFitPages`），翻页落位或长条滚动停下时回到窗口再换（同场景转屏 5 张，
  翻回去的页按新尺寸重取）。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/manga_page_fit_test.dart`：
  「a document parsed at 0×0 requests nothing until the real size」（enhanced 开 / 关两组）与
  「the zero-viewport gate also covers the no-downscale document」：0×0 下不挂任何页图、计时器不换图；resize 到真实尺寸后每页只请求一次
  降采样图；再 0×0 → 原尺寸不重复请求。旧脚本在「0×0 下不挂任何页图」处红，新脚本绿。另改了 pending 页 / 未知比例页 / 无尺寸页断言，
  `manga_overlay_html_test.dart` 断言 HTML 里没有 `<img src=`。
  转屏同族：「a rotation re-requests only pages near the view」（分页 / 长条两组）与
  「long-strip scrolling refits pages left stale by a rotation」，旧脚本上红。
- **备注**：修复后在真机（develop + 本修复的调试包）上开阅读器 9 次 + 切换画质增强：0 张原图，每次 6～10 张降采样图，Java 堆 ≤ 32 MB，
  无崩溃；剩下的几秒黑屏是调试包 JIT 生成 0.5 MB 文档本身慢（release 约 1 s）。
  同提交系列另加了崩溃报告内存采样里的 Java 堆指标（`java_heap_probe.dart`），以后此类 OOM 能在报告里直接看到 Java 堆。
  转屏同族的修复只在无头 Edge（Chromium，读 40 跨页后转屏、再翻回 10 跨页）上验过，没有上真机。
