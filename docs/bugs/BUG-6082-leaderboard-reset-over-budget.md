## BUG-6082 · 排行榜大书架重置超过每日限额，换机接管无法推进
- **报告**：2026-12-12（审查反馈 VevB7cXmt1）
- **真实性**：✅ 真 bug。修前 `services/leaderboard/src/shelf.js:513-546` 把全部旧架一次计费，3000 部即使全未读也至少要 21016 行，超过 `services/leaderboard/src/ratelimit.js:18` 的每日 20000 行，次日仍然无法提交。
- **[x] ① 已修复** — 整批超过一整天的额度时，按 MAX_REMOVE 分批清理。旧行、计分和上传权共用同一版本检查与事务，已提交清理时返回 reset_progress。客户端丢弃旧映射并继续 reset，后续不重复接管。限流时可跨日续传，最后才确认新架首批和每日字数。清理期间公开书架逐批缩小。
- **[x] ② 已加自动化测试** — `services/leaderboard/test/shelf.test.js` 在默认限额下模拟 3000 部旧书架跨日换机，核对接管、行数、读者数、周期与计分。`packages/fushi_engine/test/leaderboard/leaderboard_sync_test.dart` 覆盖限流后的断点序列化与继续重置。
