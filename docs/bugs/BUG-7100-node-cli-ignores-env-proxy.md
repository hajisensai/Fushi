## BUG-7100 · 需要代理的环境里，拍板台等命令行脚本不走代理，报 401
- **报告**：2027-01-02（issue #6338；外部 PR #6380 的返修）
- **真实性**：✅ 真 bug。根因：Node 自带 `fetch` 默认不读 `HTTPS_PROXY` / `HTTP_PROXY`，要启动时带 `--use-env-proxy` 才读；`services/leaderboard/scripts/decisions.mjs`（`httpBackend`）、`sched_health.mjs`（`throughApi`）、`srs_content_pull.mjs`、`srs_donation_feed.mjs`、`triggers_in_sync.mjs`、`deploy_preflight.mjs` 与 `tool/claude_usage_upload.mjs` 都直接 `fetch`。wrangler 认这两个变量，但不认 `ALL_PROXY` 和省略协议的写法。PR #6380 自带的两条测试在 Node 24 上红：Node 24 对 `http://` 目标也发 CONNECT，测试里的假代理把所有 CONNECT 都接到 TLS 端口。
- **[x] ① 已修复** — 新增 `tool/env_proxy.mjs`：`runCli` 是这些脚本唯一的入口，环境里有代理就规整变量、带 `--use-env-proxy` 重启一次自己；代理传输全用 Node 内置实现，去掉 PR 里约 250 行自写的代理传输（缺 User-Agent、目标是 IP 时证书名不对都出在那里）。wrangler 子进程的环境在 `services/leaderboard/scripts/wrangler.mjs` 一处规整。`HTTPS_PROXY` 指着 socks 时报中文错误。
- **[x] ② 已加自动化测试** — `services/leaderboard/test/env_proxy.test.js`（真代理端到端、wrangler 环境、入口守卫、安装脚本带齐模块）。
- **备注**：需要 Node 22.21+ 或 24.5+，更旧的版本在设了代理时报错要求升级。只在 GitHub 托管机上跑的三个脚本（`bug_feedback_sync` / `feedback_link` / `publish_official_manifest`）没有代理环境，登记在守卫的 `CI_ONLY` 里。没在真实云端会话里复测。
