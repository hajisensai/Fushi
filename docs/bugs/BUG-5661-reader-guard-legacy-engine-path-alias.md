## BUG-5661 · 阅读器源码守卫仍按已搬走的 Dart 路径读引擎 JS
- **报告**：2026-12-01（架构重构 reader-engine-bridge 遗留项，agent 自报）
- **真实性**：✅ 真遗留。阅读器引擎 JS 已搬进 `fushi/assets/reader_engine/*.js`，但约 80 个源码守卫仍以旧 Dart 文件路径（含已删的 `reader_visual_novel_scripts.dart`、`reader_page_turn_script.dart` 等）为键，经 `fushi/test/helpers/reader_source_corpus.dart:10` 的 `kReaderEngineJsHomes` 别名表把引擎文件拼回「旧文件语料」再断言。别名表是迁移期的兼容层：守卫语义仍绑在不存在的文件上，新守卫照抄旧路径就会继续扩散这层间接。
- **[ ] ① 未修复** — 根本解：守卫逐个改为直接读所断言的引擎文件（`readerEngineFile('<name>')`，或按 mode `readerEngineModeJs`），全部迁完后删除 `kReaderEngineJsHomes` 与 `readReaderSourceCorpus` 的 JS 拼接分支。
- **[ ] ② 未加自动化测试** — 迁完后加守卫：`fushi/test` 内不得再出现指向已删 `lib/src/reader/*_script(s).dart` 的路径字面量。
- **备注**：不影响产物行为，只影响守卫可读性与真空通过风险（负向断言读错文件）。
