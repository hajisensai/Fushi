## BUG-6483 · 两路 DASH 同时打开时进程中止（FFmpeg 每次解析清单都拆掉 libxml2 全局锁）
- **报告**：2026-12-25（应用内反馈 `pYz1IA9ysO`，Android 3.4.2 自动崩溃报告；`9ajsI8kFx0` 日志里 12-01 05:30 有同样的一次）
- **真实性**：✅ 真 bug。根因：FFmpeg n9.0.1 `libavformat/dashdec.c:1434`，`parse_manifest()` 每读完一份 MPD（直播刷新也算）都调 `xmlCleanupParser()`。它是进程级清理，会销毁 libxml2 的全局锁、字典和线程局部状态，只有进程里再没人用 libxml2 时才能调。Android / iOS 上播放器与 ffprobe 在同一进程共用这份 libavformat，两路 DASH 同时打开时，一路把锁拆了、另一路正在锁，bionic 以「pthread_mutex_lock called on a destroyed mutex」中止。
  - 本机实测（MSYS2 最小构建，`tool/ffmpeg-unified/dash_concurrent_open_smoke.sh`，8 线程各开 200 次同一份本地 MPD）：不打补丁 3 次全部段错误（exit 139）；打补丁后 1600 次全部成功、清理调用 0 次。说明不只 Android，同进程并发打开在哪个平台都会崩。
  - 同类实例：libbluray 1.5.0 `src/libbluray/bdnav/meta_parse.c:276`，`meta_parse()` 读完盘的元数据也调一次。Windows 上它与 libavformat 共用同一个 `fbdxml2-16.dll`（随包归档里导入这个函数的 DLL 正好是 `fbdormat-63.dll` 与 `fbdbluray-4.dll` 两个）；Android 上它静态链在 libmpv.so 里、用自己那份 libxml2，只有两张盘同时读元数据才会撞；Apple 用 `-Dlibxml2=disabled`，没有这条路径。FFmpeg 树里 `imfdec.c` / `imf_cpl.c` 也用 libxml2，但只 `xmlFreeDoc`，没有同类调用。
- **[ ] ① 未修复** — 配方已改，**随包产物还没重编**，用户手上仍是旧库：
  - FFmpeg 补丁 `tool/ffmpeg-unified/patches/ffmpeg/0005-*`，全平台从 `prepare_ffmpeg_src.sh` 取源码；它打完补丁后按整棵 `libav*` / `libsw*` 树查 `xmlCleanup*`，再冒出来就停。
  - libbluray 补丁 `tool/bluray/libbluray/patches/0001-*`：Windows 改为自编进统一前缀（`build_libbluray_msys2.sh`，本机实编通过、导出符号与随包那份一致），`package_libmpv.py` 按导入表拒绝任何调用进程级清理的 DLL；Android 经 `tool/bluray/platforms/build_android.sh` 与 `tool/bluray/forks/apply.sh android`。
  - 待做：重编并 vendor Android / iOS / macOS / Windows 的 FFmpeg、Windows 的 libbluray、Android 的 libmpv。步骤见 `docs/specs/2026-10-17-unified-ffmpeg.md`「补丁 0005 与 libbluray 补丁」，欠账在 `tool/ffmpeg-unified/vendored_patch_lag.json`，清空后才能勾这一项。
- **[x] ② 已加自动化测试** — `fushi/test/build/libxml2_process_teardown_guard_test.dart`（补丁、整树检查、冒烟、打包拒绝都在）；`fushi/test/build/vendored_patch_lag_guard_test.dart`（随包产物缺的补丁与登记严格一致）；`tool/bluray/test_probe_libmpv.py` 的 `test_libxml2_process_teardown_is_rejected_by_library_name`；原生并发回归 `tool/ffmpeg-unified/dash_concurrent_open_smoke.sh` 挂在 `ffmpeg-unified-mobile.yml` 的 Android 正式构建之前。
- **备注**：Linux 桌面用发行版的 libmpv / FFmpeg，不经本仓配方，补丁到不了；制卡在 Linux 上走独立 ffmpeg 进程，同进程只有播放器自己。上游 FFmpeg master 与 libbluray 1.5.0 至今仍有这两处调用。

- **复核（#5564，`2b7ee37dac36`）** 随包风险仍在。`1c8c24d9e5` 已改配方，`tool/ffmpeg-unified/vendored_patch_lag.json` 仍登记四个平台的 FFmpeg 和两个平台的 libbluray 缺补丁。Windows 上实查 `tool/vendored_binaries.json` 指定的 mpv 归档（SHA-256 前缀 `2407c208d6e00dbb`）。`fbdormat-63.dll` 与 `fbdbluray-4.dll` 均从 `fbdxml2-16.dll` 导入 `xmlCleanupParser`，两份文件与本次 Profile 构建产物分别逐字节一致。配方和差异登记的测试均通过，仍需重新打包核验。此次未重放崩溃。
