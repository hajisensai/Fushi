## BUG-6103 · EPUB 按字数跳转丢失段内落点，末尾 1% 跳到章末
- **报告**：2026-12-12（反馈 0C6eEZUphy，HBK-AUDIT-229）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart:1832–1852`（修前）把用户输入的字数换成分数交给引擎。`fushi/assets/reader_engine/core.js:589–597,645–658` 按文本节点定位，且三种模式均用 ≥0.99 表示后退到上一章末尾。
- **[x] ① 已修复** — 按整数计算章内学习单位偏移，同章走 restoreToCharOffset，跨章把字符锚和备用分数一起传给原子恢复。歌词进度跳转同样使用整数。全书末字之后和无正文位置仍按分数落点，后退跨章的语义不变。
- **[x] ② 已加自动化测试** — `fushi/test/reader/reader_pure_logic_test.dart` 覆盖长章的中点、99000/100000、末字与越界。`fushi/test/pages/chapter_jump_double_jump_atomic_chain_test.dart` 检查同章与跨章两条链。
- **备注**：三种模式的设备落点待复核。
