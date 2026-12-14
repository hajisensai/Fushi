## BUG-5703 · video-library-maintenance-ui-isolate
- **报告**：2026-12-01（架构重构 H5 复审，PR #4735；审计 video-library-projection 写「后台 isolate 跑维护」）
- **真实性**：✅ 真问题（与审计方案不符）。`packages/fushi_engine/lib/media/video/library/video_library_maintenance.dart` 的维护轮次（路径自愈的封面目录列举、逐行 `File.exists`、回填失败账本、抽帧子进程调度）跑在 UI isolate 的事件循环上，只靠全异步 IO 不阻塞；DB 读写经 drift 已在后台线程。
- **[ ] ① 未修复** — 根本方案：维护整体进后台 isolate（拿库连接的 isolate 句柄或经 `DatabaseConnection` 共享），UI isolate 只发「开工 / 全量重扫 / 停」三个命令；`VideoCoverMutationGate`、`VideoScrapeOperationGate` 是进程内（同 isolate）锁，要先改成跨 isolate 可用的门（或把封面写入的全部入口一起搬进同一 isolate）才能搬。依赖：封面写入门的跨 isolate 化，波及刮削、手选封面、清理三条写入路径。
- **[ ] ② 未加自动化测试** — 搬完后加「维护轮次不在 root isolate 上执行」的守卫。
- **备注**：H5 复审发现 3③。现状已消掉「页面在才补 / 每秒断点写入带出额外工作」两项（本 PR）。
