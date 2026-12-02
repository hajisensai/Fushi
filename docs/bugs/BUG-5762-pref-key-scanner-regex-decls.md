## BUG-5762 · 偏好键守卫的 DynamicPrefKeyScanner 仍用正则从 Dart 源码取 String 声明的初值 / 箭头体
- **报告**：2026-12-02（来源：#4785 复审「正则从原文取 Dart 声明初值 / 箭头体」同类盘点，分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 测试侧缺陷。`fushi/test/models/preference_keys_guard_test.dart:649`（`_arrowBuilder`：
  `String x(...) => ([^;]+);`）、`:852`（`_localStringNamed`：`String name = ([^;]+);`）、`:659`（`_hole`：
  `\$\{([^}]*)\}` 拆插值）是一个全库扫描器（`DynamicPrefKeyScanner`，约 250 行）按正则解析 lib 下 Dart 源码、
  还原动态拼出的偏好键。它扫的是 `maskComments` 之后的文本（`:192,295,362,528`），注释诱饵骗不过它；剩下的风险
  是 `[^;]+` 在初值 / 箭头体里含分号（字符串字面量、闭包）时截早，`[^}]*` 在插值里嵌套花括号时截早——
  截早只会让某条动态键还原失败、被当成「无法静态确认」上报，不会把违规放过去，但会产生误报 / 漏报边界。
  `fushi/test/build/regex_declaration_body_guard_test.dart` 的 `_nonDart` 表按「文件 → 正则」逐条登记前两条，
  理由写明指向本 BUG（第三条 `\$\{` 是字符串插值、不是声明体，第三轮复审后的判据不再把它算作「抓体」，但它同属
  这个扫描器，AST 化时一并换掉）。
- **[ ] ① 未修复** — 方案：`DynamicPrefKeyScanner` 改为对每个文件 `parseString` 一次，按 AST 取
  `VariableDeclaration.initializer` / `ExpressionFunctionBody.expression` / `StringInterpolation.elements`，
  删掉这三条正则；改完从 `_nonDart` 表里删掉对应行（守卫会提示「已不再命中」）。整个扫描器要换数据结构
  （按文本偏移 → 按 AST 节点），不是改几行，单独做。
- **[ ] ② 未加自动化测试** — 计划：扫描器自检补「初值字符串里含分号」「插值里嵌套花括号」两个用例。
- **备注**：不改产品代码。
