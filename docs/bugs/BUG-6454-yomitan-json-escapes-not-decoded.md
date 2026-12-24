## BUG-6454 · 用 \uXXXX 转义的 Yomitan 词典导入成功，却一个词都查不到
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5730）
- **真实性**：✅ 真 bug。`yomitan_parser.cpp` 的字段用 `glz::raw_string` / `std::string_view` 读，得到的是没解码的 JSON 原文，直接拿去当词头写盘、算哈希：`\u732b` 入库的就是这六个字符，查「猫」没有结果。Python `json.dump`、PHP `json_encode` 的默认输出都是这种写法；带 `\"` 的词头和 `\/` 的地址同理。Meta、Kanji、Tag、频率 / 音调的读音、`index.json` 都一样，写回 `index.json` 时还会再转义一遍（`\\u732b`）。
- **[x] ① 已修复** — 新增字段类型 `JsonText`（`yomitan_parser.hpp`）：没有反斜杠时仍零拷贝指向原 JSON，有时持有解码后的文字，写出时按 JSON 规则转义一次。Yomitan 的字符串字段全部换成它，读侧解析存量 meta 记录的路径同样生效。解不出的转义（落单的代理对）保留原文，不连累整个 bank。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/yomitan_json_escapes_test.cpp`（ctest `yomitan_json_escapes_test`）：新旧两种落盘格式各导入一本全转义的词典，核对词头、读音、标签、频率、音调、IPA、汉字、词典名，以及写回的 `index.json` 逐字节正确；撤掉修复后都查不到、`index.json` 被重复转义。
- **备注**：已经导入的这类词典词头是错的，需要重新导入。
