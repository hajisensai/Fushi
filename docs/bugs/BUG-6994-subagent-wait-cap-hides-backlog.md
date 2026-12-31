## BUG-6994 · subagent-wait-cap-hides-backlog
- **报告**：2026-12-31（用户：「哪有10分钟自动放弃的说法。这么多任务排队，不会直接开机器吗」）
- **真实性**：✅ 真 bug。`tool/claude_hooks/subagent_wait_slice.mjs` 与 `require_heavy_lease.mjs` 给子代理的每条重活自动加 `--wait-max-min=10`：满 10 分钟就离队，积压跟着消失，重排又从零算。一个云端会话半小时内放弃了 55 次，期间只叫出一台云机。上限的理由（子代理等太久会重写缓存）在 2026-12-25 改成停轮钩子安静等到命令结束后已不成立。
- **[x] ① 已修复** — 两个钩子都不再加上限，子代理和主会话一样排到放行；手写的 `--wait-max-min` 仍然有效。
- **[x] ② 自动化测试** — `tool/claude_hooks/subagent_wait_slice.test.mjs`、`require_heavy_lease.test.mjs`：子代理的重活命令不带等待上限。
- **备注**：各机器装在 `~/.claude/hooks/` 的副本要重跑 `node tool/claude_hooks/subagent_wait_slice.mjs --install`。
