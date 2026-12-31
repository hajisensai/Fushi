## BUG-7016 · 两个调度器同时读一份信箱仓库，抢同一个 ref，正在干活的云机被判不可达
- **报告**：2026-12-31（13:46:37 cloud-4、cloud-7，11:35:39 cloud-3：`git fetch failed (1): error: cannot lock ref 'refs/cloud/…-out': is at … but expected …`，一分钟后自己恢复）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_cloud_box.dart` `CloudBox.fetch` / `copyFrom` 取到 `refs/cloud/<分支>`（`_lentBase` 同样共用 `box-N.git-bases` 的一个 ref，抢输的那个会把快照整份重发），而 `box-N.git`、`cloud-native.git` 是本机所有调度器共用的（换代时新旧两个同时在）。git 写 ref 前要核对它还是自己先前读到的值，同一秒取同一条分支的两个必有一个失败。`sched_remote_cloud.dart` `CloudSchedRemote.probe` 又把任何读取失败都当成机器不可达，于是这一分钟里不给它派活。
- **[x] ① 已修复** — 每次取件用只属于这一次的 ref，读完再更新共用的那个（只用来告诉服务器本机已有什么，更新不上就算了）；中途被杀的进程留下的由下一个进程清掉。信箱答了话、只是本机读不出来（`CloudUnread`）时，机器在不在仍按它的静默时长算，不判不可达。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart`「一份信箱仓库几个调度器同时取…」「它又说了话、只是本机读不出来…」；`git_objects_test.dart`「几个调度器同时要基底的目录…」
- **备注**：触发器受理后没记下会话链接也在这里一并改：按会话 id 认，认不出时日志写明回执有哪些字段（`sched_claude_accounts.dart` `schedClaudeSession`，BUG-7014 的后续；真实回执的写法还没拿到）。
