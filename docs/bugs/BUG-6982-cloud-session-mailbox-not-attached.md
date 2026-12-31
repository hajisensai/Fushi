## BUG-6982 · 云端会话没挂信箱仓库时悄悄退回本机，机器池一台都用不上
- **报告**：2026-12-31（用户：「为什么没连上」「根本性修复问题」）
- **真实性**：✅ 真 bug，当场复现。会话开始时只挂了 Fushi，`git ls-remote` 转交信箱报 `could not read Username`；`tool/cloud_session/session.mjs` 的 `usable` 用空 `catch` 吞掉原因，只往日志写一句「check repository access」，启动信息只有 `Cloud pools: none (local only)`。结果 12 个子代理的测试全挤在 4 核会话机上，排队预计最长 6 小时。用 `add_repo` 挂上信箱并重跑启动脚本后变成 `Cloud pools: shared`，开发机随即受理了作业。
- **[x] ① 已修复** — 信箱读不到时把原因分成没有权限、超时、其它，写进会话的启动信息；Claude 云端会话没有权限时，直接给出要挂的仓库和重跑命令，由会话自己接上。信息里只有 `owner/repo`，不带地址里的凭据。
- **[x] ② 已加自动化测试** — `tool/claude_hooks/cloud_session.test.mjs`：原因分类与提示内容；真实启动脚本在信箱读不到时给出提示，信箱可读后用空输入重跑同一脚本变为 `shared`。
- **备注**：`Cloud pools: shared` 只代表信箱可读。只挂了只读权限时，要到提交作业才会报错，所以提示里写明 `access: push`。
