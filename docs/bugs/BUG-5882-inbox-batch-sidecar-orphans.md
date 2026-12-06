## BUG-5882 · inbox-batch-sidecar-orphans
- **报告**：2026-12-06（用户：架构重构第 7 批 playlist-ledger 步发现）
- **真实性**：✅ 真问题（代码路径推出，未上真机）。拍板台 `design-b3-d3-playlist-ledger` 把 iOS 收件箱批次（`<documents>/inbox_imports/video/<批次>/`）里被视频行引用的视频收进受管文件账本、由 `ManagedFileKeeper` 唯一回收，同时删掉了 `VideoBookRepository.deleteVideoBooksAndReclaimAssets` 里按「副本目录」强制删 sidecar 字幕的分支（`packages/fushi_engine/lib/media/video/video_book_repository.dart`，原 `selected()` / `isPickerImportCopyPath`）。账本只登记路径列指着的文件：批次里跟视频同名的外挂字幕（`ep01.ja.srt`）、批次完成标记 `.fushi_inbox_imported`、删空后的批次目录，以及视频页收件箱交给音乐库的纯音频（音乐曲目删掉时）都没有属主，删视频后留在 `inbox_imports` 里，用户在存储页看得见（账本之外的残留照旧整树测量）但没有回收者。
- **[ ] ① 未修复** — 根本方案待定：要么让收件箱批次整体成为一个受管单元（批次目录登记成目录型受管文件、属主是批次里全部视频行，最后一个属主删掉整批回收），要么给 `inbox_imports/video` 加一条对账扫描（`ManagedSweep`：没有任何路径列指着、同批里也没有在册视频的 sidecar / 标记 / 空目录交给回收器）。两者都要动账本模型或对账表，需单独排期。
- **[ ] ② 未加自动化测试** —
- **备注**：选择器副本区域 `imported_videos` 没有这个问题（`adoptPickedVideoCopy` 只收视频本体，没有 sidecar）。
