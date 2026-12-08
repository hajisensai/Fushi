## BUG-5974 · dist-ssh-255-silent-exit
- **报告**：2026-12-08（用户：本机算力 03:03–04:46 至少 6 次「ssh connection failed (exit 255)」，dist-tests 第 3 批 t2049 没交结果就中止）
- **真实性**：✅ 现象真；255 的来源**未定位**。主调度器 daemon.log 当天 19 条 255：除 wight-mac update 超时外，self-mac#1（t1024/t1346/t1462/t1666/t1932/t2049）、self-mac#2（t800/t860/t1019/t1359）、self-linux（t959/t1226/t1342）都有；stderr 尾巴为空或只是测试输出，task 没有 `::fushi-dist peak-mb::` 行（`worker_proc.sh` 的 `wp_work_end` 没报到）。
  - 已排除：断网 / Wi-Fi / Mac 睡眠（同时刻同机别的 ssh 会话照常；`pmset` SleepDisabled 1，uptime 56 天）；ssh 连接失败与链路卡死（在本机用调度器同样的起进程方式、Windows OpenSSH 9.5p2 实测：链路卡死 = 255 且 stderr 有「Timeout, server … not responding.」；远端进程被信号杀 = **-1** 且 stderr 空；远端 `exit 255` = 255 且远端输出完整）；服务端 journal（self-linux 校正约 25 s 钟差后）对应 `Received disconnect … disconnected by user`，即协议层正常收尾；与测试内容无关（self-mac 上 255 过的 suite 单独重跑 2/2 绿）。本机批次也出现过 `flutter test exited with 255`、stderr 0 字节（5dab27 dist-tests 第 1 批）——255 很可能是测试运行器自身的退出码。
  - 分类问题（已核实）：`fushi/tool/sched/sched_remote_ssh.dart:1569-1571` 凡 255 一律判连接失败、换节点重跑，真实的远端 255 不记红；远端被信号杀时拿到 -1，`fushi/tool/sched/sched_worker_config.dart:86-97` `distRemoteExitCode` 原样透传当测试退出码。
- **[ ] ① 未修复（根因未定）** — 下一步（第 37 代）：worker_run / analyze / build 退出前往 stdout 写 `::fushi-dist exit:: <rc>` 标记行（含被信号结束时的 trap 路径）；调度器每批给 ssh 加 `-E <批次日志> -o LogLevel=DEBUG1` 留下 `Exit status N` / `exit-signal`；dist 客户端把出错批次的 stdout 落盘。有了这三样再按来源分开「连接断」「远端被信号杀」「远端自身退出 255」并各自正确处理，不只改分类贴标签。
- **[ ] ② 未加自动化测试** — 根因未定。
- **备注**：self-linux / self-mac 时钟都比本机慢约 25 s 且未开 NTP 同步，只影响跨机对日志。
