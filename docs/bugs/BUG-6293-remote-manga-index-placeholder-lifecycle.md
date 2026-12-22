## BUG-6293 · 网络漫画索引占位行的生命周期没有收口
- **报告**：2026-12-22（PR #5478 独立复审）
- **真实性**：✅ 真 bug，三条同根：占位只是一个写上就不再撤的 `sourceMetadata` 标记，与来源归属脱节。
  - `FushiDatabase.deleteMediaSource` 只靠外键清空 `source_id`，占位行留在书架上永远打不开；`isRestorableBookRow` 又凭标记恒判不可恢复，同名卷重新添加来源或手动导入都被按重复跳过。下载过的卷标记也不撤，内容再丢同样恢复不了。
  - `SourceLibraryScanner._indexRemoteManga` 不走 `policyFor` / `isDuplicateSourceBook`，与已在库的书、别的来源的书、本来源没登记过的旧行同名时都多建一份「X (2)」。
  - 首开时 `repairFor` 已命中占位行，`_importMangaCarrierFile` 对非漫画包直接抛错，走不到负向表：占位一直留着，每次点开都整包重新下载。
- **[x] ① 已修复** — 占位标记只在「行归属一个还在的来源、正文从没下载过」时成立（`media_source_util.dart` 的 `kRemoteMangaIndexMetadata`）：正文落位即撤（`writeRestoredBookMetadata`），来源移除同事务结算（无用户数据的删行，有的变回内容缺失行），合并导入不搬没有来源的占位行。「仅索引」来源里内容又丢了的卷按来源判定首开重取，不再依赖标记。索引扫描改走 `policyFor(indexOnly: true)`。首开判为非漫画时，负向结论与删占位同一事务落盘，并以异常说明原因。来源从「仅索引」切回整卷导入而有分卷没下成时，旧合订本也不再被占位卷取代。
- **[x] ② 已加自动化测试** — `fushi/test/media/source_library/manga_index_placeholder_lifecycle_test.dart`、`fushi/test/sync/backup_merge_source_id_remap_test.dart`。
- **备注**：`.mokuro` 卷的索引标题取文件名、整卷导入的标题取清单里的作品名，两种模式之间切换来源时这类卷仍按不同书名处理（索引模式刻意不读清单）。真实 SFTP / WebDAV 服务器上没有复测。
