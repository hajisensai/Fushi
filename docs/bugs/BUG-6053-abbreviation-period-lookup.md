## BUG-6053 · 点式缩写（Ph.D. / U.S. / e.g.）查不到：句尾缩写点被当句号剥掉
- **报告**：2026-12-12（用户：查「Ph.D.」什么都查不到，ジーニアス英和辞典 第6版 的 MDX 与 Yomitan 试转包都这样；两本词典里都有 Ph.D. 的词条）
- **真实性**：✅ 真 bug，两层，都在查询侧：
  1. 查询串清洗 `packages/fushi_dictionary/lib/src/lookup/lookup_text.dart` 修前 :54 `s.replaceAll(lookupEdgePunctuationRegex, '')`（正则 :19 `^[\p{P}\p{S}]+|[\p{P}\p{S}]+$`）把句尾的 `.` 一律当句号剥掉。它是 app（`dictionary_lookup_service.dart:739`）、对端远程查词（`host_remote_lookup_service.part.dart:770`）与无头服务端（`dictionary_host.dart:308`）共用的唯一入口 `prepareLookupText`，搜索框输入、字幕 / 剪贴板查词（取到句末）都经它：`Ph.D.` 进引擎时已是 `Ph.D`，引擎 `scan_candidates`（`lookup.cpp:282`）只会往短里生成 `Ph.D` / `Ph.` / `Ph`，词头 `Ph.D.` 永远不在候选里。真引擎实测（Yomitan 试转包）：原串 `Ph.D.` → 命中 `Ph.D.`；清洗后 `Ph.D` → 只有 `p.` / `Ph`。`U.S.` / `e.g.` 同病（`e.g.` 在 MDX 版里也是这样丢的）。
  2. 取词脚本（正文 / 弹窗 / 浏览器扩展的 Shift 悬停、点词）：`.` 在 `scanDelimiters` 里（`fushi/assets/popup/selection.js:24`、`fushi/assets/reader_engine/selection.js:1587`），前向扫描修前在 `selection.js:799` / `reader_engine/selection.js:3245` 一撞上就 break，点 `Ph.D.` 的 P 喂给引擎的只有 `Ph`。
- **[x] ① 已修复**：
  - `lookup_text.dart` 新增 `_stripEdgePunctuation`：首尾标点照旧剥，但收尾的**点式缩写**（末一个词里已有夹在两个拉丁 / 希腊 / 西里尔字母之间的点：`Ph.D.` / `U.S.` / `e.g.` / `a.m.` / `т.д.`）保留紧贴的那一个 `.`。只有一段的 `dog.` / `Mr.` / `etc.` 分不出缩写点与句号，照旧剥（不让句末的词都带着点进查询串、缓存键与历史）。句首分支不变，`leadingPunctuationStripUnits` 的坐标不受影响。
  - 两份取词脚本（`popup/selection.js` 及其两份逐字节镜像、`reader_engine/selection.js`）加同一判据 `abbreviationPeriodAt`：两侧都是空格分词类字母的 `.` 接着扫（`Ph.D`），收尾的点式缩写点扫进来后停下（不粘下一句），其余 `.` 仍是终点。
- **[x] ② 已加自动化测试**：
  - `packages/fushi_dictionary/test/abbreviation_period_lookup_native_test.dart`「abbreviation period: 句尾带点的缩写词头经清洗后仍能查到」：真原生引擎 + `prepareLookupText`，`Ph.D.` / `U.S.` / `e.g.` / `a.m.` / `(Ph.D.)` / `“e.g.,”` 命中，`dog.` 仍命中 dog。
  - `packages/fushi_dictionary/test/lookup_text_test.dart`「abbreviation period: 收尾的点式缩写保留紧贴的那一个 .」。
  - `fushi/test/lookup/abbreviation_period_scan_test.dart`（+ `.js` harness）：node 真执行浮窗 selection.js 与阅读器注入脚本的 `selectFromPosition`，点 Ph.D. / U.S. / e.g. / a.m. 扫出带点的缩写；dog. / Mr. / 3.14 / 日文行为不变。
- **备注**：
  - **未修（另一层，词典数据）**：G6.EJ 的 MDX 里 Ph.D. 只以 `, Ph.D.` 与 `PhD, Ph.D.` 两个键出现（U.S. 同样只有 `, U.S.` 与 `US, U.S.`；以 `, ` 开头的键共 5246 个不同值，其中约 3000 个没有去掉前缀的同名键）。MDX 头声明 `Stripkey="Yes"`，MDict 比较键时忽略标点空白所以能命中；Fushi 引擎按原键精确匹配、不实现 Stripkey，所以 MDX 版查 `Ph.D.` 修后仍只命中 `Ph.` / `Ph`（`e.g.` 修后可命中）。要修得在 MDX 导入或查询侧实现 Stripkey 语义（原生改动），或修正转换出的键。
  - 只有一段、且词典只收带点写法的缩写（Yomitan 试转包里的 `Calif.` / `Col.` / `Eng.` 这类，192 个键）仍查不到；`Mr.` / `Ltd.` / `etc.` 在该词典里有不带点的同名键，不受影响。
  - Yomitan 试转包的 a.m. 键是 `a.m.¹` / `a.m.²`（转换器把同形异义序号拼进了键），`a.m.` 查不到属于转换数据问题，不是查询侧。
  - 词首回退未改：点 `Ph.D.` 的 D 仍从 D 起扫。
