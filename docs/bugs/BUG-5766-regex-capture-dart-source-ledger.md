## BUG-5766 · 源码守卫拿正则捕获 Dart 源码原文（非抠值档）存量约 290 个测试文件
- **报告**：2026-12-02（来源：#4785 第四轮复审「正则取源码守卫只认 pattern 写法」，分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 测试侧缺陷，与 BUG-5760 / BUG-5762 / BUG-5764 同一类：正则扫的是带注释的原文，注释掉的代码照样被当成真实现。
  `fushi/test/build/regex_declaration_body_guard_test.dart` 改成认用途（`fushi/test/helpers/dart_source_regex_scan.dart`：
  `<re>.firstMatch / allMatches / matchAsPrefix(<text>)`，pattern 有捕获组、text 是 Dart 源码，两头按数据流追到定义）后，
  「抠值」档（锚点 `=` / `=>` / `{` / `label:` 后紧跟捕获组）已清零；其余捕获（拿正则结果断言名字列表、调用点、键名等）
  盘点出 288 个文件 501 处，冻结在 `fushi/test/build/regex_dart_source_capture_ledger.dart`。
  例：`fushi/test/models/preference_keys_guard_test.dart` 的偏好键扫描器（BUG-5762）、`fushi/test/ops/process_local_id_guard_test.dart`。
- **[ ] ① 未修复** — 方案：按目录分批改走 `fushi/test/helpers/dart_decl_ast.dart`（`DartSource.initializer` / `body` /
  `callsNamed` / `namedArgumentOf` / `namedArgumentNodes` / `nodesOf`），改完一个文件就把账本登记数改成现状（清零删行）。
- **[x] ② 已加自动化测试** — `regex_declaration_body_guard_test.dart` 的账本对账：新增文件或某文件登记数变多即红，变少也红
  （要求同步改账本），自检覆盖命名实参、`+` 拼接、变量、形参传入、for-in `.dart` 过滤、CSS / 生成文本不算。
- **备注**：不改产品代码。
