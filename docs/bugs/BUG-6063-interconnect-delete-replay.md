## BUG-6063 · 互联删除部分失败后重放会误删重新导入的同键资产
- **报告**：2026-12-12（反馈 7kvpJLeLLw，HBK-AUDIT-207）
- **真实性**：✅ 真 bug。原 `fushi/lib/src/sync/sync_orchestrator/tombstones.part.dart:256-296` 整批成功才推进推送基线，一条失败就重发全部删除。`packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart:1014-1023` 只认当前 UID，已执行但回包丢失或同批其它条目失败时会删掉重加的条目。书等同形。
- **[x] ① 已修复** — 客户端按主机、操作分别持久化待确认和成功记录。首次派发前取主机时钟，重发沿用原操作及时间。主机在库锁内事务性记录回执，书和视频另查本机入库时刻。老客户端直删不变。老主机不支持回执，未确认的请求报错且禁止盲重放。
- **[x] ② 已加自动化测试** — `fushi/test/sync/interconnect_delete_push_test.dart` 同批三条，分别成功、响应丢失、未送达。主机重加后再跑两轮，验证库内容与每条调用次数。
