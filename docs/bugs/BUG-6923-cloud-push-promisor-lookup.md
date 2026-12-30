## BUG-6923 · 推快照给云机前在部分克隆里问「有没有这个提交」，一问一分多钟，被当成推送卡住杀掉
- **报告**：2026-12-30（云机反复 `git push to cloud-N#1 stalled and was killed (last: fushi-cloud: sending the snapshot)`，每次约 271 秒，云机被隔离，作业反复改派）
- **真实性**：✅ 真 bug（根因 `fushi/tool/sched/sched_cloud_box.dart` `_snapshotBase`：对信箱里每个候选提交，在工作仓库里带 `GIT_NO_LAZY_FETCH=1` 跑 `git rev-list` / `ls-tree`）
- **[x] ① 已修复** — 查对象与推送都改在信箱仓库里、借工作仓库的 objects 目录进行（`fushi/tool/test_flow/git_objects.dart`）；准备阶段分步、各有名字和时限
- **[x] ② 已加自动化测试** — `fushi/test/tools/git_objects_test.dart`
- **备注**：同类一并改：`local_gate.dart` `_priorFor`、`regex_ledger_monotonic.dart`、`tool/git_hooks/secret_guard.py` `prefetch`、`tool/symindex/symdb.py` `changed_files`。

### 根因

工作仓库是 `blob:none` 部分克隆（约 168 万对象、12870 个 promisor 包）。问一个本地没有的对象，git 先试着下载，不成（或 `GIT_NO_LAZY_FETCH=1` 不许下载）时再判断它是不是 promisor 答应过会给的对象，为此遍历全部 promisor 包里的每个对象。`GIT_NO_LAZY_FETCH` 只去掉下载，遍历照旧。候选有好几个，期间没有一行输出，超过 `kDistPushStall`（120 秒）就被当成推送没动静杀掉，真正的推送还没开始。

推送本身也有同一个问题：`git push` 会查远端分支现在的提交本地有没有，别处推的就没有，于是先向 origin 要一次、失败、再遍历。

### 修复

- promisor 判断只看仓库配置，不看包。查询改在没有 promisor 配置的仓库里做，`GIT_OBJECT_DIRECTORY` 指向工作仓库的 objects（`git rev-parse --git-path objects`，worktree 指向公共目录，`info/alternates` 随目录一起生效）。对象集合一样，缺的立刻答「没有」。不用 `GIT_ALTERNATE_OBJECT_DIRECTORIES`：它有平台分隔符，还会把信箱自己的对象算进来。
- 推送也在信箱仓库里做。推送要带的文件先核对，缺的在工作仓库里一次下全，单独成一步。基底只缺文件（树完整）仍可当基底：git 只想拿缺的那份做差量参照，没有就不用；以前在工作仓库里推会为它触发一次下载。
- 准备的每一步先报名字，时限都短于推送的静默时限，超时报「哪一步、多久没做完」；超时或被停不再当成「这里没有」。

### 同一写法、这次没改的

- `fushi/tool/sched/sched_remote_ssh.dart` `_push`：推给 SSH 节点仍在工作仓库里跑。只有从部分克隆往 SSH 节点推、且节点上的基线引用是别处推的才会碰到，云端会话不用 SSH 节点；要改得把「缺的文件先下全」也搬过去，单独做。
- `tool/pr_sweep.sh`、`packages/fushi_lints/tool/resolve_base.sh`、`tool/feedback_mark_released.sh`、`tool/git_hooks/secret_guard.py` 的基线查询：在部分克隆里每个缺的提交会慢一次，没有静默时限，结果不受影响。
