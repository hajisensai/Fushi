## BUG-5700 · galgame-session-datekey-ignores-reset-hour
- **报告**：2026-12-01（PR #4717 返修时发现）
- **真实性**：✅ 真 bug（沿代码路径核对，统计日重置整点为默认 0 时不触发）。游玩会话落库的 `date_key` 取 `FushiTimeFormat.dayKey(endMs)`（日历日，`fushi/lib/src/mining/gal_hook_session_controller.dart:5894`），而学习段（含游戏 hook 字数段）写 `FushiDatabase.statDateKeyOf`（按「今日」重置整点）。重置整点不为 0 时，同一次游玩的时长（galgame_sessions）与字数（段）可能落在相邻两天；游戏统计页与游戏首页指标卡按 `StatWindow` 切，游戏详情页（`galgame_detail_page.dart:210/239/1723`）与游戏首页时间线的今天 / 昨天标签（`galgame_home_page.dart` 四处 `FushiTimeFormat.dayKey(now)`）按日历日切，凌晨到重置整点之间的游玩在不同入口归到不同的天。
- **[ ] ① 未修复** — 根本方案：会话写入改 `statDateKeyOf(endMs)`，游戏详情页与首页时间线的日键一律改走统计日（`StatWindow` / `statDateKeyOf` + `statDateKeyPlusDays`），与段同语义（日键写入时定死）。存量会话行的日键是否按重置整点重分桶属持久化改写，归第 3 批迁移。
- **[ ] ② 未加自动化测试** — 计划：`gal_hook_session_controller_test.dart` 结算用例设 `statDayResetHour` 后断言 `date_key == statDateKeyOf(endMs)`；详情页日键取统计日。
- **备注**：
