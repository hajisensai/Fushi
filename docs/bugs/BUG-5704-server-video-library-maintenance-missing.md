## BUG-5704 · server-video-library-maintenance-missing
- **报告**：2026-12-01（架构重构 H5 复审，PR #4735）
- **真实性**：✅ 真问题（能力缺口）。fushi_server 用书库行读缓存出互联 host 清单（`packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart`），但从不 `VideoLibraryMaintenance.start()`：无头宿主自己扫描入库的本地视频没有缺封面抽帧回填、没有封面路径自愈、没有内容指纹补算，只能靠 app 端连上后各自处理。
- **[ ] ① 未修复** — 根本方案：`packages/fushi_server/lib/src/server_runtime.dart` 的 serve 宿主开库后 start 维护、`dispose` 关库前 release；前提是服务端宿主装好抽帧依赖（ffmpeg 定位走引擎 host binding）并确认 `VideoStorage.coversDir` 在服务端数据根下解析。属于 `docs/agent/server-parity-gaps.md` 一类的宿主钩子缺口。
- **[ ] ② 未加自动化测试** — 落地时在 fushi_server 测试里验「serve 开库后新入库的本地视频得到封面」。
- **备注**：H5 复审发现 3④。本 PR 已在服务端关库前 release 读缓存，并把维护文件头改成与现状一致。
