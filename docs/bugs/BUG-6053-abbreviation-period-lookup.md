## BUG-6053 · 缩写（Ph.D. / U.S. / e.g. / Calif.）查不到：句尾缩写点被当句号剥掉，MDX 不认 StripKey
- **报告**：2026-12-12（用户：查「Ph.D.」什么都查不到，ジーニアス英和辞典 第6版 的 MDX 与 Yomitan 试转包都这样；两本词典里都有 Ph.D. 的词条）
- **真实性**：✅ 真 bug，三层：
  1. 查询串清洗 `packages/fushi_dictionary/lib/src/lookup/lookup_text.dart` 修前 :54 `s.replaceAll(lookupEdgePunctuationRegex, '')`（正则 :19 `^[\p{P}\p{S}]+|[\p{P}\p{S}]+$`）把句尾的 `.` 一律当句号剥掉。它是 app（`dictionary_lookup_service.dart:739`）、对端远程查词（`host_remote_lookup_service.part.dart:770`）与无头服务端（`dictionary_host.dart:308`）共用的唯一入口 `prepareLookupText`：`Ph.D.` 进引擎时已是 `Ph.D`，引擎 `scan_candidates`（`lookup.cpp:282`）只会往短里生成 `Ph.D` / `Ph.` / `Ph`，词头 `Ph.D.` 永远不在候选里。真引擎实测（Yomitan 试转包）：原串 `Ph.D.` → 命中 `Ph.D.`；清洗后 `Ph.D` → 只有 `p.` / `Ph`。`U.S.` / `e.g.` / `Calif.` / `Col.` 同病。
  2. 取词脚本（正文 / 弹窗 / 浏览器扩展的 Shift 悬停、点词）：`.` 在 `scanDelimiters` 里（`fushi/assets/popup/selection.js:24`、`fushi/assets/reader_engine/selection.js:1587`），前向扫描修前在 `selection.js:799` / `reader_engine/selection.js:3245` 一撞上就 break，点 `Ph.D.` 的 P 喂给引擎的只有 `Ph`。
  3. MDX 引擎层：G6.EJ 的 MDX 里 Ph.D. 只以 `, Ph.D.` 与 `PhD, Ph.D.` 两个键出现（U.S. 只有 `, U.S.` 与 `US, U.S.`；以 `, ` 开头的键共 5246 个不同值，约 3000 个没有去掉前缀的同名键）。MDX 头声明 `Stripkey="Yes" KeyCaseSensitive="No"`：MDict 比较键时忽略标点空白（与大小写），所以能命中；Fushi 原生引擎按原键精确匹配、不认这个头属性，修好 1、2 后 MDX 版查 `Ph.D.` 仍只命中 `Ph.` / `Ph`。
- **[x] ① 已修复**：
  - **查询串（同 Yomitan，不破坏原文）**：`lookup_text.dart` `_stripEdgePunctuation`：首尾标点照旧剥，但紧贴在空格分词类字母（拉丁 / 希腊 / 西里尔 / 亚美尼亚 / 希伯来 / 阿拉伯 / 格鲁吉亚，`spaceDelimitedLetterClass`，与取词脚本逐字相同、守卫 `fushi/test/lookup/space_delimited_letter_parity_test.dart`）后的那**一个**句尾 `.` 留给引擎；引擎候选由长到短，`Calif.` 命中词头 `Calif.`，`dog.` 落到 `dog`。结果里的查询词（显示 / 历史 / 「按某词查」）走新的 `lookupDisplayTerm`（`background_lookup.dart` 建 `DictionarySearchResult` 处）：句点没参与匹配才去掉：没有整串匹配的结果（Yomitan 的 `dog.` 落到 `dog`），或整串命中的词头全都恰是去点后的 body（StripKey 下 `dog.` 命中 `dog`）。StripKey 词典只收了无点的 `US` 时，查 `U.S.` 显示 `U.S.`，不剥成两头不靠的 `U.S`。
  - **取词脚本**：`popup/selection.js`（及两份逐字节镜像）与 `reader_engine/selection.js` 加同一判据 `abbreviationPeriodAt`：紧贴字母的 `.` 扫进查询串；右边还是字母（`Ph.D`）就接着扫，否则扫进这一个点后停下（不粘下一句）；点在文本节点末尾时，右侧取续扫会接上的下一节点的首字（`scanCharAfter`：浮窗按 BUG-1645 渲染连排、阅读器按 BUG-1773 / 3453 空白缝），`Ph.<b>D.</b>` 整个扫进来；数字后 / 日文后 / 连续的点照旧是终点。
  - **MDX StripKey（原生）**：`mdx_reader` 读头属性 `StripKey` / `KeyCaseSensitive`；每种格式导入都在完成标记之前把规则写进词典目录的 `mdx_keys.flag`（`util/mdx_key_compare.hpp`）：MDX 取头部声明，StarDict / DSL / Yomitan 记 `0 0`（按原键精确匹配），写不成导入失败。比较形 `text_processor::mdx_strip_key` 与 MDict 一致：只删 ASCII 里非字母数字的字符，`KeyCaseSensitive="No"` 时转小写，全角 / CJK 标点保留。依据：本机 86 本 StripKey MDX 中，G6.EJ / G5.JE / OALD10 的键块按此形的 UTF-8 字节序排序，逆序对为 0。`DictionaryQuery::query_stripped` 用 `headwords.index` 的 fold 序定位候选，再用此形严格比对后回 `key.index` 取记录；`Lookup` 在 `query_raw` 之外合并 StripKey 命中。排序上，大小写与查询一致的排前（`LookupResult::key_case_mismatch`：`Mr.` → `Mr` 先于 `MR`），其次键里标点空白少的排前（`key_punctuation`：`PhD` 先于 `, Ph.D.`）；共用同一份释义 blob 的别名只留一份。没声明 StripKey 的词典不走这条路径，行为不变。
  - **存量 MDX 自动补记，不需要重新导入**：源 .mdx 导入后不保留，路径也没有记录，所以无法重读头部。依据改为键序：MDX 键块按头部规则排序，导入时释义 blob 按记录顺序流式写出，所以「带来新 blob 的词条记录」按偏移排好就是原键序。`ensure_mdx_key_rules`（`query.cpp`）分别统计 strip 形与原键形的相邻逆序对，strip 形少一个数量级、且原键形至少 8 对时，记为 StripKey；大小写同理。分不出时记「不 strip」，行为同此前。来源门控：v2 记录（Yomitan 导入）不可能来自 MDX，直接记 `0 0`、不推断；只有 v1 记录（`write_simple_dict` 产物：MDX / StarDict / DSL，以及 v1 时代导入的 Yomitan，磁盘上分不出）才推断——键序证明按 MDict strip 形编排的 v1 存量词典也按 StripKey 查。它挂在启动期维护流程 `ensure_headword_index` 上（`DictionaryMaintenanceService._ensureHeadwordIndexes` → `FushiDicts.ensureHeadwordIndexes`），只对没有 flag 的词典扫一次，下一次装载引擎生效。真 G6.EJ 删掉 flag 后补记得到 `1 0`，耗时约 1.3 s。
- **[x] ② 已加自动化测试**：
  - `packages/fushi_dictionary/test/abbreviation_period_lookup_native_test.dart`：真原生引擎 + `prepareLookupText`，`Ph.D.` / `U.S.` / `e.g.` / `a.m.` / `Calif.` / `(Ph.D.)` / `“e.g.,”` 命中，`dog.` 命中 dog；结果 `searchTerm`：`dog.` → `dog`、`Calif.` → `Calif.`。
  - `packages/fushi_dictionary/test/lookup_text_test.dart`：句尾点规则与 `lookupDisplayTerm`。
  - `packages/fushi_dictionary/test/mdx_strip_key_native_test.dart`：真导入 MDX，覆盖以下几类：
    - 声明 StripKey：`Ph.D.` / `U.S. Army` / `ph.d.` 命中 `, Ph.D.` 这类键，排序与去重正确；
    - `KeyCaseSensitive="No"`：`Mr.` 时 `Mr` 先于 `MR`，`MR.` 时 `MR` 先于 `Mr`；
    - 存量词典（导入后删掉 flag）：经 `FushiDicts.ensureHeadwordIndexes` 补记为 `1 0`，重新装载后 `Ph.D.` 命中；按原键排序的对照组补记为 `0 0`，行为不变；
    - 不声明 StripKey 的对照组：仍按原键精确匹配；
    - 非 MDX（词条按 strip 形排，模拟从 StripKey MDX 转出的包）：新导入的 DSL / Yomitan 导入即写 `0 0`、维护后不变；存量 Yomitan（删掉 flag）补记为 `0 0`，不推断。
  - `fushi/test/lookup/abbreviation_period_scan_test.dart`（+ `.js` harness）：node 真执行浮窗与阅读器取词脚本，Ph.D. / U.S. / e.g. / a.m. / Calif. / Mr. / dog. 带上句点，跨内联节点的 `Ph.` + `D.` 扫成 `Ph.D.`，3.14 / 日文不变，连续的点只带一个。
  - `fushi/test/lookup/space_delimited_letter_parity_test.dart`：四份取词脚本的字母集与 `spaceDelimitedLetterClass` 逐字相同。
  - BUG-1773 / 2056 / 3453 三份取词 harness 里以 `.` 收尾的夹具期望值带上该点（各自钉的空格桥接 / 撇号桥接与词首回退 / cue 缝终止语义不变）。
- **备注**：
  - **存量 MDX 迁移**：见上「存量 MDX 自动补记」。未决：v1 存量里 StarDict / DSL / v1 时代 Yomitan 与 MDX 在磁盘上分不出，键序恰按 strip 形排的这类词典也会被补记成 StripKey（多出忽略标点空白的命中，不丢原有命中）；是否收窄由维护者拍板。补记前及补记失败（读不了 / 只读卷）时按原键匹配，与修复前相同，不会变坏。`headwords.index` 格式未变（折叠规则后来升到 fold v2，见下条）；StripKey 词典缺或只有旧版 `headwords.index` 时 `query_stripped` 跳过它，照旧按原键匹配。
  - **只差 ASCII 符号的键（`C` / `C++` / `C#`）互相找得到（拍板 mdx-symbol-headword-c-vs-cpp，选 fold：翻阅检索也忽略符号，存量索引重建一次）**：原先 MDict 删这些符号（`$+<=>^`|~` 与控制字符），`headword_fold`（fold v1）却保留，按 fold 定位候选时找不到对方。现把折叠规则升到 fold v2（spec 2026-12-10-mdx-browse-mode §3.2）：
    - 判据只有一份 `text_processor::mdx_strip_removes`（`text_processor.hpp`），`mdx_key_form` 的 strip 与 `headword_fold` 第 4 步都调它；
    - fold 第 7 步两级退回：先退回到 `mdx_strip_key` 形，再退回整个键，保证「MDict 形相等且非空 ⇒ fold 相等」（`。` 与 `。!` 也不再漏）；
    - 纯 ASCII 符号词头（`+` / `...`）MDict 形为空：StripKey 查词不对空形做匹配（只按原样命中自己），fold 保留原形、翻阅里各自独立；
    - `kHeadwordFoldVersion` 1 → 2：存量 `headwords.index` 头部是 1，被当作失效，启动期维护流程 `ensure_headword_index` 逐本重建一次（之后返回「已是最新」），重建完成前 StripKey 查词按原键匹配、翻阅显示索引未就绪；
    - 用户可见变化：词典翻阅的检索同样按 fold v2 比较，查 `C++` 的完全一致同时列出 `C` / `C#` / `C++`（逐字节相等的排前）；
    - 测试：`native/fushidicts/tests/headword_fold_test.cpp`（v2 规则表 + 不变式）、`headword_index_test.cpp` `test_symbol_fold`（真 MDX：互查、纯符号键、v1 存量索引只重建一次且与新导入逐字节相同）、`packages/fushi_dictionary/test/mdx_strip_key_native_test.dart`「只差 ASCII 符号的键」组（真原生引擎端到端，含维护流程）。
  - 词首回退未改：点 `Ph.D.` 的 D 仍从 D 起扫。
  - Yomitan 试转包的 a.m. 键是 `a.m.¹` / `a.m.²`（试转器把同形异义上标拼进了键）：已改试转器（仓库外），不是查询侧问题。
