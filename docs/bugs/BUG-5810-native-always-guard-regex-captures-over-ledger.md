## BUG-5810 · native-always-guard-regex-captures-over-ledger
- **报告**：2026-12-03（PR #4679 合流 develop 后的定向测试）
- **真实性**：✅ 真问题。`fushi/test/build/regex_declaration_body_guard_test.dart` 合流后判红：`test/build/native_always_no_fallback_guard_test.dart 对 Dart 源码原文的正则捕获 8 → 36`。develop 的账本（`fushi/test/build/regex_dart_source_capture_ledger.dart:25`，BUG-5766）按 develop 版的守卫冻结在 8；本分支（arch/lookup-document）给这个守卫加的规则 4 数据流 / 按库判 `ArgumentError`（`_Carriers`、`_ArgumentErrorEscape`、`_FlowScope`、`_Parsed._collect` 的处理块 / 类头扫描等）都是在掩码后的源码上跑带捕获组的正则，扫描器（`test/helpers/dart_source_regex_scan.dart`）逐处判为「对 Dart 源码原文的捕获」，共 36 处（各处行号用 `dartSourceRegexCaptures` 能列出来）。
- **根因**：守卫的结构层（`_Parsed`：`try` / 处理块 / 声明单元 / 类范围）建在「掩码文本 + 括号配对 + 正则」上，规则 4 的数据流沿用了这层。develop 同期把守卫的类型测试、可空出口、超类型子句改成读语法树（`_Parsed.ast`），两边的基础设施不一致；账本只减不增，不能靠调高登记数过关。
- **根本方案**：把 `_Parsed` 的结构层整体换成语法树（`TryStatement` / `CatchClause` / `ClassDeclaration` / `MethodDeclaration` / `FunctionExpression`），处理块范围、异常变量、`on` 类型、构造点、调用、赋值都从节点取；`_FlowScope` / `_Carriers` / `_ArgumentErrorEscape` 改成在节点上走控制流与数据流。下标仍与源码一致，现有自检与变异用例全部保留作回归。波及整份守卫（约 7000 行），超出本轮复审范围，等拍板定时机。
- **[ ] ① 未修复** — 账本不调高；守卫 `regex_declaration_body_guard_test` 在本分支上为此保持红，直到按上面的方案改完。
- **[ ] ② 未加自动化测试** — 守卫本身就是测试：改完后账本里这一行回到 ≤ 8（或删掉）。
- **备注**：同一条守卫在 develop 上另有 4 个文件超账（与本分支无关），见 BUG-5811。
