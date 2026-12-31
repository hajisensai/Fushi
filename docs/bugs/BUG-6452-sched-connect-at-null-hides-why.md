## BUG-6452 · 调度器测试偶发连不上本机回环的守护进程，`schedConnectAt` 只返回 null、不说原因
- **报告**：2026-12-24（做 BUG-6441 时本机跑 `sched_daemon_test.dart` 撞到，只出现过一次）
- **真实性**：⚠️ 现象属实，根因未查明。`sched_daemon_test.dart` 的「other machines take work only from the shared daemon」组两条同一轮红：`a private daemon probes no other machine and gives none a job...`（3753 行）和 `a private checkout's client hands a job that may go elsewhere to the shared daemon...`（3900 行），都是 `Null check operator used on a null value`，即 `(await schedConnectAt(...))!` 拿到 null。两条从开始到失败分别只有 55 ms 和 94 ms，所以不是连接（3 秒）或 hello（15 秒）超时，只剩：读不到 endpoint 文件、连接当场失败、连上后被断开、被守护进程拒绝。分不清是哪种，因为 `fushi/tool/sched/sched_client.dart` 的 `schedConnectAt` 只取 `_hello(...)` 的 `.client`，把 `problem` / `older` / `newer` 都丢了。
  - 现场：2026-12-24 23:21 起的一轮，提交 `80d21543946`（代数 64，未发布），本机 Windows 96 条里红 2 条，同一轮 self-mac 96 条全绿；换基线后（`98b44e990f3`）本机 97 条全绿。
  - 日志：worktree `linux-machine-speedup-4ebafe` 下 `.codex-test/dist/20261224-232101-66d8/batch-1.local.jsonl` 与同名 `.stderr.log`（worktree 清理后就没了，关键内容已抄在上面）。
- **[ ] ① 历史掉线原因待复现** — 已补齐诊断。指定端点的 `schedConnectAt` 连接失败时抛出 `SchedFailed`，区分文件读取、端口连接、握手超时、提前断线、回复无效、拒绝和版本不兼容。普通状态探测仍可返回 null。没有增加重试或放宽断言；12 月 24 日那次是哪一类仍无从认定。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_daemon_test.dart` 覆盖文件缺失和损坏、拒绝连接、EOF、回复解析失败、显式拒绝与版本不兼容，并检查诊断不泄露端点令牌。
- **备注**：同一晚 `daemon.log` 里有多条回环连接被断开的记录（errno 10053 / 10054），是否同源没有证据。

- **修复前复核（#5564，`2b7ee37dac36`；诊断之后已由 `f3ab913df10` 补齐，下面的返回值与行号是修复前的）** 诊断缺口可以复现。用临时状态目录和本机回环测试，端点文件缺失、JSON 不完整、服务端收到首包后关闭连接、端口不再监听，四种情况调用 `schedConnectAt` 均得到 `null`。`sched_launch.dart:382–397` 合并前两种原因，`sched_client.dart:617–624` 只把握手结果中的连接交给调用方。原报告中是哪一种原因仍无法判断。没有启动或修改实际调度器。
