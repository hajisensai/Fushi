## BUG-6075 · 删除或整理视频版本会带走其他版本共用的外挂字幕
- **报告**：2026-12-12（反馈 bvaxIFctV9，代码审查）
- **真实性**：✅ 真 bug，静态定位。packages/fushi_engine/lib/media/video/video_sidecar.dart:247-256 仅排除更长的主干，video_book_repository.dart:1222-1250 只保护幸存行显式选中的字幕。
- **[x] ① 已修复** — 删除将同目录同主干（不分大小写）的视频均视为外挂的使用者，批量删除只在全部使用者均在通过引用检查的删除集合时才带走外挂。逐条整理遇到共享外挂按冲突拒绝整条，避免拆分配对。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_book_repository_test.dart` 覆盖两个封装版本单删与全删，`packages/fushi_engine/test/media/video/organize/video_filename_organize_test.dart` 覆盖整理冲突。
