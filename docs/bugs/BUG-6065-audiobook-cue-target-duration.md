## BUG-6065 · 有声书跨轨跳句和试听被旧轨时长截断
- **报告**：2026-12-12（反馈 UL0pwMcip_）
- **真实性**：✅ 真 bug（代码路径确认）。fushi/lib/src/media/audiobook/audiobook_controller.dart:2012 的句子定位原来使用播放中音轨的时长。A 长 2 秒时跳 B 的 45 秒句，传给播放器的偏移被截成了 2 秒。
- **[x] ① 已修复** — 跳句、试听与来源还原按文件索引共用 _decodedFileDuration，尚未解码的目标不借用旧轨时长。
- **[x] ② 已加自动化测试** — fushi/test/media/audiobook/audiobook_controller_seek_test.dart 覆盖长轨解码前后分别从短轨跳句、试听。
- **备注**：真机复测待补。
