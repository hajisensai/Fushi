## BUG-6987 · 安卓编译检查因下载依赖断网失败，整个在另一台机器从头再编
- **报告**：2026-12-31（用户：把编译断网后的白等优化掉；来自 12-30 晚的会话记录）
- **真实性**：✅ 真 bug。2026-12-30 `gradlew :app:assembleRelease --check-only` 在 self-linux 编了 10 分 6 秒、做完 780 个任务，最后下载 `asm-tree-9.9.1.jar` 时对方断开（`Remote host terminated the handshake`），退出 1。`fushi/tool/sched/sched_dist_job.dart` `runSchedSingleJob` 只看到远端红，按「可能是那台的工具链」在本机从头编，又 14 分 10 秒，结果是绿的。
  - **根因**：`fushi/tool/dist_test/worker_build.sh` 最后只跑一次 Gradle，把「依赖没下完」和「代码编不过」报成同一个退出码。断网是外部的事，避免不了；丢掉已经做完的 780 个任务可以避免。
- **[x] ① 已修复** — `worker_build.sh` `build_cut_off`：Gradle 报的**每一条**失败（`* What went wrong:` 到 `* Try:`）都是「取不到某个资源」，才在同一个检出里接着编，最多两次。仓库明确答复的（`Could not find`、4xx，408 / 429 除外）、夹着任何别的失败的、没说原因的，都照旧立刻报红。续编之后代码真有错，照样红。`flutter build apk` 和 `gradlew` 两种写法同一条路。续编了会在日志里写明。
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_worker_build_test.dart`：真跑脚本，Gradle 用替身，失败原文取自当晚的日志和本地用 Gradle 8.14 造的断流、半截响应、403 / 404 / 503。
- **备注**：
  - 另用真的 Gradle 8.14.9 加一个先断后通的本地仓库跑过一遍：第一次 `BUILD FAILED`，续编时做完的任务是 `UP-TO-DATE`，退出 0。没有在 self-linux 上跑过真的安卓编译。
  - 两次都续不上时和以前一样，由发起的机器自己编。
  - worker 脚本由调度器从 develop 装到各台机器，合入后才生效；调度器代码没动，不用加代数。
