## BUG-6785 · 子代理前台轮询自己的日志：代理定义教分片等，停轮钩子也在等，两套规则打架
- **报告**：2026-12-25（用户「子代理一次只发一条命令、反复轮询」，要求改机制）
- **真实性**：✅ 真 bug。36 小时会话记录里子代理前台轮询 3436 次、约 185 小时，2867 次是等自己日志里的 `exit=` 行。根因是 `.claude/agents/{architect,general,reviewer,worker}.md`「省轮次」教 `timeout 240 bash -c "until grep …"` 一片一片地等、满 15 分钟交回，而用户级停轮钩子 `subagent_hold_stop.mjs`（SubagentStop）本来就会替子代理等后台命令；同一件事两处各写一份，没有东西保证一致。另查出停轮钩子两处缺口：① 命令在子代理说完「等它」之前就结束时，它已不在 `background_tasks` 里，钩子放行，子代理带着没读的结果结束；② 带 schema 的 workflow 代理交完 `StructuredOutput` 后已经结束，钩子仍白等 150～270 秒（3 例）。
- **[x] ① 已修复** — `tool/claude_hooks/foreground_wait.mjs` 按命令段判定前台等待，`subagent_wait_slice.mjs` 对子代理一律拒绝并说明做法；停轮钩子收进仓库，与拒绝轮询的钩子由同一个 `--install` 一起装（并设 `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`，默认 8 次约 36 分钟就放走）；补上两处缺口；代理定义、CLAUDE.md、fast-workflow.md 改成「放后台、结束本轮」。
- **[x] ② 已增加自动化测试** — `tool/claude_hooks/foreground_wait.test.mjs`（真实命令样本的正负例）、`subagent_hold_stop.test.mjs`（两处缺口）、`subagent_wait_slice.test.mjs`（拒绝与安装）、`subagent_config.test.mjs`「never teach a foreground wait」（用同一个判定扫全部代理定义，教人轮询就红）。
- **备注**：已装的副本要重跑 `node tool/claude_hooks/subagent_wait_slice.mjs --install`。写进脚本文件再 `bash 脚本` 的轮询从命令文本看不出来，不拦。
