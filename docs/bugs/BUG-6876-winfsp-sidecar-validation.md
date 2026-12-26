## BUG-6876 · Windows 虚拟盘路径校验报 1005，刮削仍下载无法写入的图片
- **报告**：2026-12-26（用户反馈）
- **真实性**：✅ 真 bug。基线 `6da2a1be13` 的 `video_sidecar_writer.dart:284-335` 对来源根和父目录调用 `resolveSymbolicLinks()`。Windows 部分 rclone / WinFsp 卷上的目录存在，但无法取得 DOS 最终路径，报系统错误 1005，NFO 和图片都被拒写。`video_source_scrape_coordinator.dart:5491,5533` 先下载图片，直到写文件时才发现目录无效。
- **[x] ① 已修复** — `5cfeadaac6`。仅 Windows 遇到 1005 时，跟随重解析点打开两个目录，用 `GetFinalPathNameByHandleW(VOLUME_NAME_NT)` 比较含设备名的最终路径。无法确认边界就拒写。每次新下载前按实际图片目标预检目录，保留可写的同图其他目标，写入时重新校验目录与目标文件。预检错误随刮削报告返回，不撤销已入库的元数据。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/metadata/video_sidecar_writer_test.dart` 覆盖根或子目录报 1005、其他错误、句柄失败、预检后换成越界联接、目标链接及原件保护。`fushi/test/media/video/metadata/video_source_scrape_coordinator_test.dart` 覆盖来源离线不下载、关闭写图、季目录部分失效与恢复、下载期间目录离线、无目标图种和实际下载扩展名。
- **备注**：Windows 真实虚拟盘只读复现。另用临时本地 rclone / WinFsp 挂载（VFS full，默认回写延迟）完成刮削、写入和卸载后核对，确认 NFO、图片与原文件内容正确，无临时文件残留。
