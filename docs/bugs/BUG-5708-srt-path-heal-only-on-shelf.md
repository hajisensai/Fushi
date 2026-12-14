## BUG-5708 · srt-path-heal-only-on-shelf
- **报告**：2026-12-01（用户：架构重构 I5 复审，PR #4730）
- **真实性**：✅ 真缺口（小窗口，早于 PR #4730 就存在）。有声书断链自愈（`SrtBookRepository.healPaths`，`packages/fushi_audio/lib/src/audiobook/srt_book_repository.dart:125`）只由书架体检 `srtBookPathHealthProvider`（`fushi/lib/src/media/sources/reader_fushi_source.dart:135`）触发，而它只在书架 `buildBody` 里被 watch（`fushi/lib/src/pages/implementations/reader_fushi_history_page.dart:2233`）。合并导入后不进书架、直接从合集页打开有声书时，`findByUid` 拿到的仍是旧数据根路径，直到书架被访问一次。合集页 / ctl（`collections_page.dart:519`、`ctl_library_routes.dart:240/935`、`ctl_library_shelf.dart:184`）只用标题 / uid / bookKey，不受影响；PR #4730 之前 `findByUid` 路径同样不自愈。
- **[ ] ① 未修复** — 根本方案：自愈挂在「`srt_books` / `audiobooks` 表变更 + 首次读取」这个信号上，而不是挂在某个页面上——体检 provider 由应用级监听持有（随 `_srtBookUidsProvider` 与 audiobooks 表变更重跑），书架与起播路径都只读它的结论；起播（`AudiobookSessionLauncher`）在结论未出时等这一次体检。与「库里改存根 + 相对路径」（拍板台 `design-arch-stored-path`，第 3 批）一起做：那项落地后断链自愈整类删除，本条随之关闭。
- **[ ] ② 未加自动化测试** — 随 ①：合并导入后不访问书架、直接按 uid 起播，拿到的是修好的路径。
- **备注**：审计发现 srt-listall-sync-stat-every-path（方案 I5）。
