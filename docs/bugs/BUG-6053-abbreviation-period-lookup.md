## BUG-6053 · 缩写（Ph.D. / U.S. / e.g. / Calif.）查不到：句尾缩写点被当句号剥掉，MDX 不认 StripKey
- **报告**：2026-12-12（用户：查「Ph.D.」什么都查不到，ジーニアス英和辞典 第6版 的 MDX 与 Yomitan 试转包都这样；两本词典里都有 Ph.D. 的词条）
- **真实性**：✅ 真 bug，三层：
  1. 查询串清洗 `packages/fushi_dictionary/lib/src/lookup/lookup_text.dart` 修前 :54 `s.replaceAll(lookupEdgePunctuationRegex, '')`（正则 :19 `^[\p{P}\p{S}]+|[\p{P}\p{S}]+$`）把句尾的 `.` 一律当句号剥掉。它是 app（`dictionary_lookup_service.dart:739`）、对端远程查词（`host_remote_lookup_service.part.dart:770`）与无头服务端（`dictionary_host.dart:308`）共用的唯一入口 `prepareLookupText`：`Ph.D.` 进引擎时已是 `Ph.D`，引擎 `scan_candidates`（`lookup.cpp:282`）只会往短里生成 `Ph.D` / `Ph.` / `Ph`，词头 `Ph.D.` 永远不在候选里。真引擎实测（Yomitan 试转包）：原串 `Ph.D.` → 命中 `Ph.D.`；清洗后 `Ph.D` → 只有 `p.` / `Ph`。`U.S.` / `e.g.` / `Calif.` / `Col.` 同病。
  2. 取词脚本（正文 / 弹窗 / 浏览器扩展的 Shift 悬停、点词）：`.` 在 `scanDelimiters` 里（`fushi/assets/popup/selection.js:24`、`fushi/assets/reader_engine/selection.js:1587`），前向扫描修前在 `selection.js:799` / `reader_engine/selection.js:3245` 一撞上就 break，点 `Ph.D.` 的 P 喂给引擎的只有 `Ph`。
  3. MDX 引擎层：G6.EJ 的 MDX 里 Ph.D. 只以 `, Ph.D.` 与 `PhD, Ph.D.` 两个键出现（U.S. 只有 `, U.S.` 与 `US, U.S.`；以 `, ` 开头的键共 5246 个不同值，约 3000 个没有去掉前缀的同名键）。MDX 头声明 `Stripkey="Yes" KeyCaseSensitive="No"`：MDict 比较键时忽略标点空白（与大小写），所以能命中；Fushi 原生引擎按原键精确匹配、不认这个头属性，修好 1、2 后 MDX 版查 `Ph.D.` 仍只命中 `Ph.` / `Ph`。
- **[x] ① 已修复**：
  - **查询串（同 Yomitan，不破坏原文）**：`lookup_text.dart` `_stripEdgePunctuation`：首尾标点照旧剥，但紧贴在拉丁 / 希腊 / 西里尔字母后的那**一个**句尾 `.` 留给引擎；引擎候选由长到短，`Calif.` 命中词头 `Calif.`，`dog.` 落到 `dog`。结果里的查询词（显示 / 历史 / 「按某词查」）走新的 `lookupDisplayTerm`（`background_lookup.dart` 建 `DictionarySearchResult` 处）：句点没被最长匹配用上就去掉，历史里记 `dog` 而不是 `dog.`。
  - **取词脚本**：`popup/selection.js`（及两份逐字节镜像）与 `reader_engine/selection.js` 加同一判据 `abbreviationPeriodAt`：紧贴字母的 `.` 扫进查询串；右边还是字母（`Ph.D`）就接着扫，否则扫进这一个点后停下（不粘下一句）；数字后 / 日文后 / 连续的点照旧是终点。
  - **MDX StripKey（原生）**：`mdx_reader` 读头属性 `StripKey` / `KeyCaseSensitive`；MDX 导入时总是把规则写进词典目录的 `mdx_keys.flag`（`util/mdx_key_compare.hpp`）。比较形 `text_processor::mdx_strip_key` 与 MDict 一致：只删 ASCII 里非字母数字的字符，`KeyCaseSensitive="No"` 时转小写，全角 / CJK 标点保留。依据：本机 86 本 StripKey MDX 中，G6.EJ / G5.JE / OALD10 的键块按此形的 UTF-8 字节序排序，逆序对为 0。`DictionaryQuery::query_stripped` 用 `headwords.index` 的 fold 序定位候选，再用此形严格比对后回 `key.index` 取记录；`Lookup` 在 `query_raw` 之外合并 StripKey 命中。排序上，大小写与查询一致的排前（`LookupResult::key_case_mismatch`：`Mr.` → `Mr` 先于 `MR`），其次键里标点空白少的排前（`key_punctuation`：`PhD` 先于 `, Ph.D.`）；共用同一份释义 blob 的别名只留一份。没声明 StripKey 的词典不走这条路径，行为不变。
  - **存量 MDX 自动补记，不需要重新导入**：源 .mdx 导入后不保留，路径也没有记录，所以无法重读头部。依据改为键序：MDX 键块按头部规则排序，导入时释义 blob 按记录顺序流式写出，所以「带来新 blob 的词条记录」按偏移排好就是原键序。`ensure_mdx_key_rules`（`query.cpp`）分别统计 strip 形与原键形的相邻逆序对，strip 形少一个数量级、且原键形至少 8 对时，记为 StripKey；大小写同理。分不出时记「不 strip」，行为同此前。它挂在启动期维护流程 `ensure_headword_index` 上（`DictionaryMaintenanceService._ensureHeadwordIndexes` → `FushiDicts.ensureHeadwordIndexes`），只对没有 flag 的词典扫一次，下一次装载引擎生效。真 G6.EJ 删掉 flag 后补记得到 `1 0`，耗时约 1.3 s。
- **[x] ② 已加自动化测试**：
  - `packages/fushi_dictionary/test/abbreviation_period_lookup_native_test.dart`：真原生引擎 + `prepareLookupText`，`Ph.D.` / `U.S.` / `e.g.` / `a.m.` / `Calif.` / `(Ph.D.)` / `“e.g.,”` 命中，`dog.` 命中 dog；结果 `searchTerm`：`dog.` → `dog`、`Calif.` → `Calif.`。
  - `packages/fushi_dictionary/test/lookup_text_test.dart`：句尾点规则与 `lookupDisplayTerm`。
  - `packages/fushi_dictionary/test/mdx_strip_key_native_test.dart`：真导入 MDX，覆盖以下几类：
    - 声明 StripKey：`Ph.D.` / `U.S. Army` / `ph.d.` 命中 `, Ph.D.` 这类键，排序与去重正确；
    - `KeyCaseSensitive="No"`：`Mr.` 时 `Mr` 先于 `MR`，`MR.` 时 `MR` 先于 `Mr`；
    - 存量词典（导入后删掉 flag）：经 `FushiDicts.ensureHeadwordIndexes` 补记为 `1 0`，重新装载后 `Ph.D.` 命中；按原键排序的对照组补记为 `0 0`，行为不变；
    - 不声明 StripKey 的对照组：仍按原键精确匹配。
  - `fushi/test/lookup/abbreviation_period_scan_test.dart`（+ `.js` harness）：node 真执行浮窗与阅读器取词脚本，Ph.D. / U.S. / e.g. / a.m. / Calif. / Mr. / dog. 带上句点，3.14 / 日文不变，连续的点只带一个。
  - BUG-1773 / 2056 / 3453 三份取词 harness 里以 `.` 收尾的夹具期望值带上该点（各自钉的空格桥接 / 撇号桥接与词首回退 / cue 缝终止语义不变）。
- **备注**：
  - **存量 MDX 迁移**：见上「存量 MDX 自动补记」。补记前及补记失败（读不了 / 只读卷）时按原键匹配，与修复前相同，不会变坏。`headwords.index` 格式未变；StripKey 词典缺 `headwords.index` 时 `query_stripped` 跳过它，照旧按原键匹配。
  - 只差 ASCII 符号（`$+<=>^`|~`）的键互相找不到（如 `C` 与 `C++`）：MDict 会删掉这些符号，`headword_fold` 却保留，按 fold 定位候选时找不到对方。
  - 词典翻阅（headword browse）的检索本就按 fold 比较，不受影响。
  - 词首回退未改：点 `Ph.D.` 的 D 仍从 D 起扫。
  - Yomitan 试转包的 a.m. 键是 `a.m.¹` / `a.m.²`（试转器把同形异义上标拼进了键）：已改试转器（仓库外），不是查询侧问题。
