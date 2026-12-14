## BUG-5882 · inbox-batch-sidecar-orphans
- **报告**：2026-12-06（用户：架构重构第 7 批 playlist-ledger 步发现）
- **真实性**：✅ 真问题（代码路径推出，未上真机）。拍板台 `design-b3-d3-playlist-ledger` 把 iOS 收件箱批次（`<documents>/inbox_imports/video/<批次>/`）里被视频行引用的视频收进受管文件账本、由 `ManagedFileKeeper` 唯一回收，同时删掉了 `VideoBookRepository.deleteVideoBooksAndReclaimAssets` 里按「副本目录」强制删 sidecar 字幕的分支（`packages/fushi_engine/lib/media/video/video_book_repository.dart`，原 `selected()` / `isPickerImportCopyPath`）。账本只登记路径列指着的文件：批次里跟视频同名的外挂字幕（`ep01.ja.srt`）、批次完成标记 `.fushi_inbox_imported`、删空后的批次目录，以及视频页收件箱交给音乐库的纯音频（音乐曲目删掉时）都没有属主，删视频后留在 `inbox_imports` 里，用户在存储页看得见（账本之外的残留照旧整树测量）但没有回收者。
- **[x] ① 已修复** — 拍板台 aODzwdYmdi 选 a。根因在 `packages/fushi_core/lib/src/database/managed_file_ledger.dart:558` 原先按文件记账。视频主件与播放列表成员现在按收件箱批次目录合并登记，共享目录直到最后一个视频属主释放。首次排空队列前把旧版存量文件键事务内提升为目录键，重建引用。回收前照常核对所有路径列，仍有音乐曲目指向同批文件就保留。未写成功标记的批次留给续导流程。勾选删除原件也不会绕过账本单独删除批次成员。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/foundation/managed_file_keeper_test.dart` 真实临时目录覆盖多属主、嵌套播放列表、标记、字幕、未完成批次、文件键存量升级与音乐引用保护。
- **备注**：按拍板只接视频行持有的批次。只有音乐、从未写入视频行的批次没有视频属主，未另建目录扫描，也未更改音乐库生命周期。已失去全部文件键和视频行的历史孤儿不能靠存量键提升找回。
