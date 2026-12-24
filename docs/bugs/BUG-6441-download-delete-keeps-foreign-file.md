## BUG-6441 · 删除撞名失败的下载任务会删掉库里原有的视频
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5718）
- **真实性**：✅ 真 bug。整理阶段先把目标位置写进文件行的 `finalAbsolutePath`（`library_video_stages.part.dart` `_persistOrganizationIntent`），之后才查重、挪动；目标已存在而失败时，行上记的就是库里原有的文件。删任务连文件时（`deletePersistedVideoDownloadJob`）按这一列删文件和条目，整季包一集撞名会带走所有已有的集。原有文件大小恰好相同时，重试还会把它认成自己落位的（`_organizedFilesExist` 只看存在与大小）。
- **[x] ① 已修复** — `finalAbsolutePath` 只在种子挪进来源之后写（`_recordPlacedFiles`），意图只留 `targetRelativePath`；崩溃重放改由后端证明（种子内文件名已是目标名、保存位置就是来源根）。删除只认本任务落位的行（`_isPlacedByJob`，旧版本留下的失败任务同样受保护），另一条任务已落位的同一路径不删，此时后端也只摘种子、不删数据。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_pipeline_service_test.dart` 的「BUG-6441」组（真文件上改名 / 挪动 / 删除）。
- **备注**：服务端 `deleteFiles` 缺省为 true 是旧客户端的既有约定，没有改。
