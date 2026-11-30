# 本机重活与算力调度（tool/heavy.dart + 常驻调度器）

> 2026-10-14 从根 `CLAUDE.md`「验证」迁出，CLAUDE.md 只留一行规则。2026-11-30 起排队与外包全部由本机常驻调度器决定（设计与实测见 [2026-11-30-compute-scheduler-redesign.md](../specs/2026-11-30-compute-scheduler-redesign.md)），本文写的是**现行机制**；已删机制的来历只在末尾「历史」一节。
>
> 代码：`fushi/tool/sched/`（各文件头注释是权威说明）、`fushi/tool/sched.dart`、`fushi/tool/heavy.dart`、`fushi/tool/dist_test.dart`、`fushi/tool/test_flow/heavy_*.dart`。

## 1. 用法与规则

- **本机重活一律经 `heavy.dart`（2026-10-01 用户拍板「测试不能影响我正常用电脑、也不能互相冲突」）**：`flutter test` / `flutter analyze` / `flutter build` / `gradlew` / `run_windows_itest.ps1` 在 `fushi/` 下写成 `dart tool/heavy.dart -- <原命令>`（`fushi/android/` 下是 `dart ../tool/heavy.dart -- ...`）。**用 `dart` 直接跑、不加 `run`**：`dart run` 会先跑整个 workspace 的 build hooks 去 GitHub 下 pdfium。`pre_push_check.dart`、`flutter_test_failures.dart` 自己就是调度器客户端，不用再包。
- **heavy 自己的选项写在 `--` 前**：
  - `--wait-max-min=N`：从提交到**第一批开跑**最多等 N 分钟（默认 0 = 一直排到放行，用户 2026-10-03 拍板「应该丢进队列，而不是直接停掉放弃」）；超时或调度器已预测等不完都退 75，**绝不照跑**。`pre_push_check` 的同义选项是 `--gate-timeout-min=N`，`flutter_test_failures` 同名。
  - `--max-minutes=N`（默认 120，0 = 不限）：整段运行的上限，到点杀树退 124；外包的作业由客户端自己收尾（停远端批次、放锁）后退 124。
  - `--cap-mb=N`：覆盖记账与 Job 内存上限（不再用实测记账）。
  - `--here`：只在本机跑（等价 `FUSHI_HEAVY_OFFLOAD=off`）。
  - `--check-only`：编译检查，允许把 `flutter build apk|appbundle|windows|macos` / `gradlew :app:assemble*|bundle*` 交给别的机器（只回日志和退出码，产物留在那边）。
  - `--no-cache`：跳过绿结果缓存。
- **子代理**：用户级 hook `tool/claude_hooks/subagent_wait_slice.mjs` 给子代理里每条 `heavy.dart` 运行自动补 `--wait-max-min=10`（已写了的、`--status` / `--stats` / `--replay` 不动；改 hook 后每台机器重跑一次 `node tool/claude_hooks/subagent_wait_slice.mjs --install`）。子代理见到 75 + `gives up now` 不重试，回报「未跑（排队预计 N 分钟）」并原样给出命令，由委托方攒进汇总批次跑（用户 2026-11-22 拍板「已经可以预测等不完，那不弄更好」）。
- **全量 / 成片目录走 `dart tool/dist_test.dart`**（用户 2026-10-27 拍板），定向少量文件走 `heavy.dart`；两者提交的是同一种调度器作业。节点来自 `FUSHI_DIST_CONFIG`（主力机设成 `D:/fushi-dist/workers.local.json`），否则 `fushi/tool/dist_test/workers.local.json`；**`--config=` 已删除**，与 `--offload` / `--offload-claim` / `--busy-retries` 一样写了退 64 并说明由什么取代。其余参数只有每批的 `flutter test` / `dart test` 都认的才透传（名字 / tag / timeout 过滤、`-j N`、`--experimental-faster-testing` 等少数开关；`--analyze` 时只有 `kDistAnalyzeOptions`），不认识的退 64——判定只在 `heavy_offload.dart` 的 `parseDistTestArgs` 一处，heavy 的可外包判定用同一个（不认识的参数就不外包、在本机由 flutter 自己报错）。常用：`--workers=a,b`（`local` = 本机）、`--no-local`、`--package=packages/<名>`、`--analyze`、`--build -- <构建命令>`、`--itest`、`--coverage [--coverage-out=]`、`--dry-run`、`--max-minutes=N`、`--concurrency=N`、`--output-dir=DIR`。末行 `DIST TEST VERDICT: PASSED|FAILED|NOT RUN - ...`（`DIST ANALYZE: ...` / `DIST BUILD: ...`），退出码 0 才是绿。
- **观察命令**（都不启动调度器，CI / `FUSHI_HEAVY=off` 下什么都不连）：
  - `dart tool/heavy.dart --status`（= `dist_test.dart --status` = `dart tool/sched.dart status`）：调度器实时视图——各节点健康 / 槽 / 记账、在跑的任务、队列、本机是否在 Job 里、是否在退休。
  - `dart tool/heavy.dart --stats[=天数]`（默认 7）：按类型 × 地点的排队 / 运行 p50 / p90（`history.jsonl`），加每个节点的批次数（按结局分：ok / red / infra / cancelled / speculative-lost）、运行合计、占用率与批次排队 p50 / p90（`sched/tasks.jsonl`，`fushi/tool/sched/sched_stats.dart`）。结局只在 `SchedTaskOutcome` 定义一次：守护进程写进 `tasks.jsonl` 的 `outcome`，统计照它数；旧行没有 `outcome` 时按同一规则从 `infra` / `killed` / `exit` 推（`busy: …` 归 busy）。**busy（远端槽被别人的运行占着，从没开跑）单列**，不算批次、不进占用率与排队。**占用率** = 该节点批次在窗口内的运行时长 ÷（窗口 × 该节点常规槽数，取自日志的 `nodeSlots`）；**窗口** = `--stats=N` 的 N 天里实际有记录的那段（全部任务最早开跑 → 最晚结束，各节点同一个窗口），1.0 = 所有槽整窗忙；本机轻量槽的任务也计入运行时长，所以本机可略超 1.0。**排队** = 批次的单元最近一次进入待放队列（作业提交、`more` 追加、在别处失败 / 槽忙后退回）→ 开跑；投机副本不计。
  - `dart tool/heavy.dart --replay[=天数]`：把 history 里在本机跑过的运行按当时的提交时刻与时长，用调度器自己的 `schedPlace` 重排一遍，按固定记账与实测记账各出一份排队统计；只用来比较两种设置（槽数、预算、记账、策略），不是预测（不知道并发变慢、被外包的运行不在内）。`FUSHI_HEAVY_SLOTS` / `FUSHI_HEAVY_BUDGET_MB` 照常生效。
  - `dart tool/sched.dart stop`：让调度器退休（不再接新活、跑完在途的再退）；`dart tool/sched.dart ensure`：确保有一个在跑并打印 pid。
- **关掉调度器**：`CI=true`、`FUSHI_HEAVY=off`、或进程环境里有父进程的授权（`FUSHI_HEAVY_LEASE`，嵌套在 heavy 底下的工具）时客户端进入 off 模式：不连、不起调度器，本机租约立即给（无槽），作业的每一批都交回本机跑。

## 2. 架构

- **单一常驻调度器**（`fushi/tool/sched.dart serve` + `sched_daemon.dart`）是唯一决定「重活何时、在哪台机器跑」的地方。`heavy.dart`、`dist_test.dart`、`pre_push_check.dart`、`flutter_test_failures.dart` 全是它的客户端（`sched_client.dart`，入口统一经 `sched_entry.dart` 的 `SchedEntry`）。
- **状态目录** `<heavyStateDir>/sched`（`%LOCALAPPDATA%/fushi-heavy/sched`，`FUSHI_HEAVY_DIR` 可改）：`endpoint.json`（端口 / pid / protocol / generation / 随机 token / 源码哈希，原子写）、`daemon.lock`（守护进程终身独占，**单实例的唯一保证**）、`launch.lock`（客户端编译并拉起守护进程时持有，两个客户端同时拉起只起一个）、`bin/<哈希>.dill` 与 `bin/<哈希>.res/`（守护进程运行期要用的仓库文件，见下）、`daemon.log`、`tasks.jsonl`。
- **拉起**：没有调度器（或死了、或代数更老）时，第一个客户端把 `tool/sched.dart` 及其传递 import 的源码按「内容 + Dart SDK 版本」算哈希，编成 `bin/<哈希>.dill`（一周前的旧编译删掉），以 `<state>/sched` 为工作目录**脱离**启动——不从 worktree 跑（worktree 可能被删）。守护进程因此**不得按相对路径 / cwd / 脚本位置找任何仓库文件**：它要用的仓库文件（目前只有 trusted 节点拿锁用的 `worker_slot.sh`）登记在 `sched_launch.dart` `kSchedResourceFiles`，拉起时随编译复制到 `bin/<哈希>.res/`、计入源码哈希与行为哈希，经 `--resources=` 交给守护进程、启动时一次读进内存（缺了当场拒绝启动并写进 `daemon.log`）；锁协议属于守护进程，所以用守护进程那份而不是作业快照里那份。外面传进来的路径（线上字段 `cwd` / `worktreeRoot` / `snapshot.repoRoot`、worker 配置、状态目录）一律要绝对路径，相对的直接拒。守卫：`fushi/test/tools/sched_daemon_cwd_guard_test.dart`。Windows 上客户端身处 heavy 的 kill-on-close Job 里，所以用 WMI `Win32_Process.Create` 让守护进程生在所有 Job 之外（2026-11-30 实测 `CREATE_BREAKAWAY_FROM_JOB` 在嵌套 Job 下只跳出最内层，守护进程随 heavy 一起死）；WMI 起的进程不继承环境，`FUSHI_HEAVY_SLOTS` / `FUSHI_HEAVY_BUDGET_MB` / `FUSHI_DIST_CONFIG` 经参数传入。改这三个变量要 `sched.dart stop` 后才生效。空闲 30 分钟（无会话、无任务、无作业）自退。
- **连接即会话，断开即取消**：协议是回环 TCP 上一行一个 JSON（`sched_protocol.dart`，首行 `hello` 带 token）。会话结束（关连接或进程死）就撤掉它的一切：排队的请求离队、本机容量释放、远端批次被杀。客户端只剩一种存活判断：自己的调用方没了（`HeavyCallerWatch`，见 §5）就退出，连接随之关闭。
- **代数与退休**：`kSchedProtocol` 管线格式，`kSchedGeneration` 管行为；**改了消息集或字段必须加代数**（`fushi/test/tools/sched_protocol_test.dart` 按 (protocol, generation) 钉字段快照，字段变了号没变就红）。客户端发现守护进程代数更老就请它退休、再起自己的：退休者放掉 `daemon.lock`、删 `endpoint.json`、拒新活、跑完在途的再退；它持有的本机槽对继任者是 foreign（§7）。**只按代数决定换不换**：源码哈希不一致但代数相同不触发退休（不同 worktree 源码不同，按哈希会互相替换、来回抖）。为了让「行为改了却忘了加代数」写不出来，守护进程的源码（`schedSourceFiles`：`tool/sched.dart`、`tool/sched/` 及其传递 import）去掉整行注释与全部空白后算一个行为哈希（`sched_launch.dart` `schedBehaviourHash`），本代的哈希记在 `fushi/tool/sched/sched_generation.json`（`{"generation", "behaviourHash"}`）；`sched_protocol_test.dart` 比对两者与 `kSchedGeneration`，不一致就红。**改了这些源码后的流程**：行为有变（守护进程 / 策略 / 协议做的事不同了，旧守护进程该被换掉）→ 加 `kSchedGeneration`、把新代数与红测试给出的新哈希写进 json，必要时给 `sched_protocol_test.dart` 的字段快照加一条 `<protocol>/<新代数>`；纯重构 / 只动客户端 → 只更新 json 里的哈希。只改注释或格式不影响哈希。要立刻换掉同代的旧守护进程用 `dart tool/sched.dart stop`。
- **掉线重投**：守护进程中途消失（断线、退休、`SchedFailed`）时入口重连并**重投一次**（租约与作业都幂等）；第二次仍失败才退 71（`kSchedUnavailableExit`），**绝不悄悄改成本机直跑**。
- **本机任务由客户端在授权下执行**：守护进程不跑命令。本机租约回 `granted`（槽号 + 子进程环境），作业里放到本机的批次回 `runLocal`，命令都在客户端自己的进程（及其 Job）里跑；远端批次由守护进程经 ssh 驱动，结果流回客户端。

## 3. 资源模型

- **本机节点 `local`**：
  - **常规槽** = `FUSHI_HEAVY_SLOTS`，否则每 20 GB 内存 1 个、1～4（64 GB → 3）。test / build / 其它占常规槽。
  - **轻槽**：analyze 先占 2 条独立轻槽（编号 100 / 101），满了才占常规槽（2026-10-25 用户反馈 analyze「不怎么吃 cpu 但占住任务槽拖慢测试」；当时测试在 analyze 后面累计排了 11 小时）。
  - **预算**：在跑任务的记账之和 + 新任务的记账 ≤ 预算 = 内存取整 GB 的 **5/8**（64 GB → 40 GB，32 GB → 20 GB；`FUSHI_HEAVY_BUDGET_MB` 覆盖）。2026-10-19 用户拍板按上限记账（3 槽 × 12–16 GB 曾许出 48 GB、桌面提交内存耗尽一起崩）；2026-11-20 用户拍板从一半上调到 5/8（1973 条回放：32 GB 排队 146 h、36 GB 97 h、40 GB 86 h、44 GB 79 h）。再出现提交内存耗尽先 `FUSHI_HEAVY_BUDGET_MB=32768` 退回并记下当时在跑什么。**不看实时可用内存**（2026-10-03 用户拍板删除：忙碌桌面上「可用内存高于预留」常年不成立）。节点完全空闲时单条任务总能放行。读不到内存（macOS）时只按槽数。
  - **记账**（`heavy_budget.dart`，客户端算好随请求带上）：test 按 import 闭包（2026-11-05 实测：只依赖 `flutter_test` 的 1 个文件 3.3 GB、整 app 4 个文件 5.6 GB，其中约 3.3 GB 是 flutter_tools + 平台 kernel）：闭包 ≤1500 文件 4 GB、更大 6 GB，每多一个测试进程 +512 MB；纯 Dart `dart test` 2 GB；整目录 / 读不出闭包记上限 12 GB。analyze 记 8 GB、上限 16 GB（2026-11-10 用户拍板「32 G 起码给到 16 G」，此前 8 GB 上限下 201 次全量 analyze 崩 42 次）。build / 其它记 16 GB。**实测记账**（2026-11-18）：同一记账类（analyze 一类；test 按闭包档 + 进程数）近 14 天在本机有 ≥20 次有效运行（跑满 20 秒、有峰值）时，记最近 200 次峰值的 **p95 + 10%**（取整到 256 MB，不低于固定值一半、不高于上限），开跑前打 `heavy: books N MB instead of M MB`；build / 其它与 `--cap-mb` 运行不测。小测试优先写成纯 Dart 放进 `packages/` 用 `dart test`，省下 flutter_tools 那 3 GB。
  - **同 worktree 互斥**：「本机上写 `build/` 的运行」只有一个判据——`heavy_budget.dart` `heavyNeedFor` 的 `HeavyNeed.worktreeExclusive`（test / build / 其它是，analyze 不是；作业按 `sched_dist_job.dart` `schedJobWritesWorktree` 把 test / itest / build 映射到同一张表）。所有本机执行路径都从它派生、两层都做：**策略层**请求带 `worktreeExclusive`，调度器不让同一 checkout 的两条独占任务重叠——heavy 本机直跑、`pre_push_check` / `flutter_test_failures` 的租约、作业放到本机的每个 test / itest 批次与单任务（analyze / 编译检查），所以同一作业的两个本机批次、同 checkout 的两个作业、作业批次与 heavy 直跑的 test / build 都不会并行；**执行层**运行期间持 `<repo>/.codex-test/heavy/worktree.lock`，只经 `heavy_job.dart` 的 `holdHeavyWorktreeForRun` / `withHeavyWorktreeForRun` 拿（租约走 `SchedEntry.holdHere`，作业本机任务在 `sched_dist_job.dart` 里包住执行器），挡住别的状态目录的调度器与不经调度器的原生库替换（`ensure_native_libs.dart`），子进程经 `FUSHI_HEAVY_WORKTREE_LOCK` 知道锁是父进程的。守卫 `heavy_worktree_writes_guard_test.dart`：本机入口只能是登记过的四个、只经 `holdHere` 或作业拿本机容量；运行的锁只在 `heavy_job.dart` 拿；每个租约请求带 `need.worktreeExclusive`；作业的两个 `SchedJobRequest` 都用 `schedJobWritesWorktree`、执行器只在 `withHeavyWorktreeForRun` 里启动。2026-11-30 前作业的本机批次两层都没做，重新打开过互抢 `build/native_assets`（`sqlite3.dll`）/ `build/windows` 的伪红。
- **远端节点**：`workers.local.json` 里除 `kind: local` 之外的每个 worker 是一个节点（`slots: 2` 是一个节点两个槽），没有内存预算，只按槽。**节点能力 = 探测实测的宿主可执行程序 + 配置里的人工能力**：宿主程序（node、ffmpeg、python、能真起 headless 的 Chrome；登记表 `fushi/tool/test_flow/dist_plan.dart` `kDistHostExecutables`）本机在守护进程启动时探测（`fushi/tool/sched/sched_exes.dart`：PATH / PATHEXT，Chrome 按 `kDistChromeCandidates` 真跑一次 `--headless=new --dump-dom about:blank`，开始服务前探完），远端由带 `executables` 的探测问 `worker_slot.sh exes`（trusted 随探测经 stdin 送脚本；shim 发 `hello <规格…>`，由已装的 `slot.sh` 回 `exes=`），首次探测与之后每 30 分钟问一次；shim / slot.sh 早于这项、不回 `exes=` 的节点当作一个都没有（`--status` 写「not reported」）。人工能力（golden、realdata、itest：`kDistConfiguredCapabilities`）只能配置，写在 `capabilities`（`kind: local` 条目给本机节点）；配置里手填的宿主程序能力照常读入但**不算数**。配置文件由客户端在 `hello` 里告诉守护进程，文件 mtime 变了或换了路径，等远端没有在跑的任务时整组重建。节点速度系数按各批「墙钟 / 权重」的指数滑动平均（`DistSpeed`，新批权重 0.6）在守护进程内存里实测，重启归零。
- **测试要什么宿主程序**：`scanSuiteRequirement` 从测试代码自动识别（按 Dart 词法只看代码）：文件里有 `Process.start/run/runSync` 且代码里出现登记程序名的字符串字面量（map 键 / switch case / 下标不算；先放进变量、候选列表再启动也认）、import 了登记的辅助库（`helpers/node_runtime.dart`、`helpers/unified_ffmpeg.dart`、`helpers/native_registry.dart`）、或出现间接入口记号（`CHROME_EXECUTABLE`、`chromeAvailableVia`、`needsChrome: true`）就要求对应能力；`@Tags` / `tags:` 写能力名照旧有效（兜底扫描看不到的启动方式）。选自动识别不选强制标签：漏标就是只在某台机器上红 / 跳过的伪结果（2026-11-30 `feedback_link_script_test` 直接起 node 被派到没 node 的 wight-mac 判红），识别以「宁可多钉」为准。守卫 `fushi/test/tools/dist_host_exe_guard_test.dart`（并入了原 chrome 标签守卫）：测试按名字启动的程序必须登记为宿主能力或基线程序（`kDistBaselinePrograms`）、按名字启动登记程序的辅助库必须登记在 `helpers`、Chrome 候选与 `worker_slot.sh` / `cdp_client.mjs` 一致、探测参数过得了 shim 与 `slot.sh` 的校验。2026-11-30 全仓 6400 个测试文件里 219 个被识别出要宿主程序（node 196、chrome 45、ffmpeg 9、python 6）。
- **健康探测**：有客户端时每 60 秒对每个远端节点发一次 `hello`（20 秒上限）：连不上、暂停、空闲磁盘低于 `min_free_disk_gb`（worker 没报就按 20）、Flutter 版本读不出都算不健康，**放置前就排除**，探测通了再恢复；作业钉的 Flutter 版本（`fushi/.fvmrc`）与节点不同的也不派。不探测 github / pub 可达性。
- **失败分型**（`_remoteFailed`）：槽忙（锁被别人占着）→ 该槽当作被占 30 秒，连续再忙一次翻一倍、最多 8 倍（`schedBusyBackoffFactor`，批次真拿到槽后清零）；被占期间是节点事实 `SchedNode.busySlots`，**没有预计结束时刻**，hold-back / 最早完成 / 投机 / ETA 都不把它当作「快空了」（代数 9；此前它被当成一个在退避结束时结束的在跑任务，2026-11-30 一个只能在 Windows 跑的单套件作业因此一直为被别的 dist_test 占着的 wight-win 让路、每 30 秒派过去一次又 busy，等了 6 分钟）；连不上 → 节点不健康直到探测通；**prepare 失败 → 同一 prepare key（快照里 pubspec / lockfile / `ci/patches` 的哈希）的作业 30 分钟内不再派到这台（cannotPrepare）**；其它失败 → 这些单元不再派到这台；同一单元在同一台第二次连不上 / prepare 失败也不再派到这台。槽忙不算单元的失败（不进 avoid，同节点别的空槽照用）。一个单元在两台不同机器上都失败后只能回本机（作业允许时）。**「单元还有没有出路」只有一个判定点**（`sched_policy.dart` `schedUnitOutlet`，与放置同一套可行性，加上「每个槽都被别人的运行占着」的节点），守护进程每一轮对每个待放单元都问一次、不缓存结论：再也放不下 → 立刻作为放不下交回（`noNode` 只表示**配置里根本没有**有该平台 / 能力的节点（`schedNoConfiguredNode`，与作业无关），只有这种 Linux 套件才「留给 CI」（`DistNoWorker.forUnit`）；节点存在但对本作业不可用——不在 `--workers` 里、快照没建成所以远端不许、Flutter 版本不同、都失败过——一律算没跑、判红。2026-11-30 前 `noNode` 按「本作业去掉 avoid 后仍放不下」算，Flutter 不符 / 没快照 / `--workers` 排除时 Linux 专属套件没跑也 PASSED）；暂时放不下（能跑的节点都不健康 / cannotPrepare / 每槽都被别人占）→ 自上次真正开跑起累计卡住满 10 分钟（`kSchedStalledFor`，排在自己任务后面等槽不算）就交回。2026-11-30 首次联调一个只能在 Linux 跑的单元在唯一的 Linux 节点失败后永远排队（「1 suites left」），根因是「永不可放」结论在失败前就缓存了、复查又是另一套不看平台的判定；守卫是 `sched_daemon_test.dart`「every unit ends, whatever the nodes do」（随机失败序列下作业总会结束）。
- **checkout 当缓存、锁长期持有**（`sched_remote_ssh.dart`）：每个远端槽的 checkout 锁由守护进程以一个 tenure id 拿一次（shim `lock <slot> <id> 0` / trusted `worker_slot.sh take`，从不等），**跨批次、跨作业一直持有**；空闲 10 分钟或守护进程退出 / 退休 / 配置重载时 `finish` / `drop` 放掉。**哪些槽持着锁只有节点自己记**（`SchedRemote.heldSlots`，在拿锁处登记——`ready()` 与预推都算），守护进程的空闲释放、退出、重载都按它来；只被预推拿过、从没跑任务的槽从第一次看到持有起算空闲（2026-11-30 前守护进程自己另记一份、只在任务开跑时登记，这种槽要等 worker 侧 15 分钟陈旧接管，继任者期间只收到 busy）。锁心跳只由在 checkout 上干活的脚本给，所以批与批之间超过 8 分钟没确认就先以自己的 tenure 再 `take` 一次续上（worker 15 分钟无心跳即接管）。锁丢了就重拿、该槽按冷处理。
- **推送去重与预推**：每个槽记本 tenure 已推过的快照提交（`have`）与已 checkout + prepare 的提交（`warm`）；`ready()` 只在缺这个提交时推（强推到 `refs/dist/<tenure>`，外加 `refs/dist/base`）、只在不 warm 时重新 checkout + `worker_prepare.sh`（依赖没变约 1～2 秒）。作业一提交，守护进程就给**策略认为能接这个作业的**远端节点（`sched_policy.dart` `schedFeasibleNodes`，与放置同一套可行性：健康、作业 nodes、允许远端、Flutter 版本、cannotPrepare、单元的平台 / 能力 / avoid，不看槽空不空）的每个槽**预推**快照（`prefetch`），批次轮到时不用再等推送；接不了的节点不推、也不为它锁槽。快照 = HEAD + 未提交改动，密钥按 HEAD（`dist_snapshot.dart`）。
- **worker 侧**（`fushi/tool/dist_test/worker_*.sh`）：会话绑定、停滞上限、陈旧锁接管、多份原生库缓存不变，见 [dist 规格](../specs/2026-10-24-distributed-unit-tests.md)「worker 上的活绑定会话与进展」。`worker_slot.sh` 现在只有 `take` / `drop`（票队列与 `yield` 已删，`[wait]` 参数接受但忽略）。

## 4. 调度策略（`sched_policy.dart`，纯函数，`--replay` 与 ETA 用同一个）

- **可行性**：节点健康；在作业的 `nodes` 内（`--workers`）；本机要 `localAllowed`、远端要 `remoteAllowed`；单元的平台 / 能力（golden、realdata、itest 与 node、ffmpeg、python、chrome …）；远端 Flutter 版本等于作业的；prepare key 不在 cannotPrepare；单元没在该节点失败过；有空槽（foreign 槽算占用）；本机放得进预算（节点空闲时总放一条）；同 worktree 的独占任务不重叠。
- **公平**：反复挑「在跑的非投机批次最少 → 剩余权重最少 → 最早提交」的作业，给它最好的可行槽；此刻没有节点能接的作业跳过，不挡别人。同目录同命令（运行键）再提交一次时，新提交接管排队中旧请求的位置，旧的以 80 离开（只对还没开跑的）。
- **最早完成**：批次权重 × 节点速度最小者优先；远端槽不 warm 时加 20 秒冷启动。平手时，可外包的 test 作业把本机排最后（留给只有本机能做的事），否则按名字。
- **hold-back**：单单元作业（analyze / 编译检查 / 单套件测试）若某台此刻忙的机器按**本调度器自己在跑任务**的估计会更早空出并更早做完，就不在较慢的节点上开跑。只认这一种估计：别人占着的槽（本机 foreign、远端 busy）、不健康 / cannotPrepare / avoid 的节点都没有可预期的空出时刻，从不作为让路理由（守卫：`sched_policy_test.dart`「only this scheduler's own task estimates are waited for」、`sched_daemon_test.dart`「a remote slot that keeps answering busy never holds a one-suite job back」）。
- **批大小**（test / itest）：`distChunkBudgetMs` 引导式自调度——该节点能跑的剩余权重 × 它的速度占比 ÷ 2，夹在 20 秒～4 分钟墙钟（未测速的节点先领 1 分钟探测批；coverage 一次领满）；切法同旧队列：钉选的先、重的先、至少一个。批与批之间天然可以换作业，不需要让位。
- **内存预留**：一个作业从**第一次**因本机内存被挡起算（之后等待原因变成「槽满」也不重置，直到它有一批开跑，`schedBlockedSince`）超过 5 分钟，就预留它的本机记账，之后别的作业只能在「预算 − 预留」里拿本机容量。记账超过整机预算的作业同样如此：预留后别的作业都进不来，本机排空后它独占运行。（代数 10；此前原因一变成「槽满」就清零，小作业持续进来时大作业永远攒不够 5 分钟。）
- **投机副本**：**只给结论由快照决定的作业（analyze、编译检查，`schedKindSpeculates`）**。作业已无待派单元、某个在跑任务预计还要 ≥90 秒、别处有可行槽能早 ≥60 秒做完、且没有别的作业要用那个槽时，放一份副本；先出结论的算数，另一份停掉；没出结论的一份（本机跑不起来，`localDone.infra`；远端基础设施失败）不停另一份。客户端对每个开跑过的远端批次都会收到结局：有结论是 `remoteDone`，没结论（基础设施失败、槽忙、被停）是 `remoteLost`（代数 11；此前只有一行 note，单次作业的远端副本失败、本机又起不来时永远等那份副本）。每个任务最多一份，不复制副本。测试作业从不投机（代数 10）：同一套件两次运行可能一红一绿或一挂，副本先绿会把原件的红 / 挂盖掉，还会写进 heavy 的绿缓存；跑超时的测试批次按基础设施失败重派。
- **ETA 与 waitMax**：排队中的作业每轮用 `schedEta`（把 `schedPlace` 在模拟时间里往前推，在跑任务按估计结束、不来新活，故意偏乐观）算还要等多久，变了才推一行 `heavy: queued: N ahead, about M min (原因)`。带 `waitMax` 时：已等满就 `not admitted after N s`，已等 + ETA 超过上限就立即 `gives up now: predicted to wait about N more min`，两者都退 75。只管到第一批开跑。

## 5. 入口行为

- **heavy 排队前的检查**：裸 `flutter` / `dart` 按 `FUSHI_FLUTTER` → `FLUTTER_ROOT` → 跑 heavy 的 SDK → `PATH` 解析，版本与 `fushi/.fvmrc` 不符退 2（2026-10-25：PATH 上的旧 SDK 曾编 155 秒后整批装载失败、还污染 hooks_runner）；可执行文件找不到退 127 并写明从哪个目录找的（2026-11-20：74 次失败的 gradle 有 23 次是 `gradlew` 找不到；`./gradlew.bat` 在 cmd 下起不来）；测试入口按包的 pubspec 定（`test_entry.dart`，2026-11-29）：纯 Dart 包里的 `flutter test` 改成同参数 `dart test`，带 flutter 专有参数或在 Flutter 包里敲 `dart test` 退 64。没给 `--concurrency` / `-j` 的 `flutter test` 补 `--concurrency=4`（只管本机，不外传；显式 `-j N` 会给每台 worker 封顶）。
- **本机前置步骤**（真在本机跑之前、排队之前）：`fushi/` 下会编译 app 的命令先用命令自己的 SDK 跑 `gen_i18n.dart`（有戳记，没变化只算哈希）；需要宿主原生库的命令先让 prebuilt 对上源码（`host_native_libs.dart`；对不上又备不出退 69），拿到 worktree 锁后再核一次；app 的 analyze 先跑 `gen_shader_bundles.dart`（pubspec 列了、analyze 不跑 hook）；app 的 release 签名构建在没有 `android/key.properties` 时用本机复用的**检查 key**（首次 keytool 生成在 `~/.fushi/android-check-key/`，拷成 `fushi/android/fushi-check.jks`，key.properties 首行带标记；**不要手工造一次性 key**，2026-11-21 用户；没标记的 key.properties 是真 key，不碰；检查 key 签的包只证明能编过、能打包）；`fushi/android/` 下的 app gradle 先 `flutter build apk --config-only` 重写插件注册与 `local.properties`（pub get / flutter test 留下的 debug 注册表会让 release 编译在 `GeneratedPluginRegistrant.java` 上失败）。
- **可外包判定**（`heavy_offload.dart`，纯函数）：`fushi/` 下 app 的 `flutter test`、`packages/<名>/` 下的 `flutter test` / `dart test`（`--coverage` 含在内，lcov 合并写回本机）、`fushi/` 下的 `flutter analyze`、带 `--check-only` 的编译检查。其余（不带 `--check-only` 的构建、集成测试启动、`dart analyze`、`--update-goldens`、分片 / file reporter、shim 传不过去的参数）只在本机。可外包且有 worker 配置时提交为调度器作业：test 拆成 suite 批次由调度器放到任意节点（**本机也是节点**，`runSchedTestJob`），输出与末行同 dist_test；analyze / 编译检查是单任务（`runSchedSingleJob`），放到别处时末行 `DIST ANALYZE: ran on <节点> in Ns -> exit N` / `DIST BUILD: ...`，放到本机就按下一条照常跑。**编译检查远端红了，只在本机允许参与（不是 `--no-local`、在 `--workers` 里）且本机平台能编这个目标时在本机再编一次，本机结果算数；否则远端的红就是结论**（`sched_dist_job.dart` `schedLocalRecheckBar`；2026-11-30 前一律本机重建，macOS 构建在 Windows 上放不下、退 75「NOT RUN」，真红被吞，还绕过了 `--no-local`）；远端绿直接采信。外包测试的判绿：首轮结果定结论，红的 suite 再到别的机器跑一次只用于报告分型。按名字 / tag 过滤时单批零执行不算红，只要求整次至少执行 1 条。
- **本机授权路径**：不可外包、`--here`、`FUSHI_HEAVY_OFFLOAD=off`、没有 worker 配置（`FUSHI_DIST_CONFIG` 指向不存在的文件会打一行说明）时，heavy 向调度器要一个本机租约（`lease`），拿到授权后在自己进程里跑命令。排队期间调用方没了就关连接离队（78）。
- **Job Object**（Windows，`heavy_job.dart`）：heavy 一开始就把自己放进 Job：整棵树**低于正常优先级**、内存封顶（类型上限或 `--cap-mb`）、heavy 退出时残留的 `flutter_tester` / gradle daemon 全部被杀。作业的本机批次各自再开一个嵌套 Job（`HeavyStepJob`）；`pre_push_check` 每个步骤也有自己的 Job 和自己类型的上限（2026-11-29：此前全量 analyze 跑在 test 的 12 GB 下，两次 0xC0000409）。末行报峰值，撞上限明说 `MEMORY CAP HIT`——那种红先当资源问题收窄范围再判。
- **运行守护**（`HeavyRunGuard`）：调用方没了（Windows 上 heavy 的控制台进程列表读到 0，连续两次才算；启动时就没有控制台的 CI / 服务不判）→ 杀树退 78；持槽时整棵树 30 分钟累计不到 1 秒 CPU → 判挂死退 76。起因（2026-11-20）：TaskStop 杀不到经 Git Bash `dart` 脚本起的 heavy，孤儿 heavy 轮到后把命令起进已死的控制台，`0xC0000142` 成串崩。
- **加载停滞**（`suite_load_stall.dart`，2026-11-29）：test 运行有 suite 在加载、6 分钟既没有 reporter 事件、Job 也没用 CPU（一分钟内不到 1 秒）→ 结束、打 `suite load stalled: ... while loading <套件>`、重试一次，再卡就红。heavy 经旁路 `--file-reporter json:<状态目录>/load-watch/…` 读事件、整条重跑；`pre_push_check` / `flutter_test_failures` 只重跑没跑完的套件。只看事件不够：内存耗尽时冷编译 13 分钟没事件但一直吃 CPU。
- **analyze junction**（Windows，2026-11-20）：本机跑的 `flutter analyze` / `dart analyze` 经 `<状态目录>/analyze-<槽号>`（轻槽 100 / 101 的固定 junction，`mklink /J` 指向当前 checkout）在同一相对位置跑，analysis server 按绝对路径的磁盘缓存因此跨 worktree 保持热（实测墙钟约省 20%、CPU 约省 24%）；输出里的 junction 路径写回真实路径；路径上若是真目录就不碰、退回真实路径。`FUSHI_HEAVY_ANALYZE_VIA=off` 关闭。
- **退出码表**（heavy；dist_test 用其中的 0 / 1 / 64 / 71 / 72 / 75 / 78 / 124 / 130）。**唯一定义在 `fushi/tool/test_flow/heavy_exit_codes.dart` `kHeavyExitCodes`**，下表由它渲染（`renderHeavyExitCodeTable`），守卫 `fushi/test/tools/heavy_exit_codes_test.dart` 比对两者、并禁止 heavy / dist_test / flutter_test_failures 直接写数字退出码。2026-11-30 前单作业没有节点能跑、作业事件流没结束就断开都退 75，子代理当成「等不完」重排：

  | 码 | 含义 | 末行 / 输出 |
  |---|---|---|
  | 0 | 成功（含 `CACHED PASS`） | 本机：`heavy: <命令> -> exit 0, slot N, waited N s, ran N s, peak N MB of N MB cap`；作业：`DIST ... VERDICT/ANALYZE/BUILD` |
  | 1 | 作业判红（命令自己的其它非零退出码原样透传） | 同上 |
  | 2 | SDK 版本与 `.fvmrc` 不符 | SDK 检查的说明 |
  | 64 | 用法错误、测试入口不匹配、作业无法规划 | `usage: ...` / `heavy: ...` |
  | 69 | 原生库与源码不符且备不出 | `heavy: <原因>` |
  | 71 | 调度器连不上 / 起不来，或本次运行两次中途消失（含作业的事件流没结束就断开） | `heavy: scheduler unavailable: ...; not running <命令>` / `NOT RUN - scheduler: ...` |
  | 72 | 没跑：没有节点能跑它（没有该平台 / 能力的节点，或候选节点都被本次排除：`--workers` / `--no-local`、远端没有快照、Flutter 版本不同，或都失败过）。**不是等不完，重排也没用**，改节点或参数才行 | `DIST ...: NOT RUN - no node can run it: ...` |
  | 75 | `--wait-max-min` 到点或预测等不完（含 worktree 锁 / 原生库锁的等待）；可以稍后重排 | `gives up now: predicted to wait about N more min` / `not admitted after N s` |
  | 76 | 整棵树 30 分钟无 CPU（挂死） | `heavy: <命令>: nothing this run started used any CPU time for 30 min ...` |
  | 78 | 调用方已不在 | `heavy: the caller is gone (...)` / `whoever started this run is gone ...` |
  | 80 | 被同目录同命令的新提交接替 | `superseded by a newer run of the same command` |
  | 124 | `--max-minutes` 到点 | `heavy: <命令> still running after N min; killing it` / `VERDICT: FAILED - over the N min limit` |
  | 127 | 命令起不来 / 找不到 | `heavy: cannot start ...` |
  | 130 | 作业被 Ctrl-C | `heavy: interrupted; ending <命令>` |

## 6. 绿结果缓存

- **做法（2026-11-22）**：test / analyze 退出码 0 后记在 `<状态目录>/results/<key>.json`，key = 工作树内容（临时 index 拷贝 `git add -A` + `git write-tree` 的 tree 对象，含未跟踪文件、遵守 `.gitignore`，不碰真 index）+ 解析后的命令（含 SDK 路径）+ 相对 checkout 的运行目录 + 会改变结论的项目变量（`FUSHI_*` / `SRS_*`，不含 `FUSHI_HEAVY*` / `FUSHI_DIST_*` / `FUSHI_BUG_*`）。同内容同命令（**任何 worktree**）再跑直接打印 `CACHED PASS` 和上次的末尾输出行（输出走管道时才抓得到），退出码 0，不连调度器。命中记一行到 `<状态目录>/cache_hits.jsonl`（`savedS`）。作业形式（外包）的绿结果同样记。实现 `heavy_result_cache.dart`。
- **不缓存**：红结果、build / other、调用方要读产物或机器输出的命令（`--coverage`、`--update-goldens`、`--file-reporter`、JSON reporter、`--machine`、analyze `--write`、`*_WRITE` / `*_OUT` / 预览截图类变量）、被 `--max-minutes` 截断的；`--no-cache`、`FUSHI_HEAVY_CACHE=off`、CI、`FUSHI_HEAVY=off` 整体关闭。有效期 7 天。
- **为什么**：11-15～11-21 本机 test 排队 86 h、运行 45 h；带显式文件的测试命令 30% 是同一代理原样重跑，另有 1200+ 条是同会话别的代理已跑过的（审查代理 536 条）。
- **判绿**：`CACHED PASS` 等同于绿，引用它打印的末行（含执行数）作证据；怀疑 flaky 才 `--no-cache` 重跑并写明理由。

## 7. 观测

- `<状态目录>/sched/daemon.log`：守护进程的一切决定与错误（节点健康变化、foreign 占用、`gives up`、远端失败、配置重载、退休），超过 4 MB 截掉较旧的一半。异常从不吞：处理消息出错 → 该请求 `failed`；放置轮出错（策略 bug）→ 所有还在等的作业 `failed`，不会无限排队。
- `<状态目录>/sched/tasks.jsonl`：每个结束的任务一行（作业、类型、会话用途、节点、槽、节点槽数 `nodeSlots`、单元数、入队 / 开跑 / 结束时刻（入队 = 单元最近一次进入待放队列）、记账、结局 `outcome`、退出码、基础设施原因、是否被杀、是否投机、峰值）；`--stats` 的节点部分读它，超过 4 MB 截掉较旧的一半。
- **状态目录日志一律有上限**：`daemon.log`、`tasks.jsonl`、`history.jsonl`、`cache_hits.jsonl` 都只经 `fushi/tool/test_flow/bounded_log.dart` 的 `appendBoundedLog` 追加（一次写一整行，超过 4 MB 从行首截掉较旧一半）。守卫 `bounded_log_test.dart` 扫 `fushi/tool/` 下所有 `FileMode.append`：除这个 helper、只开不写的锁文件和单次运行目录里的日志（`sched_dist_job.dart`）外一律红——曾经 `tasks.jsonl` 没有上限。
- `.codex-test/dist/<runId>/run.log` 与 `batches.jsonl`：每个作业打印的每一行，及每个批次（本机或远端）的节点、单元、起止、退出码、结果；另有 `summary.md`、`batch-<id>.<节点>.jsonl|.stderr.log`、`timings.<节点>.json`。
- `<状态目录>/history.jsonl`：每次 heavy 运行一行（类型、地点、排队、运行、退出码、记账、`staticMb`、峰值、`cwd`；`pre_push_check` / `flutter_test_failures` 的行带 `via`），超过 4 MB 丢较旧一半；实测记账与 `--replay` 读它。带 `via` 的行不算实测记账样本；`via=dist-local` 只在 2026-11-30 以前的行里。

## 7b. 本机授权由干活的进程持有（代数 8）

- **原因**：2026-11-30 守护进程崩溃后，它发出的本机授权还在跑，下一个守护进程看不见，又把同一份槽与内存发了出去。
- **做法**：守护进程给出本机授权（租约 `granted`、作业 `runLocal`）时在 `<heavy>/` 写 `grant-<守护进程标记>-<任务>.json`（slot-N.json 格式加 `slot`），并在消息的 `hold` 里给出同名 `.lock`；拿到授权的客户端进程（heavy.dart / dist_test.dart）自己锁住它（`sched_launch.dart` `SchedGrantHold`），租约 `release`、作业 `localDone` 之前先放锁、删文件。任何守护进程（`compat` 关着也一样）扫到被别人锁着的 grant 文件就记为 foreign，占它的槽并按登记的记账计入预算。授权消息发出到客户端加锁之间文件还没人锁：每个守护进程从启动到退出（含退休期）都锁着自己的 `grant-<标记>.alive`，签发方还活着的未领取授权同样记为 foreign（代数 10；`.alive` 在 `admission.lock` 下建并加锁（代数 11），与删无人持有 `.alive` 的扫描互斥；此前这段空窗只靠兼容层的 slot 文件挡着，继任者会把它当没人持有删掉、重复授予）；签发方在任务结束时删掉没人领取的 grant 文件（客户端加锁前断线不留残余）。签发方已不在、又没人锁着的才是持有者已放手或已死，直接删；没人锁着的 `.alive` 同样删。自己的在跑任务的 grant 文件不算 foreign。退休交接时同一槽既有旧守护进程的 slot 文件又有客户端的 grant 文件，按槽只算一次。
- **没做的**：不让客户端向新守护进程「重新登记」授权——占用的真相是持有者手里的锁，新守护进程看锁即可，另立一份登记会和锁不一致；代价是孤儿授权在新守护进程的 `--status` 里显示为 foreign、它的 `release` 记录随旧守护进程一起丢失（heavy 自己的 `history.jsonl` 照记）。还没 rebase 的旧 heavy.dart 不认 grant 文件，旧守护进程死后它可能拿到孤儿授权的槽号，这属 §8 过渡期的已知缺口。

## 8. 过渡兼容层（待删）

- **原因**：没 rebase 的 worktree 仍跑旧 `heavy.dart`，它靠 `<heavy>/slot-N.lock` 文件锁与 `slot-N.json` 记账准入。
- **做法**（`sched_daemon.dart` 文件头 TRANSITION LAYER，`compat` 默认开）：守护进程每给出一个本机授权，就在 `admission.lock` 下拿对应的 `slot-N.lock` 并按旧格式写 `slot-N.json`，旧工具因此看到槽被占；每 2 秒扫一遍被别人锁着的 slot 文件，记为 foreign——占常规槽，并按其登记的记账（没有就按 16 GB）计入预算。退休中的守护进程持有的槽对继任者也是 foreign。
- **影响范围**：只有本机准入；远端节点不经这一层。它不承担调度器自身的正确性——授权在途的空窗由 §7b 的 `.alive` 锁覆盖（代数 10），删掉这层不会重复授予。
- **清理条件**（登记在 [BUG-5648](../bugs/BUG-5648-sched-compat-layer-cleanup.md)，可逐条检查）：① `git worktree list` 里每个 worktree 的 `kSchedGeneration`（`fushi/tool/sched/sched_protocol.dart`）≥ 10（没有还跑旧 `heavy.dart` 的 checkout，也没有不认 `.alive` 的代数 9 守护进程）；② 最近 7 天的 `<状态目录>/sched/daemon.log` 里 `foreign slot holders:` 行没有标签不以 `sched:` 开头的持有者（`grep -oE "slot [0-9]+ [^;]*\(pid" daemon.log | grep -v " sched: "` 为空）。两条都满足后删 `_takeLocalSlot` 的文件锁、`_scanForeign` 里的 slot 文件分支与 `compat` 选项（spec 第 3 期）。

## 9. 朋友机器（`ssh-shim`）

- **旧 shim 不用重装也能接**：守护进程按 `lock <slot> <id> 0` 拿锁，旧 shim 只认两个参数时自动退回两参数形式；没装 `slot.sh` 的 shim 把锁的主人自己当 busy 时也认作仍是自己的；旧版带票队列的 `slot.sh` 在只有调度器一个调用方时照常工作（`[wait]` 为 0）。`hello` 没报 `min_free_disk_gb` 时按 20 GB。
- **建议对方重跑一次 `worker_setup.sh` / `worker_setup.ps1`**（不是必须）：装上去掉票队列与 `yield` 的新 `slot.sh`、`hello` 报自己的 `min_free_disk_gb`、**`hello <规格>` 转给 `slot.sh exes` 报宿主程序**（不重跑的 shim 节点拿不到 node / ffmpeg / chrome 能力，只接不需要它们的套件）。**必须重跑**的只有一种：shim 早于 2026-10-30、不认 `analyze` 动词（这台就接不了 analyze）。`SchedProbe.setupWhy`（「shim 太旧需重跑 worker_setup」）字段存在但目前没有任何地方填，`--status` 不会提示这件事。
- 集成测试（`itest`）永远不经 shim。依赖的 git 包需要对方能直连 github 拉取：离线推送依赖未实现（见 spec「与实现的差异」），拉不到时 prepare 失败，该 prepare key 30 分钟内不再派给这台。

## 历史

- 2026-10-01～11-29 的机制是「N 个互相抢的协调者 + 文件锁共识」：`heavy_lease.dart` 的机器级文件锁槽位与排队票（越过放不进预算的队首、同键接替标记文件、持槽者守护）、`heavy_offload_rival.dart` 的本机 / 远端认领竞赛（每 60 秒重问）、`heavy_wait_estimate.dart` 的排队预测放弃、`dist_breaker.dart` 熔断文件、`dist_stop.dart` 停止器、`dist_workers.dart` 的本机 dist worker 整轮租约、worker 侧 `worker_slot.sh` 票队列与批间 `yield`，以及 `dist_test.dart --offload` / `--offload-claim` / `--busy-retries` / `--config`。
- 7 天实测：本机排队 63 h 45 m，远端利用率约 7%，远端问询近一半回答 busy 而别的机器空着，朋友机器 7 天跑批 0～1 次——根因是没有全局视图、调度单位是「一次运行」而不是「一个任务」，2026-11-30 用户「从根本上重新设计」后全部删除，换成本文的常驻调度器。数据、根因与删除清单见 [2026-11-30-compute-scheduler-redesign.md](../specs/2026-11-30-compute-scheduler-redesign.md)；更早各轮的细节在 git 历史里本文件的旧版本。
