## BUG-6220 · 游戏制卡动图忽略清晰度档
- **报告**：2026-12-16（用户：反馈 j9r0jQLZIQ）
- **真实性**：✅ 真 bug，gal_hook_mining_coordinator.dart:664 调用采样器遗漏压缩档，固定使用默认 480px 和 8fps。
- **[x] ① 已修复** — 接入档位，增加原分辨率开关，编码降级按格式限帧并保留输入时钟。
- **[x] ② 已加自动化测试** — mining_animated_format_test.dart、card_media_schema_test.dart。
- **备注**：未在真实游戏中验收。
