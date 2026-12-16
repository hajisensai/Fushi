## BUG-6167 · Yomitan 空分卷导致词频、音标词典被误判成词条或汉字词典
- **报告**：2026-12-15（排查 [#4685](https://github.com/hajisensai/Fushi/issues/4685) 时用合成 ZIP 复现同类症状，未取得 TMW 原包）
- **真实性**：✅ 真 bug。修复前 `native/fushidicts/fushidicts_src/importer.cpp:142` 只按词条、汉字分卷文件是否存在和首个元数据分卷的首行判型。空的 `term_bank_1.json` 加一条词频就会导入成功却返回 `term`。首个元数据分卷为空、首行类型未知时也会漏掉后续词频。`fushi/lib/src/models/dictionary_import_manager.dart:384,820` 会将这个类型持久化。
- **[x] ① 已修复** — 按实际写入的词条数、汉字数依次判型。纯元数据词典在写入时按归档顺序保留首个可识别类型，IPA 仍归音调。无需单独解压、解析首个元数据分卷。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/freq_pitch_import_query_test.cpp` 通过实际 ZIP 导入覆盖空词条分卷、空汉字分卷、空首个元数据分卷、未知首行、混合元数据的两种顺序和词条优先级。修复前前四例均分类错误。
- **备注**：新导入和重新导入时生效，已保存的分类不会自动迁移。
