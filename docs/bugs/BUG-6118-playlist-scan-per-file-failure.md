## BUG-6118 · 视频清单不可读会中断后续清单和光盘导入
- **报告**：2026-12-12（审查反馈 uU965mwm9V，HBK-AUDIT-246）
- **真实性**：✅ 真 bug（静态代码路径）。`packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart:2429-2459,4355-4369,4457-4465` 修前清单循环缺少单项失败边界，枚举后文件消失会跳出整轮导入，已完成的清单未返回计数，后续清单及光盘跳过。
- **[x] ① 已修复** — 每份清单独立捕获运行异常，保留换库取消传播，汇总成功数量及失败路径，计入 HLS 入库失败，继续后续批次。
- **[x] ② 已加自动化测试** — `fushi/test/media/source_library/source_library_scanner_video_import_test.dart`，有效、缺失、有效三份清单加合成 DVD，断言三个合集、六个视频、持久化计数与失败路径。
