## BUG-6088 · 远程复习撤销断网后重试误撤更早的操作
- **报告**：2026-12-12（反馈 mbOO1zXVEu，HBK-AUDIT-210）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/pages/implementations/srs/srs_review_page.dart:1325-1339` 先 pop 再请求撤销，断网后 `fushi/lib/src/srs/srs_remote_store_client.dart:468-475` 重发失败会抛出，凭据已丢，下一次撤销指向更早的记录。
- **[x] ① 已修复** — 栈独占执行当前撤销，收到明确的成功、冲突或部分撤销结果后才按条目身份移除，再交界面重读。评分、重置和编辑的同一次撤销跨尝试复用请求 ID，主机在已有幂等缓存内重放结果，坏回包不作为成功或冲突处理。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_remote_review_test.dart` 覆盖请求未送达、两次回包丢失、编辑撤销与后续读失败。另在 `packages/fushi_engine/test/srs/srs_collection_ops_test.dart` 覆盖坏回包。
