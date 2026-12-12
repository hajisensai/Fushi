## BUG-6068 · 离线设备晚发布的删除被其它资产的复核时间永久压制
- **报告**：2026-12-12（反馈 HGGnfbJlso，HBK-AUDIT-208）
- **真实性**：✅ 真 bug。原 `fushi/lib/src/sync/sync_orchestrator.dart:1752-1778` 以整个通道最大 deletedAt 为复核依据，`fushi/lib/src/sync/deletion_prompt.dart:491-499` 推进标量后，离线设备之前删除、后来才发布的另一条资产被当成旧闻。BUG-1934 的完整扫描检查覆盖不了尚未发布的变更。
- **[x] ① 已修复** — 复核按通道、资产类型、键记版本，整批合并保留来源，已确认的同版本不再弹，过期窗口不能倒退记录。旧标量只作升级前复核历史下限。
- **[x] ② 已加自动化测试** — `fushi/test/sync/deletion_tombstone_partial_read_test.dart` 先复核 Y，再看到更早删除的 X，复核 X 后只接收更高版本，倒序提交不回退。
