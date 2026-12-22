## BUG-6340 · windows-long-path-recursive-listing
- **报告**：2026-12-22（批量集成时跑备份测试发现）
- **真实性**：✅ 真 bug。Windows 上 dart:io 的文件读写会给超长路径自动加长路径前缀，`Directory.list` / `listSync` 不会；递归走进超过 260 字符的目录就抛 `PathNotFoundException`，整次遍历失败。用多层长目录名实测：不加前缀失败，加前缀列得全。
- **[x] ① 已修复** — 实现移到 `packages/fushi_core/lib/storage/long_path_tree.dart`（引擎同名文件转出），加异步版 `listTree`，相对路径、`..`、正斜杠先规范化再加前缀。app、引擎、服务端、词典、音乐包里约 60 处递归列目录全部改走它，原来跟链接的照旧跟。不改的只有独立排版包的系统字体扫描和开发期检查工具。
- **[x] ② 自动化测试** — `packages/fushi_core/test/storage/long_path_tree_test.dart`（同步 / 异步 / 相对根 / 报错），守卫 `fushi/test/storage/recursive_listing_guard_test.dart`（语法树，`recursive:` 只许在公共函数里）。
- **备注**：加密音乐备份已改用公共函数 `listTreeSync`（`packages/fushi_engine/lib/storage/long_path_tree.dart`，带测试）。其余递归列目录未改，优先看数据相关的：`fushi/lib/src/sync/backup_service.dart:1747`、`:2819`、`:2907`、`:2932`，`fushi/lib/src/storage/data_root_migrator.dart`，`fushi/lib/src/sync/book_content_recovery.dart:252`，`fushi/lib/src/ops/ctl_library_import.dart:549`、`:633`，`fushi/lib/src/models/dictionary_import_manager.dart`。需要一个异步版本，并加「递归列目录只走公共函数」的守卫。
