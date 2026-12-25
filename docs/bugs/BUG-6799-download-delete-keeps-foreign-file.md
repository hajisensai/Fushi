## BUG-6799 · 删除撞名失败的下载任务会删掉库里原有的视频
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5718）
- **真实性**：✅ 真 bug。整理阶段先把目标位置写进文件行的 `finalAbsolutePath`（`library_video_stages.part.dart` `_persistOrganizationIntent`），之后才查重、挪动；目标已存在而失败时，行上记的就是库里原有的文件。删任务连文件时（`deletePersistedVideoDownloadJob`）按这一列删文件和条目，整季包一集撞名会带走所有已有的集。原有文件大小恰好相同时，重试还会把它认成自己落位的（`_organizedFilesExist` 只看存在与大小）。
- **[x] ① 已修复** — `finalAbsolutePath` 只在种子挪进来源之后写（`_recordPlacedFiles`），意图只留 `targetRelativePath`；崩溃重放改由后端证明（种子内文件名已是目标名、保存位置就是来源根）。删除只认本任务落位的行（`isVideoFilePlacedByJob`，旧版本留下的失败任务同样受保护），另一条任务已落位的同一路径不删，此时后端也只摘种子、不删数据。
  - 合入前复审补齐（同一机制的其余入口）：① 库里连文件删掉的集（行标 `skipped`）从此不归任务，`isVideoFileRemovedFromLibrary` 同时管住落位路径、`observedSavePath` 拼出的兜底路径和「后端按种子文件表整份删」三处——原来只挡了第一处，原位上后来的文件仍会被旧整季包删掉；② 字幕行原来无条件按 `finalPath` 删，而它在下载之前就写下，现在只删装成了（`placed`）、所属的集没被删、别的任务也没记着的（`isVideoSubtitlePlacedByJob`、`videoPathKeysPlacedByOtherJobs`）；③ 库侧删除对账（`_jobsWithFilesMatching`）用同一归属判据：删掉 v1 腾位置不再把撞名失败的 v2 任务连同它下好的文件一起删，也不再把 v2 种子里的文件标成不下载。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_pipeline_service_test.dart` 的「BUG-6799」组（真文件上改名 / 挪动 / 删除）；`fushi/test/media/video/download/reconcile_after_local_delete_test.dart`（库侧对账）。
- **备注**：字幕已改名落位、还没记成 `placed` 就崩溃且再没续跑的任务，删任务时会留下那份字幕（留孤儿比误删用户的字幕轻）。服务端 `deleteFiles` 缺省为 true 是旧客户端的既有约定，没有改。
