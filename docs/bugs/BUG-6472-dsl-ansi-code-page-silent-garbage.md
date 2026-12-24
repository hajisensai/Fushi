## BUG-6472 · 老 Lingvo 的 ANSI 编码 .dsl 词典导入成功，但全是乱码、查不到词
- **报告**：2026-12-25（PR #5778 合并审查，与 BUG-6453 同一机制）
- **真实性**：✅ 真 bug（测试复现）。`importer.cpp` 的 `read_dsl_file_as_utf8` 只认 UTF-16LE 与 UTF-8 的 BOM，其余字节原样返回；`import_dsl` 又忽略除 `#NAME` 外的全部头部行。无 BOM、写着 `#SOURCE_CODE_PAGE "Cyrillic"` 的俄语词典，cp1251 字节被直接当词头入库：导入报成功，俄语词一个都查不到。
- **[x] ① 已修复** — 没有 BOM、又不是合法 UTF-8 的 .dsl 按 `#SOURCE_CODE_PAGE` 转成 UTF-8（Latin / Cyrillic / EasternEuropean 即 Windows-1252 / 1251 / 1250，与 MDX 共用 `util/single_byte_encoding.hpp`）；没写或不认得的代码页导入失败，错误里带上声明的名字，并提示另存为 UTF-8 / UTF-16。不猜编码：猜错还是乱码。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/dsl_headwords_test.cpp`（ctest `dsl_headwords_test`）的 `check_encodings`：cp1251 词头、释义、词典名都还原；没声明 / 声明 Shift-JIS 的失败、点名编码、不留目录；带 UTF-8 BOM 但坏了个别字节的照常导入。撤掉修复后前三种都报成功、查不到词。
- **备注**：没有 BOM、本来是 UTF-8 但坏了个别字节的 .dsl 现在也会被拒绝（以前坏字节显示成替换字符）；另存一次 UTF-8 即可。以前导入的乱码词典要删掉重导。
