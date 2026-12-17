## BUG-6062 · 复习页重置后撤销可能撤掉另一设备的评分
- **报告**：2026-12-12（反馈 1swWcTsq09，HBK-AUDIT-209）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/pages/implementations/srs/srs_review_page.dart:1463-1467` 在重置之后另读卡片最后一条日志，`packages/fushi_engine/lib/srs/srs_db_store.dart:5499-5503` 的写锁只保护重置。另一台设备此时作答，另读会把新评分写进撤销栈。`native/fushi_fsrs/src/store/gen4/cmd/writes_intent.rs:1021-1026` 核对最新日志时也会通过。
- **[x] ① 已修复** — 单卡重置直接交回内核这次写下的日志 ID，未写入时返回 null。远程新增 resetCardWithReceipt，既有 resetCard 的空回包保持兼容。新客户端遇到不支持回执的主机会在写入前拒绝，避免猜测撤销目标。撤销重置不扣减本次复习数。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_remote_review_test.dart` 在重置写入后、回包前插入主机评分，确认撤销被阻止且另一台设备的记录仍有效。线格式金样在 `packages/fushi_engine/test/srs/srs_collection_ops_test.dart`。
