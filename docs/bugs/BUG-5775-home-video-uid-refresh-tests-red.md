## BUG-5775 · home-video-uid-refresh-tests-red
- **报告**：2026-12-02（fix/wave4-nits3 定向测试时撞见；与该分支改动无关）
- **真实性**：✅ 真红，两台机器都红（dist_test 分类：local 与 self-linux 均 red，「real red」）。在 origin/develop（df23b8b3b6 之后）上：
  - `fushi/test/pages/home_video_first_paint_test.dart`「扫描期间 uid 流持续触发、每轮映射查询都慢于触发间隔时首屏仍会就绪」：`db.mapsCalls - callsBefore` 实际 1、期望 ≥ 3（uid 流每次变化没有重发映射加载）。
  - `fushi/test/pages/home_video_scrape_refresh_test.dart`「刮削写入后只重读变了的那几行，不整表重读映射」与「库页被盖住时刮削写入不刷新，露出来补一次」：补读计数不符，后者另报 `DatabaseWorkCancelledException(unregistered): database is closing`。
  三条都是「库页对 uid 流 / 刮削写入信号的刷新」这一条路径；根因 `file:line` 尚未定位（不在 wave4-nits3 的范围）。
- **[ ] ① 未修复** — 待定位：先确认 uid 流信号源与库页刷新订阅（`fushi/lib/src/pages/implementations/home_video_*`）在近期合并里是否换了来源 / 节流。
- **[ ] ② 未加自动化测试** — 现有三条用例即回归测试，修好后转绿即可。
- **备注**：日志 `.codex-test/dist/20261202-113933-f6a6/`（fix/wave4-nits3 worktree）。
