## BUG-7124 · warm-batch-kills-next-snapshot-push
- **报告**：2027-01-02（应用内反馈 #WMzh9eX0uS 第 1 条，查准备时间时发现）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_remote_ssh.dart` `ready()`（修前 :1015）不管槽是不是已经停在这批的快照上，都先 `_stopPush` 停掉正在推的下一个快照，再排到它后面。`daemon.log` 三小时里：codex 停掉 99 次推送（共 117 分钟）、云端 120 次（134 分钟），成功的推送 p50 要 60～186 秒，所以下一个提交的快照很少能赶在它的批次之前到，准备时间 p50 76～112 秒。
- **[x] ① 根因修复** — 槽已就绪、手上只是在推别的快照时，`ready()` 直接返回，批次与推送并排（`_readyBeside`）；占用权由两边最后结束的那个放掉（`yieldSlot` / 预推的 `finally`）。自己还有东西要推或准备的批次照旧先停掉预推（BUG-6496 不变）。
- **[x] ② 自动化测试** — `fushi/test/tools/sched_remote_ssh_test.dart`「a batch of a warm slot leaves the push of the next snapshot alone」「a batch that ends while the next snapshot is pushed lets the slot go with that push」。
- **备注**：
