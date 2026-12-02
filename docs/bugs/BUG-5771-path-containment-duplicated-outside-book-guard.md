## BUG-5771 · 守卫范围外仍有多份手写路径包含判定（_isInside / _within / isWithinOrEqual…）
- **报告**：2026-12-02（PR #4786 收尾：epub 路径守卫改结构性判据时盘点出的同类遗留）
- **真实性**：✅ 真问题（结构性重复，不是单点崩溃）。路径包含 / 越界判定的单一实现
  `packages/fushi_engine/lib/storage/path_containment.dart` 已建，书 / 漫画模块与摸到书解压树
  的文件（`fushi/test/reader/epub_path_resolution_guard_test.dart` 的范围）已全部改调它；但范围外
  仍各写一份，边界（含不含根本身、canonicalize 与否、大小写、分隔符）各不相同，例如：
  `packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart:591`（`_isInside`）、
  `packages/fushi_engine/lib/media/video/metadata/video_nfo_reader.dart:193`（`_inside`）、
  `packages/fushi_engine/lib/media/video/metadata/video_sidecar_target_resolver.dart:361` 与
  `video_sidecar_writer.dart:383`（两份同名 `_isWithinOrEqual`）、
  `packages/fushi_engine/lib/media/video/video_storage.dart:271`（`_isInside`）、
  `packages/fushi_engine/lib/storage/storage_usage.dart:383`、
  `packages/fushi_engine/lib/media/video/intake/video_move_identity.dart:229`、
  `fushi/lib/src/media/source_library/source_folder_access.dart:336`、
  `fushi/lib/src/mining/galgame_path_match.dart:49`，以及 `isWithin` 散落的约 50 个文件
  （`grep -rln "isWithin\b" fushi/lib packages/*/lib`）。
- **[ ] ① 未修复** — 根本方案：全部改调 `PathContainment` / `untrustedRelativeTarget` /
  `slashPathUnder`，再把结构性守卫（`fushi/test/helpers/path_discrimination_scan.dart` 的原语
  判据 + 「文件 + 声明 + 原语 + 理由」登记表）的范围从书解压树扩到 `fushi/lib` 与
  `packages/*/lib` 全部。波及约 50 个文件，属于跨模块改动，需单独一批做。
- **[ ] ② 未加自动化测试** — 随 ① 扩大守卫范围即是测试。
- **备注**：`fushi_core` 不能依赖 `fushi_engine`（依赖方向），`fushi_core` 里的路径判定若要收编，
  单一实现需下沉到 `fushi_core` 或更底层的纯 Dart 包，扩范围时一并定。
