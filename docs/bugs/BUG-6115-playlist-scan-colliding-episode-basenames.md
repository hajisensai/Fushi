## BUG-6115 · 视频清单重扫漏掉跨目录的同名集或解绑错误
- **报告**：2026-12-12（审查反馈 xhstFhaioq，HBK-AUDIT-245）
- **真实性**：✅ 真 bug（静态代码路径）。`packages/fushi_engine/lib/media/video/video_library_intake.dart:461-488,507-517` 修前按文件基名集合对账，丢掉首导时已用路径区分的 S1/01.mkv 与 S2/01.mkv。重扫新增第二集会跳过，移除任意一集时也保留两集。
- **[x] ① 已修复** — 按归一路径匹配、实际 uid 增删。剩余一对一的同名成员允许经准入层验证搬迁证据，旧条目保留播放进度。只有清单、两边均无文件时保留原有改目录幂等行为。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/video_library_intake_test.dart`，跨季同名、重复路径、仅留其中一集、重加及带后缀 uid 搬迁与进度留存。
