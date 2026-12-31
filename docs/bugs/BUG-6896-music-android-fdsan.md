## BUG-6896 · Android 互联音乐切换整首时出现 fdsan 原生崩溃
- **报告**：2026-12-30（用户反馈互联音频前进、后退一整首疑似闪退）
- **真实性**：✅ 真机确有原生崩溃。系统崩溃记录 12-28 20:00、20:02、20:03 和 12-29 23:37 均为 SIGABRT，fdsan 报文件描述符仍由 unique_fd 持有。最近一次版本 3.4.2-debug.40343，卡顿日志先后出现 MusicServerAlbumPage 和 MusicLyricsPage。没有按键时序，尚不能证明每次都是切歌触发。
- **[ ] ① 未修复** — 末次 SYSTEM_TOMBSTONE 中 Binder 的 IPCThreadState::executeCommand 取得 sync_file 时触发，另一个 DartWorker 在 android_getaddrinfo_proxy 的 fdopen 取得 socket 时也报同一所有者。此前另有 Vulkan 和 fopen64 栈。检测点不等于第一次错误关闭的位置，尚未定位原生根因。Dart 取流异常另见 BUG-6894，不能据此关闭本条。
- **[ ] ② 未加自动化测试** — 在独立可调试 Android 安装上用测试音频对比互联与本地，覆盖预排中连续下一首、上一首、返回曲首及退出，跟踪描述符创建、转移和关闭的首个异常调用栈，核对进程存活、曲目和声音。不得关掉 fdsan。
- **备注**：真机现有包不可调试，未覆盖安装。仅保留脱敏栈摘要。
