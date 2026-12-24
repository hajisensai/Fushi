## BUG-6430 · dict-browse-internal-id-headwords
- **报告**：2026-12-24（翻阅新選漢和辞典时候选显示 `SSKW0180030`）
- **真实性**：✅ 真 bug。这类词典整本拿编号当正文的键（新選漢和 `SSKW0180030-0010`、日本語表現文型辞典 `435`，488 条里 486 条），真正的词头是 `@@@LINK` 过去的别名。根因：`native/fushidicts/fushidicts_src/hash/headword_index.cpp` 建表时一律把最早引用正文的键当规范键，编号就进了主表和候选。
- **[x] ① 已修复** — 编号键占正文过半的词典，每条正文改由一个词头代表（优先全汉字、最短，其次最早），编号移出主表；指向编号的链接照常打开；没有别名的编号保留。索引格式版本 3 → 4，旧索引启动时后台重建。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/headword_index_test.cpp` `test_serial_keys`
- **备注**：
