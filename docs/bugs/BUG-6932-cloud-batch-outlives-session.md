## BUG-6932 · 云机上会话已经断开，批次还照跑
- **报告**：2026-12-30（`dist_worker_watch_test`「the session gone」在两台云机上都超时，本机绿）
- **真实性**：✅ 真 bug（根因 `fushi/tool/dist_test/worker_proc.sh` `wp_work_begin`：心跳发现会话没了就给脚本发 HUP；云机的执行程序忽略 HUP，shell 对入口时就被忽略的信号设不上 `trap`，批次继续跑到底，占着检出和内存）
- **[x] ① 已修复** — 心跳改发 TERM，各 worker 脚本的 `trap … TERM INT HUP` 本来就是同一段收尾
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_worker_watch_test.dart`：同一场景在「HUP 被忽略」的环境里再跑一遍
- **备注**：
