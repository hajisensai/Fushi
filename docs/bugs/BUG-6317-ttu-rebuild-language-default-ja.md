## BUG-6317 · ttu-rebuild-language-default-ja
- **报告**：2026-12-22（合入 #5355 时按类盘点 BUG-6229 的同类实例发现）
- **真实性**：✅ 真 bug。从 ッツ Ebook Reader 导出重建的书一律标日语：`rebuildTtuBookAsEpub`（`packages/fushi_engine/lib/epub/ttu_book_rebuild.dart`）的形参带默认值 `String languageTag = 'ja'`，唯一的生产调用点 `_rebuildTtuBook`（`fushi/lib/src/sync/external_reader_import/external_reader_import_service.dart`）没传，于是 OPF `dc:language`、章节与目录的 `lang` 恒为 `ja`，导入后落成本书语言列，中文 / 英文书也按日文选字体链、查词语言。ッツ 的导出不带书的语言，但它不只用来读日文。与 BUG-6229 同一类（生成书的代码自己决定语言），#5355 的守卫只查文档里写死的 `xml:lang` / `dc:language`，看不见形参默认值。
- **[x] ① 已修复** — 默认值去掉，`rebuildTtuBookAsEpub` 必填 `BookLanguageEvidence language`，语言走唯一判据 `resolveGeneratedBookLanguage`（按各节正文判，判不出写 `und`、不标 `lang`）；章节根元素改用 `EpubBuilder.languageAttributes`。共享装配器的 `EpubPackage.languageTag` 改成可空，`EpubBuilder.contentOpf` / `navXhtml` 对未知值统一处理。
- **[x] ② 已加自动化测试** — `fushi/test/epub/ttu_book_rebuild_test.dart`（日文 → `ja`、中文 → `zh`、判不出 → `und` 且不标 `lang`、调用方给的语言优先）；`fushi/test/media/import/generated_book_language_test.dart` 的按类守卫扩到语言形参的默认值、实参字面量与 `??` 兜底，并覆盖生成器的全部调用方，附合成语料自校验。
- **备注**：修复前已导入的书不迁移（随 BUG-6229 的存量书一并等维护者拍板）。
