# 算力共享重设计：单一常驻调度器（fushi_sched）

> 状态：**已实施（2026-11-30）**，现行机制说明见 [heavy-lease.md](../agent/heavy-lease.md)；与本文设计不同之处见末尾「8. 与实现的差异」。用户 2026-11-30：「现在的负载均衡太垃圾了，从根本上重新设计」。
> 范围：`fushi/tool/heavy.dart` + `fushi/tool/test_flow/heavy_*.dart`（本机租约 / 排队 / 外包）、`fushi/tool/dist_test.dart` + `fushi/tool/test_flow/dist_*.dart`（跨机分流）、`fushi/tool/dist_test/worker_*.sh`（worker 侧）、`pre_push_check.dart` / `flutter_test_failures.dart` 的租约入口。

## 1. 实测：现在差在哪（2026-11-23～11-30）

数据：`%LOCALAPPDATA%/fushi-heavy/history.jsonl`（4026 条）+ 各 worktree 留存的 60 个 `.codex-test/dist/<runId>/`。

- 本机排队合计 **63h45m / 7 天**；本机 test 排队区间并集 20.5 h，analyze 排队 19.6 h。同期远端 test 只跑了 68.7 h（4 台远端机器共 6 个槽，7 天约 1008 槽时，利用率约 7%）。
- dist 本机 worker（`via=dist-local`）7 天占着一个重槽 + 12 GB 预算合计 **50.3 h**（全天 30%），而这段时间它多数在等别的机器。
- （以下按留存的 60 个 dist 运行目录，约 2.3 小时窗口，是小样本）远端被问 233 次里 **101 次回答 busy / 锁被占**（self-mac 40/105、self-linux 39/73），同时别的 worker 空着；60 个 dist 运行里 30 个只用上 1 台 worker，22 个一个批次都没派出去。
- 朋友机器：wight-win 7 天「接下」15 次、**实际跑批 0 次**，wight-mac 跑过 1 批——prepare 才发现 pub get 连不上 github / 磁盘不足 / Flutter 版本不符。
- 量不出来：dist_test 的 stdout（DROPPED / declined / 熔断 / yield / resume）不落盘，history 不记哪台 worker，批次没有开始时间戳。负载均衡好不好，现在**连测都测不了**。

## 2. 根因（结构性的，不是参数）

1. **没有调度器，只有 N 个互相抢的协调者**。每次 `heavy.dart` 调用、每次 `dist_test` 运行都是一个独立进程，各自用「文件锁 + 排队票 + 心跳 mtime + 认领文件 + 定时重问」和别人达成共识：本机槽锁与票（`heavy_lease.dart`）、worker 上的票与锁（`worker_slot.sh` `take`/`yield`）、本机 vs 远端的认领竞赛（`heavy_offload_rival.dart:28` 每 60 秒重问）、熔断文件（`dist_breaker.dart`）。没有任何一处知道全局：哪台机器空、哪个任务该去哪。所以出现「一半问询被拒、别的机器同时空着」。
2. **调度单位错了：占用的是「一次运行」，不是「一个任务」**。远端 checkout 从 `lock` 到 `finish` 归一次运行（批间 `yield` 是补丁）；本机 dist worker 为整次运行持一张 12 GB 租约（`dist_workers.dart:1109-1117`，`idleLimit: null`），挡住本机别的任务。
3. **放哪儿由提交方在不知道全局时决定**。`heavy.dart:844-937` 先问远端、被拒就进本机队列、再每分钟问一次；本机队列与各 worker 队列是互不相通的几条队，任务可能在本机排着而远端空着，反之亦然。
4. **worker 健康是问的时候才发现**。版本漂移、github 不通、磁盘不足都在 prepare 里才暴露（朋友机器 74 s 才失败一次），每个任务各撞一遍。
5. **调用方存活靠猜**。提交方和调度方之间没有连接，只能数控制台进程（`HeavyCallerWatch`，`heavy_lease.dart:348`）判断「调用方没了」，还管不到 Git Bash 断链的孤儿。
6. **没有观测**（见 1 末条），每次调参都靠回放猜。

近两个月的十几轮修补（先问先得、批间让位、认领竞赛、熔断、越过队首、实测记账、排队预测放弃……）都在这个结构上打补丁，所以越修越复杂、效果有限。

## 3. 根本方案

### 3.1 形态

```
heavy.dart / pre_push_check / flutter_test_failures / dist_test   ← 全部变成薄客户端
          │  本机命名管道（\\.\pipe\fushi-sched，*nix 用 unix socket），连接即会话
          ▼
   fushi_sched（本机常驻，单实例；首个客户端自动拉起，空闲 30 分钟自退）
     ├─ 全局任务队列 + 调度策略（唯一一处做放置决定）
     ├─ Node: self-win（本机执行器：Job Object / 内存封顶 / 低优先级 / analyze junction / 绿结果缓存）
     ├─ Node: self-mac、self-linux（常驻 agent，经一条持久 ssh 会话，JSON 行协议）
     └─ Node: wight-win、wight-mac（同上，agent 动词受 shim 白名单约束，安全模型 §7.2 不变）
```

- **连接方向不变**：仍只有协调者 → worker 的出站 ssh，朋友机器不连本机。
- **客户端连接断开 = 取消**：撤掉排队的任务、停掉在跑的（远端也停）。`HeavyCallerWatch`、认领文件、`superseded` 标记全部删除（同键重复提交改为调度器内去重：新连接接管旧任务的结果流）。
- 调度器挂了：客户端发现管道断开即重连并重新提交（任务幂等，按 运行键 + 快照 tree 去重）；调度器重启后从 agent 回报恢复远端在跑的任务。

### 3.2 资源模型

每台机器是一个 Node：`slots`、内存预算（2026-12-02 起本机与远端都是 3/4 内存，可按节点用 `memBudgetShare` 改；记账超过预算的作业在该节点跑不了）、平台、能力（golden / itest / realdata / ffmpeg …）、实测速度系数、健康状态。

- **健康主动探测**：agent 每 60 秒报心跳 + 环境指纹（Flutter 版本、空闲磁盘、github / pub 可达、原生库缓存）。不健康的 Node 在放置前就被排除，不再让任务去撞（取代熔断文件）。
- **checkout 是缓存不是锁**：每个 Node 每槽一个工作目录，按快照 tree 记已 prepare 的状态，LRU；任务换手只需 `checkout` + 增量 prepare（实测 1～2 s）。不存在「一次运行占住 checkout」。

### 3.3 任务与调度策略

- 一个 Job（一次 test / analyze / 编译检查 / 本机 build / itest）拆成 Task：test 按 suite 动态成批，analyze、编译检查各是一个 Task。每个 Task 带内存估计（沿用 history p95 + 10% 的实测记账）与时长估计（`suite_timings.json` × Node 速度）。
- **公平**：在活跃 Job 之间按剩余工作量做加权公平分配（小 Job 天然先完成），取代「先来后到 + 越过放不进预算的队首」。
- **放置**：每有一个槽空出，挑「预计完成时刻最早」的 (Task, Node) 组合，按 Node 内存预算装箱。本机只是其中一个 Node，**不是回退目标**；只有钉平台 / 能力的 Task（golden、itest、realdata、本机 build）才固定在本机。
- **批量**：引导式自调度（剩余量 / (2 × 活跃槽)，上下限沿用 `distChunkBudgetMs` 的 20 s～4 min）；批与批之间天然可以换 Job，不需要 `yield`。
- **收尾**：Job 只剩在跑的批、又有空槽时，把最慢的那批在空槽上投机重跑，先出结果的算数（另一份停掉）。
- **亲和**：同等条件优先放到已持有该快照 prepare 状态的槽。

### 3.4 观测

调度器写 `tasks.jsonl`：每个 Task 的 Job、Node、入队 / 开跑 / 结束时刻、峰值内存、退出码、换 Node 与投机的原因。`heavy.dart --status` 读调度器实时视图；`--stats` / `--replay` 改从这份数据算，按 Node 出利用率。

## 4. 删除清单（做完一期删一期，不留回退）

`heavy_offload_rival.dart` 与认领文件、`heavy_lease.dart` 的文件锁槽位 / 排队票 / 越过队首 / `HeavyCallerWatch` / 排队预测放弃（调度器直接给 ETA）、`dist_breaker.dart`、`worker_slot.sh` 的票 / 锁 / `yield`、`LocalDistWorker` 的整轮租约、`dist_test` 的「每次运行一个协调者」角色。保留并搬进本机执行器的：Job Object、内存封顶、命令预检、analyze junction、Android 检查 key、绿结果缓存、实测记账。

## 5. 对外契约变化

- 朋友机器需重跑一次 `worker_setup.sh` / `worker_setup.ps1` 装新 agent（旧 shim 动词的白名单原样保留在 agent 里）。
- 未 rebase 的旧 worktree 仍用文件锁：过渡期调度器**持有本机全部 `slot-*.lock`**，让旧工具看到「槽满」排在它后面，不会超订内存。清理条件：所有活跃 worktree 都带上新工具后删掉这层（登记在本节，第 3 期删）。
- `heavy.dart` 的命令行、退出码（0 / 75 / 78 / 124 / 130）、末行格式对调用方不变；子代理的 `--wait-max-min` 改为由调度器的 ETA 判定。

## 6. 分期（拍板只定何时做 / 怎么分批）

1. **调度器 + 本机 Node + 客户端协议**：`heavy.dart` / `pre_push_check` / `flutter_test_failures` 改成客户端；删本机文件锁共识、`HeavyCallerWatch`。验收：`--replay` 与实测对比本机排队时长；断开即取消的契约测试。
2. **自己的 Mac / Linux agent**：`dist_test` 改成客户端；删认领竞赛、worker 票与 `yield`、本机 dist worker 整轮租约、熔断文件。验收：同一批测试在 4 槽上的 Node 利用率、尾部等待、busy 拒绝数（应为 0）。
3. **朋友机器 agent + 过渡层清理**：shim 白名单进 agent，健康探测覆盖 github / 磁盘；删 `slot-*.lock` 过渡层。

## 7. 为什么补丁不行

上面第 2 节的每一条都已被修补过至少一轮（见 `docs/agent/heavy-lease.md` 2026-11-10～11-29 各条），效果停在「一半问询被拒、远端利用率约 7%、本机排队 64 h / 周」。问题出在没有全局视图、调度单位错误这两处结构上，在 N 个协调者 + 文件锁共识上再调参数或加规则，只会继续叠复杂度。

## 8. 与实现的差异（2026-11-30 实施后核对代码）

以代码为准（`fushi/tool/sched/`，各文件头注释）：

- **一次做完，没有分期**：三期的删除清单一次删完（`heavy_lease.dart` / `heavy_offload_rival.dart` / `heavy_wait_estimate.dart` / `dist_breaker.dart` / `dist_stop.dart` / `dist_workers.dart` / `pid_alive.dart`、worker 票队列与 `yield`、`dist_test --offload` / `--offload-claim` / `--busy-retries` / `--config`）；进程治理迁 `test_flow/heavy_job.dart`，worker 配置与 ssh 纯函数迁 `sched/sched_worker_config.dart` / `sched_proc.dart`。只剩 §5 的过渡兼容层。
- **传输**：不是命名管道 / unix socket，而是回环 TCP，端口与随机 token 写在 `<state>/sched/endpoint.json`；单实例靠 `daemon.lock`。兼容用 `kSchedProtocol` + `kSchedGeneration`，老代数的守护进程被新客户端请退休；**只按代数判，源码哈希不同但代数相同时不换**。
- **守护进程从编译好的 kernel 脱离启动**：`<state>/sched/bin/<源码哈希>.dill`，工作目录是状态目录；Windows 上用 WMI `Win32_Process.Create` 跳出调用方的 Job（`CREATE_BREAKAWAY_FROM_JOB` 实测只跳出最内层）。
- **本机任务由客户端在授权下执行，不由守护进程执行**：本机租约回 `granted`，作业的本机批次回 `runLocal`，命令在客户端进程及其 Job Object 里跑（`sched_local_runner.dart`、heavy 的 `_LocalRun`）。所以 §3.1 图里「self-win 本机执行器（Job Object / 内存封顶 / analyze junction / 绿结果缓存）」实际在客户端侧；守护进程只做放置与远端驱动。`HeavyCallerWatch` 没删：它不再参与调度，只决定客户端自己何时退出（退出即关连接 = 取消）。
- **远端不是常驻 agent，仍是每步一条 ssh**（`sched_remote_ssh.dart`）：`hello` / `lock` / push / `prepare` / `run` / `analyze` / `build` / `kill` / `finish` 各一条 ssh 命令。改变的是锁的归属：每槽的 checkout 锁由守护进程以一个 tenure 拿一次、**跨批次跨作业长期持有**，空闲 10 分钟或退出才放；批间超过 8 分钟未确认就以同一 tenure 续一次。§3.1 的「持久 ssh 会话 + JSON 行协议」与 §5 的「朋友机器需重跑 worker_setup 装新 agent」都没有做——旧 shim 动词原样可用，朋友机器不重装也能接（重装只换掉票队列版 `slot.sh`、多报 `min_free_disk_gb`）。
- **checkout 缓存只有一份**：每槽记 `have`（本 tenure 推过的提交）与 `warm`（当前 checkout + prepare 的提交），不是「按快照 tree 的多份 prepare 状态 + LRU」；多份原生库 / hook 预热由 worker 侧 `worker_cache.sh` 按内容键保存（原有）。新增**预推**：作业提交即给每个健康远端槽推快照。
- **健康探测**：有客户端时每 60 秒一次 `hello`，判连不上 / 暂停 / 磁盘低于 `min_free_disk_gb` / Flutter 版本未知；**不探测 github / pub 可达性与原生库缓存**。prepare 失败按 prepare key（pubspec / lockfile / `ci/patches` 的哈希）把该节点对同 key 作业冷却 30 分钟（cannotPrepare），等于每台每 30 分钟最多撞一次。`SchedProbe.setupWhy`（shim 太旧）字段在，探测解析从不填它。
- **朋友机器 git 依赖离线推送：未实现（遗留）**。worker 的 `worker_prepare.sh` 仍在对方机器上 `flutter pub get --enforce-lockfile`，git 依赖要对方能连 github。影响：连不上 github 的朋友机器每个新 prepare key 都会失败一次，随后 30 分钟不再派；本机设计 §1 记的「wight-win 接下 15 次、跑批 0 次」这一类损失变成「每 30 分钟最多浪费一次 prepare」，但这台机器在这种网络下仍然一批也跑不了。要让它真正可用，需要把 git 依赖（或整份 pub cache 增量）由协调端推过去，登记为遗留项。
- **调度器重启不恢复远端在跑的任务**：正常退出 / 退休会先跑完或杀掉在途任务并 `finish` 锁；崩溃时远端活随 ssh 会话结束（worker 侧会话绑定），锁等 worker 15 分钟陈旧接管。客户端发现断线就重连重投一次，再失败退 71（新增退出码 `kSchedUnavailableExit`），不静默改成本机直跑。
- **同键重复提交**：落成「接替排队中的旧请求」（新提交继承旧的提交时刻，旧的以 79 结束），只对尚未开跑的；不是「新连接接管旧任务的结果流」。
- **公平的具体口径**：按「在跑的非投机批次数 → 剩余权重 → 提交时刻」轮流挑作业，而不是按剩余工作量做加权公平；另加了 hold-back（单单元作业等更快的忙节点）与内存预留（只因本机内存被挡超过 5 分钟的作业预留其记账）。投机副本门槛：预计还需 ≥90 秒、副本能早 ≥60 秒；只给 analyze / 编译检查，测试作业不投机（先出结果的副本会盖掉原件的红，#4694 审查）。远端节点起初没有内存预算、只按槽；2026-12-02（代数 13）起按探测报的内存取 5/8 作预算（代数 20 起 3/4，且预算即上限）、远端任务按作业记账装箱（self-linux 上 analyze 与 test 批次并跑被 OOM killer 杀，见 heavy-lease.md §3）。
- **§5 过渡层的口径**：守护进程不是「持有本机全部 `slot-*.lock`」，而是每给一个本机授权就拿对应的 `slot-N.lock`（并写旧格式的 `slot-N.json`），同时每 2 秒把别人锁着的 slot 文件当 foreign 计入槽与预算。
- **第三期收尾（2026-12-06）**：`worker_slot.sh` 不是过渡层，是新设计里远端 checkout 锁的唯一实现，保留。代数 11 的 analyze 旧格式兼容层删掉，换成协议的客户端代数下限 `kSchedOldestClientGeneration`（代数 32：更老的客户端在 hello 被拒并提示合 develop），以后丢旧形态一律抬下限。§5 的 slot 文件过渡层、旧调度器不认 `take.lock`、旧 shim 兼容三项清理条件还没满足（本机还有早于调度器的 checkout、主 checkout 停在代数 19、wight-win 的 shim 落后），统一登记在 [heavy-lease.md §8](../agent/heavy-lease.md#8-过渡兼容层登记表)，每项都有本机能查的条件；slot 文件层的证据改记 `sched-transition.jsonl`（daemon.log 只留约 2.5 天，查不了 7 天）。
- **退出码**：在 0 / 75 / 78 / 124 / 130 之外，heavy 与 dist_test 新增 71（调度器不可用）；79（被接替）、76（挂死）、2 / 64 / 69 / 127 沿用。
- **实施后发现、已按根因修掉的问题**（2026-11-30，现行行为见 [heavy-lease.md](../agent/heavy-lease.md)）：本机作业批次不做 worktree 互斥（现在所有本机执行路径都从 `HeavyNeed.worktreeExclusive` 派生，策略层串行 + 执行层持锁）；预推拿的远端锁不进 `held`、不随空闲 / 退出释放、预推不看可行性（现在锁由节点在拿锁处登记，预推只给 `schedFeasibleNodes`）；`tasks.jsonl` 无大小上限（状态目录日志统一 `appendBoundedLog`）；代数不变时源码改动不换守护进程（行为哈希守卫逼着行为改动加代数）；`dist_test.dart` 透传不认识的参数（白名单 `parseDistTestArgs`）。
