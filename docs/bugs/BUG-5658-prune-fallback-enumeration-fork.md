## BUG-5658 · prune-fallback-enumeration-fork
- **报告**：2026-12-01（用户：架构重构 E1 遗留，代理登记）
- **真实性**：✅ 真问题（结构性）。对账函数在调用方不给「现存的源」时各自现场枚举：`packages/fushi_engine/lib/media/source_library/book_library_prune.dart` 的 `pruneMissingBookRows` 回落 `enumerateBookSourceRelPaths` / `listEpubSourceFiles`（约 :574–:700），`packages/fushi_engine/lib/media/video/video_library_prune.dart:154` 的 `pruneMissingVideoRows` 回落 `enumerateLocalVideoPaths`（:45）。这是「什么算一个源」的第二份判据，与扫描引擎 `library_scan/source_library_scanner.dart` 的列目录 + 归类（垃圾过滤、蓝光 / DVD、播放清单、漫画卷归组）不是一份。E1 之后扫描与服务端「移除并清理」都已传入引擎计划得出的集合（`SourceLibraryScanner.purgeMissing`），生产路径不再走回落，但回落分支与这几个枚举函数还在，`fushi_server` 的 `import_commands.dart:322` 也还在用 `listEpubSourceFiles`。
- **[ ] ① 未修复** — 根本方案：`foundRelPaths` / `foundPaths` 改必填，删回落枚举（`enumerateBookSourceRelPaths`、`enumerateLocalVideoPaths`）；`import_commands` 改用引擎 `planScanFromFileList`；`book_library_prune_test` / `audio_in_video_library_test` 改为经引擎计划给集合。
- **[ ] ② 未加自动化测试** — 修复时补守卫：对账函数签名里 found 集合必填（或源码守卫：两个 prune 文件不再出现目录枚举）。
- **备注**：E1（PR 分支 `arch/library-kinds-scanner`）为控制范围未一起改，避免改动对账测试的整套夹具。
