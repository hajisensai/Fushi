## BUG-6248 · 同一账号多个配置上传的每日字数互相覆盖
- **报告**：2026-12-21（反馈 uulWhU5kJ2）
- **真实性**：✅ 真 bug。services/leaderboard/src/shelf.js:3–5 按账号重置并按日期覆盖写，原 fushi/lib/src/leaderboard/leaderboard_service.dart:148 与 packages/fushi_server/lib/src/commands/leaderboard_commands.dart:593 却各自只组装单配置的书架，切换配置后会互相覆盖。
- **[x] ① 已修复** — 两个宿主统一经 buildAccountShelf 汇总同服务地址、同账号且已同意公开并启用上传的本机配置。学习段已按全局 uid 唯一，legacy 只归一个配置，各配置只读一次。保留服务端单上传设备限制。
- **[x] ② 已加自动化测试** — fushi/test/leaderboard/local_shelf_test.dart 验证两个配置产出一致总数，排除已删除、未同意、已停用、不同服务地址和其他账号的配置。
- **备注**：设备之间通过已有学习统计同步收敛，不合并不同设备尚未同步的数据。
