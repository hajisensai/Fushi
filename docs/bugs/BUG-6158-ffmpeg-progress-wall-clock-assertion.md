## BUG-6158 · 持续上报进度的模拟抽取偶发耗时断言失败
- **报告**：2026-12-14。[第 4 号分片](https://github.com/hajisensai/Fushi/runs/151191425128) 的 test/utils/desktop_audio_clipper_test.dart 在 cb45b0dd4e 上实测 595840 微秒，低于断言要求的 600 毫秒。
- **真实性**：✅ 已核实。fushi/test/utils/desktop_audio_clipper_test.dart:1434–1462 以异步延时驱动进度，又按另一只 Stopwatch 的总耗时推断卡死判据是否生效。可以确认计时断言失败，不能据此断定真实抽取中断。本批未改动这段用例。
- [ ] ① 用可控时钟验证进度推进与停滞，不放宽超时语义。
- [ ] ② 覆盖总时长超过阈值但持续推进和进度停滞两种轨迹。
