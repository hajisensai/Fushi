## BUG-5833 · git_entry_env_test 用正则抠 Dart 源码 40 处
- **报告**：2026-12-04（用户：#4830 终审第 4 条，集成方登记）
- **真实性**：✅ 真问题。`fushi/test/tools/git_entry_env_test.dart` 有 40 处拿正则捕获**已证明是 Dart 源码**的原文（`dart_source_regex_scan.dart` 判 `proven`，行号 3047、3075、3086、3109、3130、3304、3633…6831，以 #4830 合入时的实测为准），另 1 处（2272）来源判不了、按 Dart 算。正则扫的是带注释的原文，注释掉的代码照样被当成真实现，与 BUG-5766 是同一类问题。账本 `fushi/test/build/regex_dart_source_capture_ledger.dart` 里这个文件的登记数在 #4848（git 包装登记面按语言分流）合入时从 23 升到 41，净增 18 处来自 #4848。
- **根本方案**：把这些 git 调用点 / 包装 / 参数表的识别改成走语法树查询（`fushi/test/helpers/dart_decl_ast.dart` 一族，必要时按 analyzer 解析结果按元素身份认），不再从 Dart 原文用正则抠名字、参数表与调用点；非 Dart 语言（PowerShell / Python / JS / Rust 等）的正则不在此列（判据判它们非 Dart，不进账本）。**结束条件：账本里 `test/tools/git_entry_env_test.dart` 清零、删掉这一行。** 改的过程中登记数只减不增（守卫 `regex_declaration_body_guard_test.dart` 与 history-guard 的 `regex-ledger-monotonic` job 钉住）。
- **[ ] ① 未修复** —
- **[ ] ② 未加自动化测试** — 现有守卫即回归测试：清零后账本删行，再出现即红。
- **备注**：登记于 #4830 终审。
