## BUG-6430 · 排行榜 Worker 从旧分支部署，退掉线上优化，D1 日读额度告警
- **报告**：2026-12-24（用户转来 Cloudflare 告警：D1 免费额度 500 万行 / 天已用 79%）
- **真实性**：✅ 真 bug。D1 analytics：2026-12-23 读 362.5 万行，其中 4 个小时（01 / 07 / 13 / 19 点 UTC）各 63～80 万行，正是每 6 小时一次的安装统计快照重算。
  `d1 insights` 里跑的是旧版逐条聚合 SQL（`COUNT(DISTINCT install_id)`、`GROUP BY version HAVING MAX(day)`，每条约 5.2 万行），
  而仓库的 `installStats`（`services/leaderboard/src/installs.js`）在 2026-12-15 已改成每张表只读一次（约 5.8 万行 / 次），并已上线过。
  - 根因 1：`.github/workflows/leaderboard-worker-deploy.yml` 对 `inputs.ref` 没有任何「不比线上旧」的核对。2026-12-22 18:18 UTC（run 51133943790）
    从 `deploy/leaderboard-20261223-img-cors`（`6cc82c10a6e`，基于 12-11 的部署分支）发一行 CORS，退掉了 12-15 / 12-16 两次本机部署的内容：
    安装统计读量优化、捐赠内容接口、拍板台改动。部署消息又写成 `GITHUB_SHA`（触发分支 develop 的尖端），看着像部署了 develop。
  - 根因 2：`2cd18cd54c4` 把已上线的迁移 0035 / 0036 / 0037 改号成 0036 / 0037 / 0038。D1 按文件名记账，从 develop 部署会重跑
    `ADD COLUMN content_bytes` 而失败，develop 因此部署不上去。
  - 同类旁证：2026-12-21 读 2492 万行（当天超额、接口报错）是反馈巡检的关联子查询，单次约 121 万行，已由 `5de8eec8736` 修好，与本条无关。
- **[x] ① 修复** — 迁移文件名恢复成线上记录的名字；新增部署前置门 `services/leaderboard/scripts/deploy_preflight.mjs`：线上已应用的迁移、
  线上正在跑的提交都必须包含在要部署的版本里，读不到也拒绝，有意回滚要显式勾 `allow_regress`；部署消息改写实际检出的提交。
- **[x] ② 自动化测试** — `services/leaderboard/test/deploy_preflight.test.js`（含线上已应用迁移名的核对）、`test/upgrade_0035.test.js`。
- **备注**：代码合入不等于线上恢复，要从含本修复的 develop 重新部署一次，读量才会降下来。
