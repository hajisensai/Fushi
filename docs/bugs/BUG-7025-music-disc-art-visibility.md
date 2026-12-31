## BUG-7025 · 互联盘面图：没解锁的设备能取到上锁专辑的扫描图
- **报告**：2026-12-31（推送后的自动安全审查指出，核对代码后确认）
- **真实性**：✅ 真 bug。盘面图会在同名、同一父目录下的几个版本之间借用（`music_disc_art_scan.dart` `shareMusicDiscArtAcrossVersions`），「哪张专辑用哪张图」取决于请求方看得见哪些专辑；`music_host_disc_art.dart` 却把这份归属记在 `_images` 里，由读票视图（`engine_music_library_host.dart` `readView`）和公开视图共用，`discArt` 只查专辑本身是否公开就按它取图。于是有设备解锁列过一次之后，没解锁的设备取公开那版的图，拿到的是上锁那版目录里的扫描图；专辑先列过再上锁也一样。只涉及盘面图，曲目与封面不走这里
- **[x] ① 已修复** — 不再记归属：每次都按请求方当下看得见的专辑现认，只看同名的几版；只有「这个文件是不是盘面」的结论仍共用
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/sync/music_library_host_module_test.dart` 读票会话与「光盘与盘面图」两条
- **备注**：由 #6183 带入，未随任何正式版发布
