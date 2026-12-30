## BUG-6906 · 安卓浅色主题下黑底页面的状态栏图标看不清
- **报告**：2026-12-22（应用内反馈 `FNRzkvAuuD`：安卓浅色主题竖屏看视频，状态栏黑底上的图标看不清，音乐页也有）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/video_fushi_page.dart:13718`（修复前）一次性调 `SystemChrome.setSystemUIOverlayStyle(light)`，而 `fushi/lib/app_main.dart` 根部的 `AnnotatedRegion` 按 app 主题逐帧下发，下一帧就盖回深色图标。页面没有途径声明「我顶上是什么颜色」。
- **[x] ① 已修复** — 页面本就经 `FushiTitleBarColorScope` 声明页顶颜色（桌面自绘顶栏用），移动端状态栏图标改由同一份声明派生（`FushiStatusBarColorScope`，在状态栏那一条上标注匹配的深浅，导航栏仍跟主题）。视频页删掉一次性调用；已声明的音乐歌词页、小说、漫画、有声书歌词、串流页一并生效；没声明的深底页（全景两页、截屏取词）直接用 `FushiStatusBarColorScope`，不改桌面标题栏；音乐纯画面 MV 态按黑底声明。
- **[x] ② 已加自动化测试** — `fushi/test/utils/status_bar_page_color_test.dart`（真实帧上断言系统收到的样式：黑底页 / 退出还原 / 颜色随状态变且不重挂；源码守卫禁止页面自己调 `setSystemUIOverlayStyle`）。
- **备注**：待安卓真机浅色主题复测竖屏视频与音乐歌词页。
