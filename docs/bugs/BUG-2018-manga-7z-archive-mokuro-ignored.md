## BUG-2018 · RAR/CBR/CB7 漫画包内嵌与旁挂 mokuro OCR 不被识别

- **报告**：2026-09-01（合流审查发现，非用户报告）
- **真实性**：✅ 真 bug（能力空洞）。根因
  `fushi/lib/src/media/manga/import/manga_archive_importer.dart:318`
  —— `importArchive` 的 7-Zip 分支（`_kSevenZipMangaArchiveExtensions`）把 RAR/CBR/CB7
  交给外部 `7za` 解压，**整条路径上没有 `package:archive` 的 `Archive` 对象**；
  而 mokuro 识别入口 `_findMokuroCandidate(Archive, String)`
  （同文件 `:352`）只在 ZIP/CBZ/EPUB 分支内被调用。
  于是 RAR/CBR/CB7 包里的 `.mokuro` 成员**和**同名旁挂 `book.cbr.mokuro` /
  `book.mokuro` 都不会被读到，整卷退化成无文字层的纯图漫画。

  **这不是任一 PR 单独的 bug**：PR #1117（CBZ 内嵌 mokuro OCR）只覆盖
  `package:archive` 能解的容器；PR #1114（纯图目录 + RAR/CBR 包）新开的 7z 分支
  在 #1117 之后才与之相遇。空洞是两条改动**合流后**才出现的。

  合流时的显式决定：把 mokuro 识别块放进 **ZIP 分支内部**，而不是悬在分支外对可空
  `archive` 做隐式判断。后者会让「7z 包的 mokuro 被静默丢弃」看起来像是已支持，
  且 `_findMokuroCandidate` 收到 `null` 时无法区分「没有 manifest」与「这个容器根本
  没被解析过」—— 而这两者的正确行为不同（前者继续走纯图导入，后者应当补齐能力）。

- **[x] ① 已修复** ——
  - `packages/fushi_engine/lib/media/manga/manga_archive_importer.dart`：
    1. `MangaSevenZipExtractor.extractImages` 传入 `includeExtensions: _kNativeMangaArchiveExtensions`（`kMangaImageExtensions` + `.mokuro`），解出内嵌 `.mokuro` 清单的同时仍不解无关文件，并统一校验符号链接与实际解出总字节预算。
    2. 把 mokuro 候选汇集、旁挂 sidecar 读取、根推断与页图匹配抽象为容器无关的 `_resolveMokuroCandidate<T>` / `_matchArchivePages<T>` / `_ArchiveImageIndex<T>`，ZIP 流式分支（`_findZipMokuroCandidate`）与原生解包分支（`_findExtractedMokuroCandidate`，覆盖 `.rar` / `.cbr` / `.cb7` 及加密 `.cbz` / `.zip`）共用同一套打分、歧义拒绝、非法清单报错与 `img_path` 穿越检查；命中后经 `_stageExtractedMokuroCandidate` 挪入独立 `mokuroStaging` 再交 `MangaImporter.importMokuroDocument` 入库。
  - `packages/fushi_engine/lib/media/manga/manga_folder_plan.dart`：`planMangaFolders` 的 sidecar 认领从 `kMangaZipContainerExtensions` 扩展到全部 `kMangaArchiveFileExtensions`（`.rar` / `.cbr` / `.cb7` 旁的精确同名 `.mokuro` 归压缩包卷，不再另算独立卷，远端来源扫描也会一并下载；`.pdf` 旁挂仍独立）。
- **[x] ② 已加自动化测试** ——
  - `fushi/test/media/manga/manga_archive_importer_test.dart`（`BUG-2018` 分组）：覆盖真 RAR5（`.rar` / `.cbr`）内嵌根/嵌套子目录/Windows 分隔符/`__MACOSX` 忽略/非法 JSON 显式报错/穿越拒绝与同名旁挂（`book.mokuro` / `book.cbr.mokuro` / 异名不误绑）、真 7z 夹具（`plain.7z` 与加密 `header_encrypted.7z` 作为 `.cb7`、加密 `aes256.zip` 作为 `.cbz`）旁挂 `.mokuro` 导入，以及 `.cb7` 内嵌 `.mokuro` 抽取与入库。
  - `fushi/test/media/manga/manga_folder_plan_test.dart` 与 `fushi/test/media/source_library/source_library_scanner_test.dart`：同步断言 RAR/CBR/CB7 旁挂 `.mokuro` 被压缩包卷认领，PDF 旁与异名 `.mokuro` 仍独立。
- **备注**：已由真 Rust `ffc_archive_extract` 端到端单测覆盖 RAR5 / 7z / 加密 ZIP 链路；仍建议合并后在实机导入路径肉眼复核一次真实 CBR/CB7 带 mokuro 文字层的翻页阅读体验。
