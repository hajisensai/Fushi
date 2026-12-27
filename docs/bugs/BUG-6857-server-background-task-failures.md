## BUG-6857 · 服务端日志、补字幕、局域网广播出错会拖垮或卡死服务
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5749）
- **真实性**：✅ 真 bug，五处：
  - `server_log.dart` 用 `IOSink` 追加日志，写失败落在没人听的 `done` 上，成了未处理的异步错误，`serve` 退出；滚动时旧 sink 还没关就改名，Windows 上必失败，8 MB 上限不起作用；上限还按 UTF-16 长度算，中文日志实际能到三倍。
  - stderr / stdout 写失败（重定向到写满的盘、管道对端退出）同样是没人接的异步错误，进程以 255 退出。
  - `JimakuClient` 的请求（连同连接预热）没有超时；`ServerSubtitleBackfill.stop` 又要等在途的一轮落地，对端不回数据就停不下来。
  - `LanAdvertiser` 不看子进程死活，`avahi-publish` 退出后日志仍说在广播。
  - 停机逐个等各子系统，没有总时限。
- **[x] ① 已修复** — 日志改同步写，失败当场接住：只写 stderr 与内存缓冲，30 秒后再试文件；滚动先关再改名，上限按字节。进程入口接住 stderr 的写失败，`serve` 另接住 stdout（一次性命令的 stdout 是结果，写不出去仍失败）；写失败过的那一路直到重启都不再输出，日志文件恢复后照常写。Jimaku 每个出口与 SubDL / OpenSubtitles 同一个 20 秒超时（正文停滞自己计时，不用 `Stream.timeout`：它收尾要多绕一轮真实事件循环，widget 测试的假时钟等不到）。补字幕三条路都登记成库的后台工作，关库时中断在途的搜索 / 下载 / AI 重排 / 抽轨，不等对端；`DatabaseWorkAwareIoClient` 在建连接阶段（含 TLS 握手，SDK 关 client 也断不开它）自己等中止。被打断的分集不记「试过」，也不把没对齐的原稿落盘。广播子进程退出记原因，5 秒起翻倍退避（封顶 5 分钟）重启，停机后不再拉起。`serve` 停机除等备份写完外总时限 60 秒，到点以原定退出码退出。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/server_log_test.dart`、`lan_advertiser_test.dart`、`serve_stop_deadline_test.dart`、`server_subtitle_backfill_test.dart`「停机」组、`built_cli_test.dart`（真 serve：输出写不进去照常跑；停机卡住到时限强退）；`packages/fushi_engine/test/media/video/subtitle/jimaku_client_timeout_test.dart`。
