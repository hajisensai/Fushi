## BUG-5762 · 偏好键守卫的 DynamicPrefKeyScanner 仍用正则从 Dart 源码取 String 声明的初值 / 箭头体
- **报告**：2026-12-02（来源：#4785 复审「正则从原文取 Dart 声明初值 / 箭头体」同类盘点，分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 测试侧缺陷。`fushi/test/models/preference_keys_guard_test.dart` 里的 `DynamicPrefKeyScanner`（约 250 行）
  与三个顶层提取函数按正则解析 lib 下 Dart 源码：`_arrowBuilder`（`String x(...) => ([^;]+);`）、`_blockBuilder`
  （`{ return ([^;]+); }`）、`_localStringNamed`（`String name = ([^;]+);`）、`_hole`（`\$\{([^}]*)\}` 拆插值），以及
  `literalCallPattern` / `namedCallPattern` / `constPattern`。`[^;]+` 在初值 / 箭头体里含分号（字符串字面量、闭包）
  时截早，`[^}]*` 在插值里嵌套花括号时截早；文本扫描还会把字符串里的同形文本当成声明（`web_ui.dart` 内嵌 JS 的
  `const LANG = '…'` 被当成 Dart 常量）。第四轮复审还发现：`regex_declaration_body_guard_test.dart` 的新判据看不到
  经构造器 `this._masked` 存进字段的源码，这几处一度处在守卫看不见的状态（`_nonDart` 表删掉后既没登记也不计数）。
- **[x] ① 已修复** — 扫描逻辑搬到 `fushi/test/helpers/pref_key_source_scan.dart`，全部按 `parseString` 的 AST 取：
  调用点第一参、`const` 字符串声明（`VariableDeclarationList.isConst`）、键构造函数（返回类型 `String`、箭头体或
  单条 `return` 的表达式）、局部 `String x = …` 的初值、插值字面量的 `InterpolationString` / `InterpolationExpression`，
  删掉上述正则。对 lib 全树（5104 个文件）新旧实现逐项对比：39 个动态键模式、全部字面量键与命名常量键完全一致；
  `const` 字符串常量只少了内嵌 JS 里的两条误认、多了一条 raw 字符串常量。扫描器构造时只留常量与键构造函数体的
  源码，`patterns()` 逐文件重新解析，不同时持有几千个 AST。同轮修了守卫判据的构造器字段数据流
  （`fushi/test/helpers/dart_source_regex_scan.dart`），`preference_keys_guard_test.dart` 现在对 Dart 源码的正则捕获为 0，
  已从 `regex_dart_source_capture_ledger.dart` 删除。
- **[x] ② 已加自动化测试** — `preference_keys_guard_test.dart` 的动态键自检补了「箭头体初值里含分号」（`semi_*_tail`）、
  「局部变量初值里含分号」（`loc_*_x`）、「插值里嵌套花括号的闭包」（`brace_*_suffix`）三个用例，旧正则实现在这三处
  都会截早；`regex_declaration_body_guard_test.dart` 自检补「构造器字段」正例，守卫对 `this._src` 字段的抠值判中。
- **备注**：不改产品代码。
