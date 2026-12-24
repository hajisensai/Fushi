## BUG-6440 · cloud-snapshot-push-whole-tree
- **报告**：2026-12-24（用户让查「云端传代码为什么总断」）
- **真实性**：✅ 真 bug。当天调度器日志里 118 次 `sending the snapshot: git push failed (1): fatal: the remote end hung up unexpectedly`，多集中在几台机器同时要快照时。根因 `fushi/tool/sched/sched_cloud_box.dart` `publishTree`：快照是没有父提交的孤立提交，git 只沿父提交判断对方已有什么，于是每次、对每台机器都整棵重传。实测同一棵树对同一个已有分支：孤立 196,786,654 字节，带父提交 584,045 字节（差 327 个文件）。机器那头下载同理。报错只留 git 的最后一行，原因被丢掉。
- **[x] ① 已修复** — 信箱多一条 `claude/cloud-base`，快照都是它的子提交，推和取都只走差异；离基准超过 1000 个文件时基准往前挪一次。旧快照没有引用，不在历史里堆积。报错保留 git 标了 error / fatal / remote 的行。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart` 组「快照只传和基准不同的部分」，数信箱与机器实际收到的对象。
- **备注**：GitHub 那头掐断的确切原因没有拿到（旧日志没留），包小 300 多倍后若还断，新日志会带上原因。编好的原生库分支 `claude/cloud-native` 仍是孤立提交、每次整份重传：它由云端机器推，没有观察到失败；接父提交会让淘汰的库永远留在信箱里，不改。
