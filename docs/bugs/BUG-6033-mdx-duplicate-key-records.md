## BUG-6033 · MDX 同名多条记录：@@@LINK 只取目标首条、样式表只扫前 50 条，物書堂转换版查词出空壳且全书无样式
- **报告**：2026-12-10（用户：用 Fushi 验证 moopoint 物書堂 MDX 86 本的查询与渲染）
- **真实性**：✅ 真 bug，两处都假定「同名只有一条 / 前几条有代表性」，与 MDict 允许同一 headword 多条记录、读者全部展示的行为不符：
  - `native/fushidicts/fushidicts_src/mdx/mdx_reader.cpp` `parse_streaming`：`target_index` 「Duplicate headwords keep the first」，`@@@LINK=` 只拿到目标 headword 的第一条记录。物書堂转换版同一 key 下先放 `<div data-mk-search-query><script src="monokakido-search.js">` 占位壳、再放正文，于是 `学习` → `学习 xuéxí` 只导入了占位壳（中日辞典三类查询全空）。
  - `native/fushidicts/fushidicts_src/importer.cpp` `import_mdx`：`css_scan_sample` 只收前 `kCssScanEntryLimit`(50) 条释义，再从里面找 `<link href=*.css>`。这批词典开头是成千上万条只有 `<script>` 的占位壳，正文的 `<link href="style.css">` 永远扫不到，不写 `styles.css`，整本无样式（86 本里 66 本）。
- **[x] ① 已修复** — `@@@LINK=` 解析到目标 headword 的全部记录（链式跳转逐层展开、每条真实记录只出一次、环与悬空照旧不解析）；`<link>` / `<script>` / `<img>` 各自独立抽样，只收确实带该标签的释义。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/mdx_duplicate_key_redirect_test.cpp`（撤掉任一处修复即红：6 处 FAIL；修复后 ctest 58/58 全绿）。
- **备注**：设备复测（Windows itest 录制，全新隔离根重导 7 本）：7 本全部生成 `styles.css`，ジーニアス与参考渲染一致；中日辞典 学习/漂亮/马马虎虎 由空壳变正文。大辞泉 `猫`、OALD `take` 这类 key 下本身只有占位壳（正文在 `ねこ【猫】` / `take (编号)`），靠 GoldenDict-ng 跑词典自带 JS 搜索连接，属词典自身约定，不在本条范围。
