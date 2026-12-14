## BUG-6078 · 删除未接管的选择性任务会移除后端原种子
- **报告**：2026-12-12（反馈 0_LUlP8ZL7，HBK-AUDIT-221）
- **真实性**：✅ 真 bug。修复前 `packages/fushi_engine/lib/media/video/download/video_download_pipeline/stage_enqueue.part.dart:192-202` 拒绝接管已有同哈希种子，但 `packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:2781-2802` 删除时用去重哈希代替后端任务 ID，导致删除失败记录时连原有种子也被移除，即使选择保留文件。
- **[x] ① 已修复** — 任务投递阶段只认已绑定的后端任务 ID。删除、暂停、恢复、任务详情与快照按同一规则认领，已越过投递阶段的历史记录仍支持哈希回退。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/download/video_download_pipeline_service_test.dart` 预置同哈希任务后选择部分文件，分别验证保留文件、同时删文件均不触动原种子。
