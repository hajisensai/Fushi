## BUG-6468 · 下载管线测试在忙机器上超时
- **报告**：2026-12-25（审查 PR #5796 时提出）
- **真实性**：✅ 真 bug。两处测试写法把机器速度当成了断言。①走到入库的用例没注入抽封面的函数，默认实现会真起一个 ffmpeg 进程（`organized_video_import.part.dart:617`），机器一忙就卡在进程启动上，「全局「不限」时按作品的语言…」因此撞过 30 秒超时。②「a host that cannot answer keeps the job waiting…」用真实的 10 毫秒轮询等 12 次观察，自带 10 秒上限。行号按 b974bc9ddc8。
- **[x] ① 已修复** — ①测试环境默认注入不起进程的封面函数。②改用用例拨动的时钟，每拨过一个轮询间隔观察一次，去掉自带时限。时限没有加长。
- **[x] ② 已加自动化测试** — 就是 `fushi/test/media/video/download/video_download_pipeline_service_test.dart` 里的这些用例本身。
- **备注**：只影响测试，产品行为没变。
