## BUG-6944 · Linux 打开过书之后系统不再自动锁屏，直到退出 Fushi
- **报告**：2026-12-30（应用内反馈 Lwa2oe4PyN；附 D-Bus 记录：两次 Inhibit、一次 UnInhibit）
- **真实性**：✅ 真 bug。开书时常亮申请两次：`fushi/lib/src/models/app_model.dart:6306`（openMedia）与 `fushi/lib/src/pages/implementations/reader_fushi_page.dart:3240`（reader open）。`wakelock_plus` 1.1.6 的 `wakelock_plus_linux_plugin.dart` 每次启用都覆盖唯一的 `_cookie`，关书只放得掉最后一个。漫画只走 openMedia，所以没有这个问题。结构上的原因是平台状态有多个写者：`screen_wakelock.dart:13` 与 `third_party/media_kit_video/lib/src/utils/wakelock.dart:38` 各自直接开关，互不知情；两个视频同时播放同样会泄漏。
- **[x] ① 已修复** — `Wakelock`（media_kit_video 分支内，应用与播放器共用）成为平台状态的唯一主人：每个需要常亮的一方是一个持有者，只在合并结果变化时、一次一个地调平台；调用失败时若等待期间又有变化就马上再试，撤销失败的下次启用之前先再撤一次，不让插件里的旧凭据被覆盖。媒体页的常亮归打开它的路由（`MediaSessionWakelock.holdUntilClosed`），返回、替换、移除都会释放；删掉阅读器和 closeMedia 里的开关。
- **[x] ② 已加自动化测试** — `fushi/test/utils/screen_wakelock_test.dart` 用真的 Linux 插件接记账的 ScreenSaver，覆盖重复申请、在途时反悔、服务缺失、失败期间又有变化、撤销失败后再启用、换卷、路由移除；`screen_wakelock_guard_test.dart` 不许出现第二处直接调用。
- **备注**：一并消除的同类问题：没打开任何书时在设置里打开「保持屏幕常亮」会让常亮一直留着；导入其他阅读器数据结束、暂停视频时会关掉别处还需要的常亮；换卷时旧书收尾会关掉新书的常亮。
