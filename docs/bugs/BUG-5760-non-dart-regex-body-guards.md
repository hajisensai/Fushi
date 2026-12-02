## BUG-5760 · 非 Dart 语料（C++/TS/Rust/pbxproj/CSS）的源码守卫仍用正则从原文抓花括号体
- **报告**：2026-12-02（来源：#4778 复审 nit「正则从原文取声明体会被前置注释诱饵骗过」的同类盘点，分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 守卫可被注释诱饵 / 注释掉的要求行骗绿（测试侧缺陷）。Dart 语料的同类写法已在本分支全部改成
  `fushi/test/helpers/dart_decl_ast.dart`（按 AST 取声明 / 语句），并由
  `fushi/test/build/regex_declaration_body_guard_test.dart` 禁止新增；该守卫的 `_nonDart` 表登记了剩下的 5 个文件，
  它们扫的不是 Dart，AST helper 用不上：
  - `fushi/test/build/linux_floating_lyric_runner_guard_test.dart:115,122`（C++ 动作表）
  - `fushi/test/build/music_plugin_sdk_sync_guard_test.dart:121`（TypeScript d.ts）
  - `fushi/test/build/tracking_plugin_sdk_sync_guard_test.dart:107,182`（Rust / TypeScript）
  - `fushi/test/dictionary/fushidicts_ios_packaging_guard_test.dart:128`（pbxproj）
  - `fushi/test/pages/popup_layout_width_columns_test.dart:150`（CSS）
  前置一段注释掉的同名块（`// interface Plugin { ... }`、`/* html, body { ... } */`）会先被 `firstMatch` 命中。
- **[ ] ① 未修复** — 方案：C++ / TS / Rust / CSS 先用 `source_mask.dart` 的等长掩码（`maskComments` /
  `maskJsComments` / CSS 版）去掉注释、再用 `methodBody(lexicon: ...)` 式的配对取块；pbxproj 走它的结构化解析。
  改完从 `_nonDart` 表里删掉对应行（守卫会提示「已不再命中」）。
- **[ ] ② 未加自动化测试** — 计划：每个文件补「注释诱饵不被认」的自检用例。
- **备注**：不改产品代码。
