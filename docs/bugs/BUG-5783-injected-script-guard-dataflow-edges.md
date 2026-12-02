## BUG-5783 · injected-script-guard-dataflow-edges
- **报告**：2026-12-02（PR #4796 复审 nit：注入脚本守卫对 StringBuffer / join / replaceAll 拼出来的脚本零报；修完后剩下的数据流边界登记在此）
- **真实性**：✅ 真缺口（守卫的覆盖边界，不是产品 bug；目前 fushi/lib 里没有落在这些边界上的 ruby 自判）。`test/js/dart_string_literals.mjs` 的常量折叠是按词法 + 名字做的，不做控制流 / 数据流分析，三处写法还看不见拼出来的值：
  1. **控制流里的 `StringBuffer.write`**：`emitBuffers` 把同一个缓冲区的写入按源码顺序拼成**一个**候选（「各分支都执行」），`if (v) b.write('rt'); else b.write('rp');` 拼成 `…rtrp…`，两支各自的值都不出现。
  2. **先建列表、再 `add`、最后 `join`**：`lists()` 只看列表字面量初始化，之后 `parts.add('rt')` 进去的元素不进候选。
  3. **运行期接收者上的字符串方法**：`x.replaceAll('XX', 'rt')`（`x` 是参数 / 调用结果）结果按数据处理，替换进去的字面量不与 `x` 拼起来看（接收者本身没有可折叠的值）。
- **[ ] ① 未修复** — 根本方案：把「同一个值的构造过程」从按名字的词法折叠升级成函数体内的轻量数据流：以语句为单位走函数体，`if` / `else` / `switch` 各分支各产一组候选、汇合处取并集（循环体按「0 次 / 1 次」两种），缓冲区与局部列表的 `write` / `add` / `addAll` 都是对该变量值的追加；运行期接收者的 `replaceAll` 以「占位符 + 替换值」参与拼接。候选数照旧封顶 `MAX_VARIANTS`，超了按折叠不了判红而不是截断。
- **[ ] ② 未加自动化测试** — 修时在 `test/js/reader_engine_modes.test.mjs` 的「the reader-body Dart guard judges the injected text」变异表里各补一条（if/else 分支 write、add 后 join、运行期接收者 replaceAll），并在「Dart string literals are read back…」用例里断言候选值。
- **备注**：PR #4796 复审 nit 4（StringBuffer / join / replaceAll）的主体已修：同一缓冲区的写入、列表字面量 `join`、字面量接收者的 `replaceAll` 都按值折叠，值位置折叠不了判红。分支 fix/wave4-nits3。
- **备注（第三轮复审）**：复审实测的同类漏网已全部按「值位置」判据修掉、不在本条边界内：`StringBuffer('…')` 构造器的初始内容（逐句 / 级联 write）、`writeAll(kNamedList)`、常量名作接收者的字符串方法（`kTpl.replaceAll(…)`）、`switch` 表达式分支，以及字面量 / 可追名字接收者上的 `toString` / `substring` / `padLeft`、`[…].first` / `elementAt`、`kMap['k']` 取值、扩展方法（取「接收者或运行期值」两种候选）。本条只剩上面三处需要数据流分析的边界。
