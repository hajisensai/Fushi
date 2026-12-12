## BUG-6085 · 排行榜同一作品补发失败后长期漏算读完和时长
- **报告**：2026-12-12（审查反馈 GdC-qj2bPS）
- **真实性**：✅ 真 bug。修前 `packages/fushi_engine/lib/leaderboard/leaderboard_sync.dart:815-817,854-891` 在逐批覆盖成功时记入真实哈希，整组补发异常时未标记待重传，`fushi/lib/src/leaderboard/leaderboard_service.dart:648-659` 会保存这个不完整断点。重启后分批状态已丢失，成员哈希又没变，服务端只保留最后一批。
- **[x] ① 已修复** — 每批确认后立即找出已分散的作品，将该组所有成员的哈希置空。下一次网络操作失败时，断点携带重传要求，整组确认成功才恢复各成员哈希。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/leaderboard/leaderboard_sync_test.dart` 模拟已读 A 和未读 B 命中同一作品，整组补发失败后序列化恢复，验证下次上传两条、已读状态和时长，再次同步无重复请求。
