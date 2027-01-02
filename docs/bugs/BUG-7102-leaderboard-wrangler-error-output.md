## BUG-7102 · 部署前置核对的报错：注解只剩一行、会带出账户邮箱，诊断出错时盖掉原错误
- **报告**：2027-01-02（PR #6379 审查）
- **真实性**：✅ 真 bug，三处：`services/leaderboard/scripts/deploy_preflight.mjs` 把多行报错直接写进 `::error::`，GitHub 只认第一行；`wrangler.mjs` `formatWranglerError` 原样带出 stdout，而 wrangler 3.114 鉴权失败后会自动打一段 whoami（登录邮箱、账户名、账户 id），这份日志是公开的；`enrichSchemaError` 里诊断自己抛错时，原始的 wrangler 报错丢了。
- **[x] ① 已修复** — 注解经 `annotation()` 按 GitHub 的写法转义；`formatWranglerError` 略去 whoami 段；诊断抛错时照抛原错误，诊断的错附在后面。
- **[x] ② 已加自动化测试** — `services/leaderboard/test/wrangler_cli.test.js`、`services/leaderboard/test/deploy_preflight.test.js`。
- **备注**：`wrangler_cli.test.js` 里写死的「共 N 条未上线」改为由脚本的表列声明推出，以后加迁移不会误红。
