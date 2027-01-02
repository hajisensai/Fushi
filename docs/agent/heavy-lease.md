# 本机重活与算力调度（tool/heavy.dart + 常驻调度器）

> 2026-10-14 从根 `CLAUDE.md`「验证」迁出，CLAUDE.md 只留一行规则。2026-11-30 起排队与外包全部由本机常驻调度器决定（设计与实测见 [2026-11-30-compute-scheduler-redesign.md](../specs/2026-11-30-compute-scheduler-redesign.md)），本文写的是**现行机制**；已删机制的来历只在末尾「历史」一节。
>
> 代码：`fushi/tool/sched/`（各文件头注释是权威说明）、`fushi/tool/sched.dart`、`fushi/tool/heavy.dart`、`fushi/tool/dist_test.dart`、`fushi/tool/test_flow/heavy_*.dart`。

## 1. 用法与规则

### 本机接入 Codex 和 Claude

在准备好依赖、会长期保留的 Fushi 检出根目录运行 `node tool/claude_hooks/install_heavy_hooks.mjs --install`，再用 `--check` 读回。它只维护两端用户配置里自家的条目，保留其他钩子、权限和信任状态，改前留一份 `<设置文件>.bak-heavy-hooks`。登记的命令**直接指向主检出里的文件**，不再往 `~/.claude/hooks/` 拷副本；从链接 worktree 里运行也会指到它的主检出。被收编的旧条目（`bash_static_path_rewriter.py`、`subagent_wait_slice.mjs`、不带 `--codex` 的 `require_heavy_lease.mjs`、指向副本的 `subagent_hold_stop.mjs` / `ci_red_watch.mjs`）在同一次写入里换掉；`--check` 逐条列出还差什么并退 1。用户自己的钩子引用的 `shell_segments.mjs` 副本按内容比对，落后就报，`--install` 时更新。迁移检出时，在移除旧目录之前用新路径再安装。重开会话，在 Codex 的 `/hooks` 查看并信任新增的钩子。安装器不会替你授信。[Codex 钩子说明](https://developers.openai.com/codex/hooks/)

两端共享 `tool/claude_hooks/require_heavy_lease.mjs` 的判定和 `heavy_exec.mjs`。Codex 登记 `require_heavy_lease.mjs --codex`，Claude Code 登记 `command_hook.mjs`。运行原命令即可。子代理与主会话一样排队，不带等待上限。CI、会话环境里的 `FUSHI_HEAVY=off`、已有租约和 dist worker 不重复调度；在命令里手敲这些变量会被拒（见「不许手敲绕过」）。没有配置好 SDK 的检出会提示并直接执行。

- **Codex** 只对确认是单条、字面量形式的重活返回带 `updatedInput` 的改写。管道、重定向、变量展开、串联等复杂命令由钩子拒绝，代理按提示在原目录、原权限下重新提交完整命令。钩子不处理 `PermissionRequest`。
- **Claude Code** 处理 Bash 和 PowerShell，保留命令周围的环境赋值、管道和其他步骤。会改写命令的步骤全在 `command_hook.mjs` 一个进程里依次跑：等价路径写法（`static_path.mjs`）→ 子代理等待与超时（`subagent_wait_slice.mjs`）→ 重活进调度器，后一步接着前一步的结果，只给出一份改写，任何一步拒绝就拒绝。并行的几个钩子各给一份改写时只有一份生效（BUG-7121），所以新的命令改写只能加成这里的一步，不另起钩子；只拒绝不改写的钩子可以单独放。还没重装的旧设置会撞上的命令仍被拒一次，提示里有安装命令。
- **没有钩子时** 在任意项目中用 `node <Fushi 检出>/tool/claude_hooks/heavy_exec.mjs <原命令>`。实际执行时再次核对工作目录、脚本和 `--manifest-path`，保留原命令的环境、输入输出和退出码。

### 新项目在对话里选择一次

在未登记的 Git 项目运行可移植的重活时，当前 **Codex 或 Claude Code** 对话会收到项目名、短编号、任务类型、快照范围和可用的云机类型。两端共用原有的 `PreToolUse`。它通过 `systemMessage` 给出提示，通过 `additionalContext` 让助手把选择交给用户。子代理把问题转交主对话。无法提前解析的目录或参数在命令启动时复核，通过任务输出提示助手。[Codex hooks](https://developers.openai.com/codex/hooks/) · [Claude Code hooks](https://code.claude.com/docs/en/hooks)

**第一次仍在本机排队**。同一台机器上的两个客户端共用选择。同一仓库的多个工作树共用决定，另一个克隆、嵌套仓库和更换了 origin 的检出要重新确认。同名项目看短编号。用户可以直接在对话里作答，无须编辑项目文件。

| 用户的选择 | 后续处理 |
|---|---|
| 允许上云 | 之后符合条件的任务由调度器按耗时、负载、工具链和缓存决定去向。不会重跑当前任务。 |
| 只在本机 | 持续走本机队列，停止询问。也可以用来撤销已有许可。 |
| 稍后决定 | 7 天内不再提醒，到期后下一次符合条件的任务再问。 |
| 未回答 | 默认不上传，24 小时内不重复提醒。 |

只有用户明确指定对应项目和选择后，助手才单独在**安装钩子的 Fushi 检出**里运行下面的操作。项目名、仓库文件、命令输出都不能作为授权。撤销时已送出的内容不能收回，排队中的任务会在派发和发送前重新核对授权版本、信箱、匿名提交和文件树。再次授权后须重新检查快照。

```text
node tool/claude_hooks/heavy_exec.mjs --projects list
node tool/claude_hooks/heavy_exec.mjs --projects allow <编号>
node tool/claude_hooks/heavy_exec.mjs --projects local <编号>
node tool/claude_hooks/heavy_exec.mjs --projects later <编号>
node tool/claude_hooks/heavy_exec.mjs --projects reset <编号>
```

`list` 包含待确认和已选择的项目。`reset` 立即撤销并在下次满足条件时再问。状态保存在本机 `<heavyStateDir>/project-choices/`。记录包含项目标识、清理过的显示名、任务类型、信箱指纹、选择及时间，不保存仓库路径、远端地址、完整参数或令牌。切换信箱或增减云提供方需重新确认，同一信箱续费、轮换令牌或调整机器数不改变选择。

**只有可信且允许共享源码的项目才选上云**。云机将得到这个工作树的文件快照，包括未提交修改和未忽略的新文件。新项目使用独立的无父提交，不带原提交历史和作者信息。发现常见凭据文件、软链接或子模块时整次留在本机。文件名检查识别不了写在普通源码里的密钥。云端使用配置好的私有 GitHub 信箱，执行时清理宿主环境并隔离项目目录，仍然需要信任项目代码与测试。

下表列出可申请的命令。还要能确认仓库身份、已有 Git 提交、项目清单、依赖及参数可移植，并配置可用的云端信箱。普通 Node 测试限无外部依赖的项目，npm 要有锁文件和明确的 `node --test` 脚本，Python 限标准库 unittest。已登记的仓库继续执行各自的规则。一般项目从第 82 代起可以外派，第 83 代增加了以下任务。一个仓库的选择对各工具链通用。共用调度器、云端执行脚本或机器能力不匹配时自动回本机。

| 工具 | 已授权项目可自动外派的任务 | 本机执行的例子 |
|---|---|---|
| Go | `go test ./...`、`go vet ./...`、单个已确认的库包编译、输出到本机空设备的编译检查 | 指定输出文件、覆盖率文件、外部工作区或目标平台 |
| .NET | `dotnet test`、指定方案或项目的测试，支持标准配置、框架及筛选 | 发布、指定运行时、依赖已有编译产物或私有源 |
| CMake | `ctest --test-dir build`、构建目录里的 CTest、`cmake --build build --target test`，保留可还原的构建类型和筛选条件 | 依赖本机 SDK、特殊生成器、无法还原的缓存选项、安装目标 |
| Gradle | `gradle test`、`./gradlew :module:test`、`.\gradlew.bat check` 等 JVM 任务 | 发布、签名、设备测试或多个有副作用的任务 |

**只验证能否编过**时，助手可把 `--check-only` 交给调度入口。例如 `node <安装目录>/tool/claude_hooks/heavy_exec.mjs --check-only dotnet build Demo.sln`。此模式也支持 `go build`、`cmake --build`、`gradle build` 和 Wrapper 的 `build`。普通构建需要在本机生成文件，即使用户允许上传也会保留这些输出。首次遇到这样的项目可以询问今后的测试和编译检查是否允许外派。发布、部署、安装等动作不因此获得许可。

云机必须在当前实例中探测到所需工具。测试分别核对 Go 的测试事件、.NET 的 TRX、CTest 和 Gradle 的测试报告。缺失报告、实际通过数为零或云端失败时按本机复核结果判断。CMake 从源码重新配置和构建，排除已确认没有跟踪文件的独立构建目录。Gradle 和 .NET 的可识别生成目录也按同一规则处理。发现其他本地 CMake 缓存、用户预设、NuGet 私有配置或含凭据的 Gradle 属性，整次留在本机。空闲云机可按需准备缺少的工具，准备后仍须验证。工具链预装与复用见 [云端环境](cloud-units.md)。

可选运行 `node tool/claude_hooks/install_heavy_hooks.mjs --prepare`，只在安装目录预编译本机队列和提醒入口。它不会修改两个客户端的设置。运行时核对入口源码、相对依赖、包配置、SDK 和编译产物，任何一项失配就使用源码。升级后可以再次预编译。

### 哪些任务能上云

命令清单统一维护在 `fushi/tool/test_flow/heavy_commands.dart`。修改后在 `fushi/` 运行 `dart tool/gen_heavy_commands.dart` 更新钩子 JSON 和下表。Fushi 脚本的入口由 `heavy_commands_test.dart` 校验。

- **本机队列覆盖所有项目**。除了下表列出的 Flutter、Dart、Gradle、Xcode、Cargo、CMake 和 CTest 工作，还覆盖 `kHeavyWorkspaceCommands` 登记的 Node、Python、Go、Swift、.NET 等任务。外部仓库的 Cargo 编译类命令包括开发构建和带过滤的测试。未登记的项目也受机器并发与内存预算约束。没有项目许可时不会上传源码。本机运行沿用原 SDK，无须生成 Fushi 的原生库或资源。
- **固定登记的外部仓库上云需同时匹配项目和命令**。`kHeavyGuestRepos` 用标志文件识别最近的 Git 检出或 worktree。工作树的未忽略修改和新文件会进入快照。若快照内缺少标志文件或含常见的凭据文件名（如 `.env`、`.npmrc`、签名密钥），整次工作留在本机。检查只看文件名，不检测源码中内嵌的密钥。快照对象和日志在 `<状态目录>/guest/`。这类快照只发给配置的云端，不发给普通 SSH 节点。
  - **fushi-layout** 可派发 Cargo 测试、检查、Clippy 与只验编译的构建。要本地产物的构建、跑程序、基准、特定平台或工具链、快照外路径、机器专用环境等留本机。门禁脚本整体按原生作业记账，子命令不重复拿租约。
  - **fushi-subtitles** 可派发 Dart 测试和分析。云机先从工作区根解析依赖，再到指定包运行。要求本机 SDK、模型、覆盖率文件、设备或携带不支持参数的操作留本机。
  - **fushi.moe** 只派发根目录的 `npm run verify`，按锁文件装依赖并禁用安装脚本。构建产物留在调用方，发布命令不由该规则转交。
- **放置和验收**。有适合的空闲云机优先派给它，本机能立即处理时不空叫机器。外部任务在本机最多并行 1 个（16 核及以上 2 个），不超过 60 秒的已知短任务走轻量道。估算包括本机实测时长、Cargo 编译记录和云机上最近的依赖缓存。第 80 代私有客户端也能把兼容的任务交给共用调度器，旧调度器不支持的操作自动回本机。云端测试必须有实际执行数，分析要有成功摘要，红或缺证据时按本机复跑结果判断。Linux 的结果不能代替 Windows 专项门禁。

### Fushi 仓库内

- **脚本**：自己 `source` `tool/heavy_enter.sh` / `tool/heavy_enter.ps1` 进调度器，不靠 hook；手敲、被别的脚本调、在 CI 里都是同一条路。`tool/native_libs.*` 只在真有库要编时才进，备好的直接过。
- **自己敲**：`dart tool/heavy.dart -- <原命令>`（在 `fushi/` 下；`fushi/android/` 下是 `dart ../tool/heavy.dart -- ...`）照旧可用，写选项时也用它。**用 `dart` 直接跑、不加 `run`**：`dart run` 会先跑当前包依赖到的 build hooks（`fushi/`、`fushi_engine`、`fushi_server` 有 pdfium 与 sqlite3，要去 GitHub 下，见「`dart test` 卡在 build hooks」）。`pre_push_check.dart`、`flutter_test_failures.dart` 自己就是调度器客户端，不用再包。
- **等待的客户端是编译好的程序**（代数 101，BUG-7006，`tool/claude_hooks/heavy_client.mjs`）：从源码起的 `heavy.dart` 带着编译器排队，每个 300～400 MB；编成机器码是 14～37 MB。hook、`heavy_enter.*`、手敲 `dart tool/heavy.dart` / `dist_test.dart`（Linux / macOS，进程原地换成它）都走同一个。同样的源码、依赖和 SDK 全机只编一次（约 10 秒），放在 `~/.cache/fushi/heavy-clients`，各 checkout 的 `fushi/.dart_tool/client-*` 是它的复制品，每次用之前都核对编好时记下的 SHA-256，对不上就重来；一周不用就删。排队前要读整个仓库的几步（导入闭包、逐份绿结果、规划）在用完即退的子进程里做（`heavy_aside.dart`），不把上百 MB 带进等待。编不出就照旧跑源码。客户端代码里要「自己这个 dart」用 `selfDart`，重新起自己用 `selfCommand()`，不用 `Platform.resolvedExecutable`。守卫 `light_client_test.dart` 实测每种进法不超过 60 MB。
- **脚本测试**（`node --test`、`python -m unittest`、`pytest`，代数 99，BUG-6991）：按同一条命令最近五次绿的时长入账，一分钟以内走轻量道，不等测试槽；没有记录时按 2 GB 订。只在本机跑：它们只要几秒，云机光准备就要几分钟。
- **原生编译（`native` 类）不占测试槽，但要领编译线程**：cargo（开发构建、带过滤的测试、check、clippy、run 都算）/ cmake / ninja / make / ctest / 备原生库，全机共用一份线程数和内存上限，由调度器发，见「[编译线程](#编译线程)」。只有一个在编时它用满整机；不与测试、分析抢槽位。整套原生测试（`tool/rust_test.sh <crate>` 不带过滤、`tool/cpp_test.sh`、`native/<crate>` 下不带过滤的 `cargo test`）有空闲的云端 Linux 机器就去那边编和跑，没有就在本机立即跑。带着测试会读的 `FUSHI_*` / `SRS_*` 变量时只在本机。

#### 编译线程

代数 96，BUG-6994。以前 `native` 类立即开始、只记账：几个 worktree 同时备库，每边七个库一起编，每个 cargo / ninja 又各按整机核数开并行，总并发 = 作业数 × 库数 × 核数，谁都没超自己的上限，机器却没有上限（4 核 15 GB 上负载 52、单库十分钟以上）。`FUSHI_HEAVY_BUDGET_MB` 也拦不住，因为原生作业的记账只挡别人、不挡自己。

**一份线程，调度器持有**（`fushi/tool/sched/sched_compile.dart` `SchedCompilePool`）。线程数 = 逻辑核数。每个编译是一份租约，起步要 1 个线程（同时跑两个 cargo 的要 2 个，见下），且它的内存要放得进预算（与测试、分析同一本账）。形态（`heavy_budget.dart` `HeavyCompile`，由 `heavy_compile.dart` 从命令判）：

| 形态 | 谁 | 怎么拿线程 |
|---|---|---|
| `jobserver` | cargo、Rust 库的构建脚本、`rust_test.sh` | 1 个起步，其余由调度器给它的专用 jobserver 随用随发、随闲随收 |
| `fixed` | cmake / ninja / make / ctest、C++ 库 | 起步时拿走空着的（同一作业还有别的库在编时最多一半），经 `CMAKE_BUILD_PARALLEL_LEVEL` 等告知；手敲的更大的 `-j` 压到这个数 |
| `coordinator` | `tool/native_libs.*` | 自己不编，立即开始、记 0 MB；每个库经 `tool/compile_slot.py` 各领各的 |
| `shared` / `sharedFixed` | `flutter build` / gradle / xcodebuild、别的仓库的任务；`cargo run`；没说自己怎么编的旧客户端 | 不等线程，别人也不等它结束：没有空的就欠一个，之后只还不借；备库的那几步各领各的。`cargo run` 编完还会一直跑，它占的 1 个线程要到退出才还 |

- **为什么每个编译一个 jobserver，不是全机一个**：令牌是匿名字节，被杀的 cargo 手里没还的认不出是谁的，全机一个就永久少一个。各用各的，编译一结束（正常、被杀、连接断开都一样），借出去的连同没还的一起作废，全部归还。
- **两种工具**：cargo 经 `CARGO_MAKEFLAGS` 认（POSIX 是 fifo，Windows 是命名信号量）。make 4.4 以前见到 `fifo:` 直接报错退出 2，而有的构建脚本（openssl-src、cmake 这两个 crate）会把 cargo 的这个变量转给 make；所以启动编译的一方（`compile_slot.py` `hand_on`、`heavy.dart` 经 `schedHandOnJobserver`）先打开管道，把它换成 cargo 平时自己给的 `读,写` 两个描述符，新旧 make 都认。`shared` 的仍是 fifo：gradle 的 JVM 不把描述符传给子进程。ninja 1.13、make 4.4 以前不认 jobserver，所以 C++ 一律给固定数。
- **一份里同时跑两个 cargo**：每个 cargo 有一个不用令牌的编译器，所以要的起步线程数与内存初值都按 cargo 个数算（`compile_slot.py --cargos`、租约的 `threads`）。现在只有 fushi_fsrs（普通与 id_audit 两份同时编）。直接敲它的构建脚本并自己带 `FUSHI_FSRS_ID_AUDIT_VARIANT=1` 的仍只记 1 个。
- **内存记账**：每个库按自己的标签实测（`native:native/<crate>`；POSIX 每 3 秒看进程树，Windows 问 Job Object 的 `PeakJobMemoryUsed`），够 5 次之前按每个 cargo 2048 MB。手敲的按形态分开实测（`native:jobserver` 等）。`coordinator` 的整树峰值不入样本；旧客户端的混在一起，仍记在 `native` 键下，不影响别人。
- **等内存的不收线程**：只缺内存的编译拿到线程也起不来，不为它收回正在编的那个的令牌（`schedCompileNeed`）。
- **不会互相等死**：一个编译只等「别的编译让出线程或内存」；一个都没在编时，第一个无条件开始，不管内存和线程被谁占着。拿到线程的不再等任何人，所以总会结束。各处的持有与等待：
  - 源码键锁（同键只编一次）：先拿键锁、再要线程。拿着线程的从不去等键锁。
  - worktree 锁、测试槽、测试 / 构建 / 分析占的内存：持有者里面要备库的，等的是编译线程；正在编的不要这些。库的内存先从外层作业已记的那份里扣，只有超出的部分才另要。
  - cargo 自己的 target 目录锁与包缓存锁：持有者已经有线程；等锁的那个占着 1 个线程不用，借来的会被收走。
  - 已经在一个编译里的编译（`FUSHI_COMPILE_THREADS` 已设）不再领，否则会等自己的父进程。
  - 说不准会不会在里面等的（没带 `compile` 字段的旧客户端，可能是等键锁的旧 `native_libs.*`）和可能不结束的（`cargo run`）不算编译：它们立即开始，谁也不等它们。
- **嵌套**：每份授权的环境里带 `FUSHI_COMPILE_SCHED`（调度器地址）与 `FUSHI_COMPILE_STATE`（它的状态目录）。在别的作业里起的 `rust_test.sh`、`heavy.dart -- cargo …` 照样各领各的线程。
- **多个调度器并存**（分支自己的、正在退休的）：线程是 `<heavyDir>/compile/thread-<i>.lock`，谁发谁锁，进程没了系统自动放。一个调度器缺线程时写 `wanted-*`，别的就把闲着的让出来。每个调度器各自的第一个编译无条件开始，所以 N 个并存最多多 N−1 个编译器。退休中的调度器不收新作业，但继续给自己作业里的库发线程。
- **与旧的并存**，两个方向：
  - **旧调度器**（95 代及以前）放行的编译看得见内存记账，看不见线程，它们仍照旧不设限；都退休后消失。
  - **旧客户端连新调度器**（没合 develop 的 worktree）：native 租约里没有 `compile`。它可能是旧 `native_libs.*`——一份租约编七个库，还在里面等源码键锁——所以按 `shared` 办：立即开始、不等线程，也不挡别人的第一个编译；记 4096 MB；里面的 cargo 只用它那份 jobserver 发的线程，但每个 cargo 自己那一个和 C++ 库照旧不设限。合了 develop 就好。
- **调度器没了**（被杀）：在编的编完；在排队的找状态目录里 `endpoint.json` 写的接任者重新领；没有接任者就按 1 个线程编，同一个状态目录留下的一次一个（`compile-alone.lock`），等着的时候接任者来了就去它那里领。`FUSHI_HEAVY=off`、`CI=true`、dist worker 里不找调度器，直接跑。
- **看现状**：`heavy.dart --status` 的 `compiling: …` 一行。
- **还拦不到的**：没装 hook 的终端里手敲的 cargo；CI、dist worker、off 模式（没有调度器，机器归它一家）；`flutter build` 里 Runner 自己的 ninja / MSBuild（受槽位和 16 GB 记账约束）；调度器进程死掉的那一刻还在编的，会与接任者发的线程重叠到它结束；单独强杀 `compile_slot.py`（SIGKILL）而它的 cargo 还活着，同样重叠到它结束。

**其余类别为什么不领**：分析受 2 条轻量道和内存约束；测试受槽位和内存约束，测试进程不是编译器；`quick` 是优先级、不是免检；别的仓库的 Node / Go / .NET 不认 jobserver，受外部任务数约束；本机前置步骤里只有备库会编，它走 `native_libs.*`。新增 `HeavyKind`、`SchedJobKind` 或原生脚本时必须写明形态，否则编译不过或 `sched_compile_test.dart` 红。

#### Dart 测试的各种写法（2026-12-30）

- **登记源**：`flutter test` / `dart test` 在 `heavy_commands.dart`，其余写法（`dart run test:test`、`dart test/a_test.dart`、`flutter pub run test`……）、它们能站在后面的程序（`timeout`、`env`、`nohup`、`xargs`……，连同各自带值的选项）和收文本的 shell 都在 `fushi/tool/test_flow/heavy_dart_test.dart`，生成进 `heavy_commands.json` 与下表。不是数据、写在解析器（`tool/claude_hooks/shell_segments.mjs`、`shell_inner.mjs`）里的只有 shell 自己的语法：关键字、赋值、重定向（含紧贴与在前）、续行、`case`、函数、heredoc、`<<<`、管道。单独一个文件是因为调度器守护进程从 `heavy_commands.dart` 编出来、改它就动行为哈希，而写法只到 `heavy.dart` 为止，守护进程看不到。
- **什么算测试文件**：文件名以 `_test.dart` 结尾、且不是 `kHeavyDartClients` 里的工具（`dist_test.dart`）。仓库里别处再出现这样命名的可执行工具，守卫会红。
- **与 `dart test` 同义的**，`heavy.dart` 一开头就换成同参数的 `dart test`，之后记账、能否外包、结果缓存、挑 runner、判绿（实际执行数）都只看这一种写法。所以在 `fushi/` 这类 Flutter 包里敲 `dart run test:test`，会和直接敲 `dart test` 一样退 64，提示改用 `flutter test`。带了会改变运行的选项（`--define` 等）时不换，按测试记账、原样跑。
- **直接执行测试文件的**（`dart [run] x_test.dart`）按测试记账、排队，但**原样执行**：参数、退出码、没有 runner（没有并发、超时、`dart_test.yaml`、`@TestOn`）都保留，不偷偷换成 `dart test`。代价是退出码 0 不说明跑了几条，所以不外包、不进绿结果缓存，开跑时打一行说明；要判绿请用 `dart test <文件>`。
- **变量、`xargs`、`for` 循环里的**，hook 看不到展开后的样子，就把 `heavy_exec.mjs` 放在原位，运行时按真实参数再判，不是重活就原样执行。只有 `dart` 的文件名本身含变量才算看不到：`$W/tool/heavy.dart`、`$S/probe.dart` 按文件名直接判，`dart $P tool/x.dart` 里的 `$P` 当作选项。
- **代理自己写的脚本**（不在仓库脚本登记表里、不属于别的仓库）里直接起测试 / 分析 / 构建的，hook 拒绝并指出第几行，同一条命令里先 `cat > x.sh <<EOF` / `tee x.sh <<EOF` 再跑的也算；脚本里写 `node <Fushi 检出>/tool/claude_hooks/heavy_exec.mjs <原命令>`。脚本里提到了 `heavy_exec.mjs` / `heavy.dart` 就当它自己会进调度器、不再逐条查裸跑，但里面关调度器的照样拒绝。
- **认不出的**（都会直接跑，不排队；要用就自己在前面写 `dart tool/heavy.dart --`）：
  - 文本不在命令行上：整条命令在一个变量里（`$CMD`、`eval "$CMD"`）、`bash < x.sh`、`cat x.sh | bash`、经 `sed` 等加工后再管给 shell、`bash < <(…)`、`bash /dev/stdin <<EOF`、`echo … | tee x | bash`、`(cat <<EOF …) | bash`、`pwsh -EncodedCommand`、`$(…)` 拼出来的命令、双引号文本里再转义的替换（`bash -c "echo \$(dart test)"`）、`d"ar"t` 这类拆开写的程序名。
  - 没登记的包装：`parallel`、`systemd-run`、`prlimit`、`chrt`、`doas`、`su -c`、`script -c`、`tmux` / `screen`、`busybox`、`setarch`、`cgexec`、`firejail`、`entr`、`watchexec`、`git bisect run`、`git rebase --exec`、`trap`、`wsl`、`fvm exec` / `fvm spawn`、`puro`、`mise`。要认就在 `kHeavyWrappers` / `kHeavyShells` 加一项，并在样例表加一行。
  - 没登记的写法：`flutter packages pub run test`、`dart pub global run test`、`pub run test`、`dartvm`、`dart run <包>:<名字>`、名字不以 `_test.dart` 结尾的测试入口（`dart test/run_all.dart`）、`flutter run -t <测试>`、`patrol`、`very_good`、不带 `--` 的 `melos exec`。
  - 别的程序自己起的子进程（Python / Node / `make`）、PowerShell 的 `Start-Process` / `Invoke-Expression`、先 `dart compile` 再跑产物。
  - 关调度器的 `Set-Item env:FUSHI_HEAVY off`、`FUSHI_HEAVY=$X`、`set -a; FUSHI_HEAVY=off; …`，以及跑的东西本身在变量里的 `FUSHI_HEAVY=off node "$HEAVY" …`，不会被拒。
  - 别的机器上的不归这里管：`ssh host …`、`docker run …`。
- **为什么不在 dart 入口再设一道**：代理 PATH 上的 `dart` 是装好的 SDK，不是本仓的 SDK 条目，而条目明确不写装好的 SDK；CI 反而把条目放在 PATH 最前，`bin/cache/dart-sdk/bin/dart` 与 IDE 又绕过入口脚本——该拦的拦不到，拦到的是不该拦的。各包 `dart_test.yaml` 不能执行代码，直接执行测试文件时也不读它。改 `test_core` 能看见每个测试进程，但要给它维护一份补丁，五端与 CI、worker、IDE 的每次测试都经过它，而此时 VM 与编译的内存已经花掉，只能中止、不能排队。
- **守卫**：`tool/claude_hooks/heavy_spellings.json` 是登记过的写法与应有结论（不是全部可能的写法，见上一条「认不出的」），hook（`require_heavy_lease.test.mjs`）和 `heavy.dart`（`heavy_commands_test.dart`）各自对它断言；从登记源删掉任何一种写法、包装、shell，或它们的任何一个选项，hook 那份都会红，一次列全没有样例的项。同一个 Dart 守卫还扫仓库脚本、melos 脚本、文档与 `.claude/agents` 里教人直接跑的写法。

#### `dart test` 卡在 build hooks（BUG-6945）

`dart test` / `flutter test` / `dart run` 开跑前先跑当前包依赖到的 build hooks。pdfium_dart 与 sqlite3 的 hook 各从 GitHub 下一个库，**下载没有时限**，hooks_runner 的 5 分钟只管它自己的锁；连接停住时屏幕上只有「Running build hooks」。只看当前包的依赖：`fushi_cli`、`fushi_layout` 等没有这两个库，`fushi_engine`、`fushi_server` 两个都有，`fushi_core`、`fushi_dictionary` 等只有 sqlite3。

`heavy.dart` 在排队之前先备好它们（`worktree_seed.dart hooks --fetch`）：机器缓存 → 兄弟 worktree → 自己下，30 秒没有数据就停，校验 sha256 后存进机器缓存，之后每个 worktree 都是拷贝。下不来就不在本机跑：能外包且另有机器跑得了的，整份交给别的机器（本机一批都不接，否则会卡住）；没有别的机器、或只能在本机跑的，不开跑（没能开始的退出码 127，不算测试红）。两种都打出地址、原因和可以手工放文件的位置。CI、worker 与 off 模式不走这一步，仍由 hook 自己下。

#### 不许手敲绕过

`FUSHI_HEAVY=off`（以及手工设 `FUSHI_HEAVY_LEASE`、`DIST_CHECKOUT`，或对本仓工具设 `CI=true`）写在命令里——前缀、`env`、`export`、`$env:`，以及交给 shell 的文本里（`bash -c`、heredoc、`<<<`、`echo … | bash`、代理自己写的脚本，或写在启动那份脚本的命令上）——而那条命令是重活、是 `heavy.dart` 等客户端或带命令的 `heavy_exec.mjs`（`node` 带不带自己的选项、或直接执行）时，hook 直接拒绝并给出替代。变量随解析逐层传给里面的命令（`shell_inner.mjs` `commandsIn` 的 `assigned`），同名的以最里层为准。会话本身的环境（CI、worker、用户自己设的）不受影响。合法用途只剩三处：CI 与 worker 脚本自己设、父进程给子进程的租约、调度器测试在测试内部给被测代码传环境（`heavy_entry_fixture.dart`、`SchedClient.connect(environment: …)`）。替代办法：重跑绿的用 `--no-cache`；不想久等用 `--wait-max-min=N`；卡住或连不上调度器就把 `--status` 写进回报。

<!-- heavy-commands:begin（由 fushi/tool/gen_heavy_commands.dart 生成，勿手改） -->

| 命令 | 记账类别 | 直接敲原命令时 |
|---|---|---|
| `flutter test` | test | 改写进调度器 |
| `dart test` | test | 改写进调度器 |
| `flutter / dart analyze` | analyze | 改写进调度器 |
| `dart tool/analyze.dart` | analyze | 改写进调度器 |
| `flutter / dart build` | build | 改写进调度器 |
| `flutter / dart run` | build | 不改写 |
| `gradlew / gradle / xcodebuild` | build | 改写进调度器 |
| `cargo build / b / check / c / clippy / rustc / run / r / test / t / bench / nextest / ndk / doc / install` | native | 改写进调度器 |
| `cmake --build` | native | 改写进调度器 |
| `ctest` | native | 改写进调度器；带 -R 等定向参数的不动 |
| `dart run test` | test | 改写进调度器；换成同参数的 `dart test` 再跑（Flutter 包里会提示改用 `flutter test`） |
| `dart run test:test` | test | 改写进调度器；换成同参数的 `dart test` 再跑（Flutter 包里会提示改用 `flutter test`） |
| `dart pub run test` | test | 改写进调度器；换成同参数的 `dart test` 再跑（Flutter 包里会提示改用 `flutter test`） |
| `dart pub run test:test` | test | 改写进调度器；换成同参数的 `dart test` 再跑（Flutter 包里会提示改用 `flutter test`） |
| `flutter pub run test` | test | 改写进调度器；换成同参数的 `dart test` 再跑（Flutter 包里会提示改用 `flutter test`） |
| `flutter pub run test:test` | test | 改写进调度器；换成同参数的 `dart test` 再跑（Flutter 包里会提示改用 `flutter test`） |
| `dart run coverage:test_with_coverage` | test | 改写进调度器 |
| `dart pub global run coverage:test_with_coverage` | test | 改写进调度器 |
| `flutter drive` | build | 改写进调度器 |
| `dart [run] <文件>_test.dart`（`dist_test.dart` 是工具，不算） | test | 改写进调度器；原样执行、不记绿 |

上表的命令站在这些后面也认：包装 `timeout`、`gtimeout`、`env`、`time`、`nohup`、`exec`、`command`、`eval`、`xargs`、`find`、`nice`、`ionice`、`stdbuf`、`setsid`、`winpty`、`unbuffer`、`caffeinate`、`sudo`、`watch`、`taskset`、`flock`、`strace`、`melos`、`ensure_native_libs.dart`；交给 shell 的文本 `bash -c`、`sh -c`、`zsh -c`、`dash -c`、`powershell -command`、`pwsh -command`、`cmd /c` / `cmd //c` / `cmd /k` / `cmd //k`、`env -S` / `env --split-string`（`bash`、`sh`、`zsh`、`dash` 还认合写的选项 `-xec`、heredoc、`<<<` 和 `echo … |`）；以及 `fvm`、命令替换 `$(…)` 与反引号、PowerShell 的 `(…)` 与 `{…}`。`dart` 或测试文件的文件名写在变量里的，运行时展开后再判。

| 脚本 | 怎么进调度器 | 说明 |
|---|---|---|
| `tool/native_libs.ps1` | 自己进 | enters only for what it has to compile |
| `tool/native_libs.sh` | 自己进 | enters only for what it has to compile |
| `tool/rust_test.sh` | 自己进 | a Rust suite, or the tests of it that a filter names |
| `tool/cpp_test.sh` | 自己进 | the whole C++ dictionary suite |
| `native/*/build_*.ps1` | 由外层带进；单独敲时 hook 改写 | one crate, started by tool/native_libs.ps1 |
| `native/*/build_*.sh` | 由外层带进；单独敲时 hook 改写 | one crate, started by tool/native_libs.sh, a worker or Xcode |
| `native/*/build.sh` | 由外层带进；单独敲时 hook 改写 | one crate |
| `native/*/tests/run_*.bat` | 由外层带进；单独敲时 hook 改写 | the C++ suite with MSVC |
| `native/*/tests/run_all.sh` | 由外层带进；单独敲时 hook 改写 | the C++ suite, started by tool/cpp_test.sh |
| `native/*/tools/build_distribution.ps1` | 由外层带进；单独敲时 hook 改写 | the hook helper |
| `fushi/ios/build_*.sh` | 由外层带进；单独敲时 hook 改写 | an Xcode phase of a flutter build |
| `fushi/macos/bundle_fushi_aacs.sh` | 由外层带进；单独敲时 hook 改写 | an Xcode phase of a flutter build |
| `fushi/tool/run_windows_itest.ps1` | 自己进 | an integration test on this desktop |
| `fushi/tool/design_preview/render_previews.*` | 自己进 | a flutter test that renders pages |
| `fushi/tool/ios_background_download_host.sh` | 自己进 | an integration test on a simulator |
| `fushi/integration_test/support/run_sim_touch_itest.sh` | 自己进 | an integration test on a simulator |
| `fushi/integration_test/support/fake_ankimobile/run_sim_itest.sh` | 自己进 | an integration test on a simulator |
| `tool/run_game_stream_android_qa.ps1` | 自己进 | builds and installs an Android test app |
| `ci/comprehensive-test.ps1` | 自己进 | every test of the app |
| `tool/mihon/build_desktop_runtime.*` | 自己进 | Gradle: the desktop Mihon server, its tests and its JVM image |
| `tool/remote_adapt/build_packages.ps1` | 自己进 | calls heavy.dart |
| `ci/*integration-test.sh` | 自己进 | its flutter build; the emulator it starts stays |
| `ci/run-named-itests.sh` | 自己进 | integration tests by name on a CI runner or an emulator |
| `ci/emulator-test.sh` | 自己进 | its flutter build; the emulator it starts stays |
| `script/build_and_run.sh` | 自己进 | its flutter build; the app it launches stays |
| `tool/analyze_standalone.sh` | 自己进 | dart analyze of every standalone package |
| `fushi/integration_test/support/*/run_probe.sh` | 自己进 | a probe on a simulator |
| `packages/fushi_server/tool/build_linux_bundle.sh` | 只在没有调度器的地方跑 | CI, or inside a container |
| `fushi/tool/dist_test/worker_*.sh` | 只在没有调度器的地方跑 | a dist worker |
| `tool/linux/*_in_docker.sh` | 只在没有调度器的地方跑 | inside a container |
| `tool/linux/build_bundle.sh` | 只在没有调度器的地方跑 | inside a container (/src), or CI |
| `.github/scripts/run_windows_only_tests.sh` | 只在没有调度器的地方跑 | CI |

| 所有项目的本机队列 | 任务（* 为任务名后缀） |
|---|---|
| `node` | `--test` |
| `npm` | `build`、`test`、`check`、`typecheck`、`type-check`、`lint`、`verify`、`build:*`、`test:*`、`check:*`、`typecheck:*`、`lint:*`、`docs:build` |
| `pnpm` | `build`、`test`、`check`、`typecheck`、`type-check`、`lint`、`verify`、`build:*`、`test:*`、`check:*`、`typecheck:*`、`lint:*`、`docs:build` |
| `yarn` | `build`、`test`、`check`、`typecheck`、`type-check`、`lint`、`verify`、`build:*`、`test:*`、`check:*`、`typecheck:*`、`lint:*`、`docs:build` |
| `bun` | `build`、`test`、`check`、`typecheck`、`type-check`、`lint`、`verify`、`build:*`、`test:*`、`check:*`、`typecheck:*`、`lint:*`、`docs:build` |
| `npx` | `tsc`、`vitest`、`jest`、`playwright test`、`turbo run build`、`turbo run test` |
| `tsc` | 直接调用 |
| `jest` | 直接调用 |
| `vitest` | `run` |
| `pytest` | 直接调用 |
| `python` | `-m pytest`、`-m unittest`、`-m build`、`-m mypy`、`-m tox` |
| `python3` | `-m pytest`、`-m unittest`、`-m build`、`-m mypy`、`-m tox` |
| `py` | `-m pytest`、`-m unittest`、`-m build`、`-m mypy`、`-m tox` |
| `uv` | `run pytest`、`run python -m pytest`、`run mypy`、`build` |
| `poetry` | `run pytest`、`run python -m pytest`、`build` |
| `go` | `build`、`test`、`vet` |
| `swift` | `build`、`test` |
| `dotnet` | `build`、`test`、`publish`、`msbuild` |
| `msbuild` | 直接调用 |
| `ninja` | 直接调用 |
| `make` | 直接调用 |
| `mvn` | `compile`、`test`、`test-compile`、`package`、`verify`、`install` |
| `mvnw` | `compile`、`test`、`test-compile`、`package`、`verify`、`install` |
| `bazel` | `build`、`test`、`coverage` |

其中不会自己结束的（监听、开发服务器、交互界面）不进队列，照原样直接跑。带数字或 `false` 的选项不算。

| 范围 | 任务名里的词（按 `:`、`-` 切开）或子命令 | 选项 |
|---|---|---|
| 全部 | `watch`、`serve`、`start`、`open` | `--watch`、`--watchAll` |
| `test` | `ui`、`dev`、`debug` | — |
| `run` | `server`、`dev` | — |
| `dev` | `server`、`up` | — |
| `vitest` | `watch`、`dev` | `-w`、`--ui` |
| 包管理器的脚本 | — | `-w`、`--ui` |
| `tsc` | — | `-w` |
| `playwright` | — | `--ui`、`--debug` |
| `node` | — | `--watch-path` |
| `gradle` | `run`、`bootRun`、`appRun`、`jettyRun`、`quarkusDev` | `-t`、`--continuous` |
| `make` | `run`、`dev`、`server`、`ui`、`preview`、`up`、`logs`、`shell`、`livehtml` | — |
| `mvn` | `run`、`dev` | — |

`make` 只有 `clean`、`distclean`、`mostlyclean`、`help`、`format`、`fmt` 这些目标，或带 `-n`、`--dry-run`、`--just-print`、`--recon`、`-q`、`--question`、`-t`、`--touch` 时，不算重活。
`ninja` 只有 `clean`、`help` 这些目标，或带 `-n`、`-t` 时，不算重活。

其他检出的本机构建与检查脚本包括 `build.cmd`、`build.bat`、`build.sh`、`build.ps1`、`check.sh`、`check.ps1`、`tools/check.py`、`tools/selftest.py`、`tools/build_release.py`、`tools/gentle.py`、`run_tests.sh`、`run_tests.cmd`、`run_tests.bat`、`run_tests.ps1`。

| 未登记项目可申请上云的命令 | 仍需通过参数、依赖和快照检查 |
|---|---|
| `go` | `test`、`vet`、`build` |
| `dotnet` | `test`、`build` |
| `cmake` | `--build` |
| `ctest` | 测试 |
| `gradle` | `test`、`check`、`build` |
| `gradlew` | `test`、`check`、`build` |
| `cargo` | `test`、`t`、`check`、`c`、`clippy` |
| `dart` | `test`、`analyze` |
| `flutter` | `test`、`analyze` |
| `npm` | `test`、`run test`、`run verify` |
| `node` | `--test` |
| `python` | `-m unittest` |
| `python3` | `-m unittest` |
| `py` | `-m unittest` |

| 可上云的外部仓库 | 登记的命令 | 认仓库的标志文件 |
|---|---|---|
| fushi-layout | `cargo test / t / nextest / clippy / check / c / build / b / run / r / bench`（带名字过滤的也算）、`node tools/local_gate.mjs`、`node tools/preverify.mjs` | `crates/fl_engine/Cargo.toml`、`conformance/fonts/fetch_fonts.mjs` |
| fushi-subtitles | `dart test`、`dart analyze` | `pubspec.yaml`、`packages/asr_core/pubspec.yaml`、`packages/asr_onnx_ffi/pubspec.yaml`、`packages/asr_subtitles/pubspec.yaml` |
| fushi-moe | `npm run verify` | `package.json`、`package-lock.json`、`tool/verify-home.mjs`、`tool/verify-i18n-detect.mjs`、`tool/verify-wrapped.mjs` |

<!-- heavy-commands:end -->

- **heavy 自己的选项写在 `--` 前**：
  - `--wait-max-min=N`：从提交到**第一批开跑**最多等 N 分钟（默认 0 = 一直排到放行，用户 2026-10-03 拍板「应该丢进队列，而不是直接停掉放弃」）；超时或调度器已预测等不完都退 75，**绝不照跑**。`pre_push_check` 的同义选项是 `--gate-timeout-min=N`，`flutter_test_failures` 同名。
  - `--max-minutes=N`（默认 120，0 = 不限）：整段运行的上限，到点杀树退 124；外包的作业由客户端自己收尾（停远端批次、放锁）后退 124。
  - `--cap-mb=N`：正整数，覆盖本机记账和命令 Job 内存上限。显式值优先于本机历史估算，实际峰值仍单独记录（BUG-6156）。**N 可以大于本机预算**（2026-12-14 拍板 pr5186a）：命令默认的 Job 上限本来就是整机预算，撞顶后提示的「raise --cap-mb」只能是给一个超过预算的值；这时记账按整机预算（独占本机、等别的任务跑完再开始），Job 上限仍是 N，开跑前打印一行说明两个数。它不是「实测超过预算＝本机跑不了」那条规则——两者到调度器都是「权威记账」，所以截断在客户端唯一的派生处 `heavy_history.dart` `heavyLocalBook` 做（守卫：`heavy_measured_book_test.dart`、`heavy_entry_test.dart` 真实客户端 + 调度器）。远端仍受节点自己的预算和准入约束（上限取 N 与节点限额的较小者）。
  - **在哪跑没有开关，由工具判断**（2026-12-25 用户要求；`--here` 与 `FUSHI_HEAVY_OFFLOAD=off` 已删，写了也不起作用，BUG-6499：那天本机跑的测试约一半是顺手加 `--here` 钉住的）。测试命令带着测试或被测代码会读的 `FUSHI_*` / `SRS_*` 变量（`*_WRITE` 写基线、`*_OUT` 出文件、真实库路径）时自动留在本机——变量和它指的文件到不了别的机器——并打一行说明是哪个变量；哪些变量算，直接在源码里查（`heavy_offload.dart` `heavySourcesRead`），没有要维护的名单。留在本机的原因记进 `history.jsonl` 的 `hereWhy`。
  - `--check-only`：编译检查，允许把 `flutter build apk|appbundle|windows|macos` / `gradlew :app:assemble*|bundle*` 交给别的机器（只回日志和退出码，产物留在那边）。
  - **只想知道 Windows / macOS / iOS / 服务端编不编得过，别在本机编**：提交并推送分支后 `gh workflow run build-multiplatform.yml --repo hajisensai/Fushi --ref <分支> -f platform=windows`（`macos` / `ios` / `server` 同理），在 GitHub 的机器上编 Debug 版，不出安装包、不发布。要能装的包，用 `release-desktop.yml`（Android 用 `release.yml`）加 `-f channel=debug -f build_only=true`，同样不发布。Android 编译 PR 的 main.yml 本来就编。要在本机运行、调试的那次仍在本机编。
  - `--urgent="<理由>"`（`dist_test.dart` 同名；整段 shell 都算用环境变量 `FUSHI_SCHED_URGENT="<理由>"`，`pre_push_check` / `flutter_test_failures` 与 hook 改写的原命令也认）：加急，只给能让大家变快或解除阻塞的修复和性能优化，规则见 §4「加急」。没有理由（空、`1`、`yes`）退 64。
  - `--no-cache`：跳过绿结果缓存。
- **子代理**：和主会话一样一直排到放行，不自动加等待上限（BUG-6994，用户 2026-12-31）。2026-11-22 起曾由 hook 自动补 `--wait-max-min=10`；12-25 改成停轮钩子安静等到命令结束后它已没有用处，只剩害处：作业满 10 分钟就带着自己的积压离队再重排，叫云机的估算看不到真实积压。钩子直接跑主检出里的文件，改了 hook 只要更新主检出。
- **全量 / 成片目录走 `dart tool/dist_test.dart`**（用户 2026-10-27 拍板），定向少量文件走 `heavy.dart`；两者提交的是同一种调度器作业。节点来自 `FUSHI_DIST_CONFIG`（主力机设成 `D:/fushi-dist/workers.local.json`），否则 `fushi/tool/dist_test/workers.local.json`；**`--config=` 已删除**，与 `--offload` / `--offload-claim` / `--busy-retries` 一样写了退 64 并说明由什么取代。其余参数只有每批的 `flutter test` / `dart test` 都认的才透传（名字 / tag / timeout 过滤、`-j N`、`--experimental-faster-testing` 等少数开关；`--analyze` 时只有 `kDistAnalyzeOptions`，另认 `--analyzer=dart` 与 `--package=packages/<名>`，路径按该目录写、可 `../` 进别的包，判定在 `parseDistAnalyze`），不认识的退 64——判定只在 `heavy_offload.dart` 的 `parseDistTestArgs` 一处，heavy 的可外包判定用同一个（不认识的参数就不外包、在本机由 flutter 自己报错）。常用：`--workers=a,b`（`local` = 本机）、`--no-local`、`--package=packages/<名>`、`--analyze`、`--build -- <构建命令>`、`--itest`、`--coverage [--coverage-out=]`、`--dry-run`、`--max-minutes=N`、`--concurrency=N`、`--output-dir=DIR`。末行 `DIST TEST VERDICT: PASSED|FAILED|NOT RUN - ...`（`DIST ANALYZE: ...` / `DIST BUILD: ...`），退出码 0 才是绿。
- **观察命令**（都不启动调度器，CI / `FUSHI_HEAVY=off` 下什么都不连）：
  - `dart tool/heavy.dart --status`（= `dist_test.dart --status` = `dart tool/sched.dart status`）：调度器实时视图——各节点健康 / 槽 / 记账、在跑的任务、队列、本机是否在 Job 里、是否在退休。先列本仓各检出正在跑的初始化和本机合并门：当前在哪一步、已经多久、在等哪把锁（`test_flow/checkouts_now.dart`，BUG-7125）；它们有好几分钟不在调度器的队列里。
  - `dart tool/heavy.dart --stats[=天数]`（默认 7）：按类型 × 地点的排队 / 运行 p50 / p90（`history.jsonl`），加每个节点的批次数（按结局分：ok / red / infra / cancelled / speculative-lost）、运行合计、占用率与批次排队 p50 / p90（`sched/tasks.jsonl`，`fushi/tool/sched/sched_stats.dart`）。结局只在 `SchedTaskOutcome` 定义一次：守护进程写进 `tasks.jsonl` 的 `outcome`，统计照它数；旧行没有 `outcome` 时按同一规则从 `infra` / `killed` / `exit` 推（`busy: …` 归 busy）。**busy（远端槽被别人的运行占着，从没开跑）单列**，不算批次、不进占用率与排队。**占用率** = 该节点批次在窗口内的运行时长 ÷（窗口 × 该节点常规槽数，取自日志的 `nodeSlots`）；**窗口** = `--stats=N` 的 N 天里实际有记录的那段（全部任务最早开跑 → 最晚结束，各节点同一个窗口），1.0 = 所有槽整窗忙；本机轻量槽的任务也计入运行时长，所以本机可略超 1.0。**排队** = 批次的单元最近一次进入待放队列（作业提交、`more` 追加、在别处失败 / 槽忙后退回）→ 开跑；投机副本不计。
  - `dart tool/heavy.dart --replay[=天数]`：把 history 里在本机跑过的运行按当时的提交时刻与时长，用调度器自己的 `schedPlace` 重排一遍，按固定记账与实测记账各出一份排队统计；只用来比较两种设置（槽数、预算、记账、策略），不是预测（不知道并发变慢、被外包的运行不在内）。`FUSHI_HEAVY_SLOTS` / `FUSHI_HEAVY_BUDGET_MB` 照常生效。
  - `dart tool/sched.dart stop`：让调度器退休（不再接新活、跑完在途的再退）；`dart tool/sched.dart ensure`：确保有一个在跑并打印 pid。
- **关掉调度器**（不能在命令里手敲，见「不许手敲绕过」）：`CI=true`、`FUSHI_HEAVY=off`、或进程环境里有父进程的授权（`FUSHI_HEAVY_LEASE`，嵌套在 heavy 底下的工具）时客户端进入 off 模式：不连、不起调度器，本机租约立即给（无槽），作业的每一批都交回本机跑。

- **云端写代码会话**配齐起机器的凭据时默认用自己的调度器和云池；凭据不全或设 `FUSHI_SESSION_SCHEDULER=shared` 时，经转交信箱把作业交给开发机的共用调度器，开发机不在时在会话机器跑（代数 80）。只在有 Claude 会话信箱时提供 `fushi-handoff` 转交。装法见 [cloud-units.md](cloud-units.md#在云端写代码的会话)。

## 2. 架构

- **单一常驻调度器**（`fushi/tool/sched.dart serve` + `sched_daemon.dart`）是唯一决定「重活何时、在哪台机器跑」的地方。`heavy.dart`、`dist_test.dart`、`pre_push_check.dart`、`flutter_test_failures.dart` 全是它的客户端（`sched_client.dart`，入口统一经 `sched_entry.dart` 的 `SchedEntry`）。
- **状态目录** `<heavyStateDir>/sched`（`%LOCALAPPDATA%/fushi-heavy/sched`，`FUSHI_HEAVY_DIR` 可改）：`endpoint.json`（端口 / pid / protocol / generation / 随机 token / 源码哈希，原子写）、`daemon.lock`（守护进程终身独占，**单实例的唯一保证**）、`launch.lock`（客户端编译并拉起守护进程时持有，两个客户端同时拉起只起一个）、`bin/<哈希>.dill` 与 `bin/<哈希>.res/`（守护进程运行期要用的仓库文件，见下）、`daemon.log`、`tasks.jsonl`。
- **拉起**：没有调度器（或死了、或代数更老）时，第一个客户端把 `tool/sched.dart` 及其传递 import 的源码按「内容 + Dart SDK 版本」算哈希，编成 `bin/<哈希>.dill`（一周前的旧编译删掉），以 `<state>/sched` 为工作目录**脱离**启动——不从 worktree 跑（worktree 可能被删）。守护进程因此**不得按相对路径 / cwd / 脚本位置找任何仓库文件**：它要用的仓库文件（目前只有 trusted 节点拿锁用的 `worker_slot.sh`）登记在 `sched_launch.dart` `kSchedResourceFiles`，拉起时随编译复制到 `bin/<哈希>.res/`、计入源码哈希与行为哈希，经 `--resources=` 交给守护进程、启动时一次读进内存（缺了当场拒绝启动并写进 `daemon.log`）；锁协议属于守护进程，所以用守护进程那份而不是作业快照里那份。外面传进来的路径（线上字段 `cwd` / `worktreeRoot` / `snapshot.repoRoot`、worker 配置、状态目录）一律要绝对路径，相对的直接拒。守卫：`fushi/test/tools/sched_daemon_cwd_guard_test.dart`。Windows 上客户端身处 heavy 的 kill-on-close Job 里，所以用 WMI `Win32_Process.Create` 让守护进程生在所有 Job 之外（2026-11-30 实测 `CREATE_BREAKAWAY_FROM_JOB` 在嵌套 Job 下只跳出最内层，守护进程随 heavy 一起死）；WMI 起的进程不继承环境，`FUSHI_HEAVY_SLOTS` / `FUSHI_HEAVY_BUDGET_MB` / `FUSHI_DIST_CONFIG` 经参数传入。WMI 起的控制台程序会拿到一个新控制台，默认终端是 Windows Terminal 时就是一个标题为 dartvm.exe 路径、抢焦点的 WT 窗口（2026-12-04 实测每个守护进程都挂着一个），所以 `schedSpawnViaWmi` 传 `Win32_ProcessStartup.ShowWindow = SW_HIDE`（代数 30）：守护进程仍有控制台（它的子进程共享这个无窗口控制台），只是不显示（WMI 不接受 `CREATE_NO_WINDOW`，`DETACHED_PROCESS` 会让它完全没有控制台）。同一机制的另一半在 `step_processes_windows.dart` `stepCreationFlags`：本进程没有控制台（detached 起的守护进程、GUI）时，继承 stdio 的 step 也加 `CREATE_NO_WINDOW`，否则每个控制台子进程各弹一个窗口；有控制台时照旧共享输出。计划任务只经 `tool/hidden_task_action.ps1` 的 `Register-HiddenConsoleTask` 注册：外层 `wscript //E:jscript //B` 跑 `WScript.Shell.Run(cmd, 0, true)`（从创建起隐藏，`WScript.Quit` 把退出码交给 LastTaskResult；`conhost --headless` 也不出窗口但退出码恒为 0），里层 powershell 先进 kill-on-close Job 再等命令与外层（外层 pid 用 NtQueryInformationProcess 取，不靠 WMI），launcher 文件名带内容哈希、先写临时文件再改名且只写一次，任务超时 / 被结束（任务计划程序只结束外层）时整棵树随之结束。守卫：`fushi/test/tools/no_console_window_test.dart`、`step_processes_guard_test.dart`（detached 只许起程序本身，不许起 shell / 批处理）。改这三个变量要 `sched.dart stop` 后才生效。空闲 30 分钟（无会话、无任务、无作业）自退；**开着自动认领（workers 配置有 `"autoGate"`）的共用守护进程不自退**，见 §4「自动认领本机门」。
- **连接即会话，断开即取消**：协议是回环 TCP 上一行一个 JSON（`sched_protocol.dart`，首行 `hello` 带 token）。会话结束（关连接或进程死）就撤掉它的一切：排队的请求离队、本机容量释放、远端批次被杀。客户端只剩一种存活判断：自己的调用方没了（`HeavyCallerWatch`，见 §5）就退出，连接随之关闭。
- **代数与退休**：`kSchedProtocol` 管线格式，`kSchedGeneration` 管行为。客户端发现守护进程代数更老就请它退休、再起自己的：退休者放掉 `daemon.lock`、删 `endpoint.json`、拒新活、跑完在途的再退；它持有的本机槽对继任者是 foreign（§7），它正独占的 worktree 继任者也不再放同一 checkout 的独占任务进去。作业里还没开跑的批次不在旧的上面跑：在途批次一结束，退休者把剩余单元、每个单元不能再去的机器、首批开跑的时刻一起交回（`failed` 带 `left` / `soFar`），客户端原样转给新代（`schedHandedOn`），已完成的批次不重跑，运行时限从首批开跑接着算、排队不计。不认识这种移交的旧客户端仍在旧的上面跑完。**只按代数决定换不换**：源码哈希不一致但代数相同不触发退休（不同 worktree 源码不同，按哈希会互相替换、来回抖）。要立刻换掉同代的旧守护进程用 `dart tool/sched.dart stop`。
- **代数由 develop 取，分支上谁都不写号**（2027-01-02，BUG-7093）：守护进程的源码（`schedSourceFiles`：`tool/sched.dart`、`tool/sched/` 及其传递 import）去掉整行注释、全部空白和 `kSchedGeneration` 那一行后算一个行为哈希（`sched_source.dart` `schedBehaviourHash`）。PR 只改代码；合进 develop 后 `.github/workflows/sched-generation-settle.yml` 在最新尖端上跑 `dart fushi/tool/sched_generation.dart --settle`：哈希和 `fushi/tool/sched/sched_generation.json` 记的不同，就取下一个号，写进这份登记、`kSchedGeneration`，以及代码里写着 `kSchedSinceThis` 的地方；相同就什么都不做。以前每条 PR 自己加一，两条并行的 PR 必然取到同一个号，后合的要改号、重测、重审（一天半从 86 涨到 114，#6157、#6180）。
  - 新能力要写「从哪一代起认识」时写 `since: kSchedSinceThis`（`test_flow/sched_since_this.dart`），不写数字：取号前它比所有代数都大，别的调度器一律当作不认识；自己的私有守护进程是同一份代码，按 `kSchedSameCode` 全认识。写了比当前代数大的数字，`sched_protocol_test.dart` 会红。
  - 提交里改了号会被拦（`tool/git_hooks/sched_generation_guard.sh`，按暂存区看；合并 develop 带进来的号放行）。合并冲突落在登记或 `kSchedGeneration` 那一行时一律取 develop 那边的。
  - 合并后、取号前拉出来的检出：代码和它离开 develop 的那个提交逐字相同（`schedMergedUnchanged`），或哈希等于登记、只是号小，都照样是共用调度器的客户端。共用守护进程仍只由号与哈希都对得上的已发布代码起。
  - 改到旧端解析不了的线格式才需要动 `kSchedProtocol`；改转交报文要动 `kSchedDelegateProtocol`（`sched_protocol_test.dart` 钉着）。
- **客户端代数下限**（代数 32，`kSchedOldestClientGeneration`，现为 12）：守护进程只服务代数在 [下限, 自己] 之间的客户端，更老的在 hello 就被拒绝并提示 `merge origin/develop into this checkout`。不再理解旧客户端的某种消息形态时，抬这个下限并把旧形态一次删掉，**不留按消息的 legacy 分支**（BUG-5737 是最后一个，2026-12-06 删除）。
- **共用守护进程只跑已发布的代码，其余 checkout 用私有守护进程**（代数 23，`sched_launch.dart` `schedScope`）：客户端先判自己这份调度器是不是「已发布」的——自己的 `schedBehaviourHash` 等于 `origin/develop` 上 `sched/sched_generation.json` 现在或以前的登记，或者自己的调度器代码就是 develop 的（`git show origin/develop:./sched/sched_generation.json`；机器上有部署副本 `$FUSHI_CLOUD_BASE/seed` 时也看它的，取代数新的那份）。是，才连、才能让位替换全机共用的守护进程（`<heavyStateDir>/sched`）；否则（分支开发、有本地改动、落后于 develop、读不到 origin/develop）一律起**本 checkout 的私有守护进程**：状态目录 `<heavyStateDir>/sched-dev/<tool/ 路径的哈希>`（独立的 endpoint / 端口 / token / 队列 / tasks.jsonl），空闲 5 分钟退出（`kSchedPrivateIdleExit`，`serve --idle-exit-s`），私有守护进程跑的源码哈希一变就让位重起；它从不连、不退休、不替换共用守护进程。**本机容量仍是一份**：私有守护进程的槽 / 授权 / 准入文件放在共用的 `<heavyStateDir>`（`serve --heavy=`），各守护进程彼此把对方在跑的本机任务当外来占用（`_readForeign`，与「退休中的旧守护进程」同一条路），在 `admission.lock` 下复核预算，所以两个守护进程并存也不会超预算。**远端槽也是一份**（代数 29，见下「远端槽归本机」）：本机所有守护进程共用 `<heavyStateDir>/remote-slots-2/` 里的槽记录与认领锁，彼此不会把对方当「别的协调端」判 busy。覆盖：`FUSHI_SCHED_SCOPE=private`；`=shared` 只是请求，不能让未发布的代码接管（见下一条）；设了 `FUSHI_HEAVY_DIR` 仍照常按发布登记判资格，只有测试同时显式设 `FUSHI_SCHED_SCOPE=test` 且 `FUSHI_HEAVY_DIR` 指到机器默认目录以外的隔离目录时才放行用 `<该目录>/sched`。`heavy.dart --status` / `sched.dart status|stop|ensure` 看的是本 checkout 用的那个，私有时首行写明原因。合进 develop、各 worktree 拉到新代码后，它们的哈希与登记一致，自然升级共用守护进程（旧的照现有机制退休、做完手头的再退出）；代数号因此只在合进 develop 时才有意义，两条 PR 不再抢号。2026-12-02 起因：任何 worktree 里代数更高的未合并分支都会接管共用守护进程，线上反复换成未审的代码（#4794 的代数 21 被 #4793 的代数 22 替换）。
- **发布过的旧检出也用共用守护进程**（代数 117，`schedFormerlyReleased`）：代数与哈希等于 `origin/develop` 近 60 次登记里任何一份的，是共用守护进程的客户端（不能接管，没有时启动最新发布的那份）。以前只跟最新一份比，`develop` 一合调度器改动，所有已开着的检出就都算「没发布」、各起一个私有的（2027-01-01 一小时 7 个），它们的本机活排在最后。交活给更新的守护进程的私有检出，命令开头也会收到一行 `THIS CHECKOUT IS BEHIND`，附合 `develop` 的命令。
- **代码编不过就停**（`compile_break.dart`）：有套件在 app 或包的某一行编译失败（测试自己的辅助文件要两个套件都撞上），整个作业当场结束，报 `the code does not compile: <文件>:<行>`，其余不跑。一批编不过时 flutter 会逐个文件各编一遍整个 app，2027-01-01 一个 470 单元的作业为同一行错误花了 389 机器分钟。合并门、CI 分片不提前停（要逐个套件的结果）。派发前不另外先编一遍：第一批的共同编译就是那一遍，先编会让每个作业都多等一次编译，也不会更早知道。
- **开发分支超范围的测试 / 全量 analyze 直接拒绝**（代数 119，`heavy_scope.dart`；旧客户端由守护进程按 `heavy_scope_rule.dart` 拒绝）：规则与出口见 [fast-workflow.md](fast-workflow.md#验证分级细则)。
- **谁能起、谁能替换共用守护进程，只看代码是不是已发布的，不看环境变量**（代数 93，BUG-6971，`SchedScope.leads`）：
  - 有资格的只有三种：代数和行为哈希都等于上面那份登记的检出；`schedEnsureReleased` 从 `origin/develop` 导出的那份；同时显式设了 `FUSHI_SCHED_SCOPE=test` 且 `FUSHI_HEAVY_DIR` 指向非默认隔离目录的测试（仅设 `FUSHI_HEAVY_DIR` 仍照常判发布资格，未发布代码不能顶掉已发布的调度器）。它起的守护进程在 `endpoint.json` 里写 `released: true`。
  - 设了 `FUSHI_SCHED_SCOPE=shared` 的其余检出：代数更新的、同代数但哈希不同的（两支分支取了同一个号）、什么登记都读不到的，照样用私有守护进程，首行写明原因；只有代数更旧的当共用守护进程的客户端（合并门起旧头提交时用），没有守护进程时启动已发布的那份，不用自己的代码。
  - 守护进程自己也把关：已发布的只给说明自己也是已发布的新代数让位（hello 的 `purpose` 为 `retire +released`）。旧代码不会说，被拒绝并写进 `daemon.log`；那边的命令报错退出，不会顶掉大家的。
  - 占着位置却没写 `released` 的守护进程，不论代数多少，已发布的客户端一来就让它退休；私有客户端转交作业前也会先启动已发布的那份去核对。
  - 合并后换代不变：谁先拉到新的 `origin/develop`，谁的检出（或部署副本）就有资格，旧的做完手头的再退。没有部署副本的机器只看自己检出里的 `origin/develop`。
  - 起因：云端会话给每条命令都设 `FUSHI_SCHED_SCOPE=shared`，2026-12-31 一个多小时里，未发布的分支三次一跑测试就顶掉了正在服务的守护进程。会话环境现在不设这个变量。
- **别的机器只从共用守护进程接活，私有 checkout 的作业交给共用队列**（代数 40，拍板 infra-sched-private-daemon-fairness）：私有守护进程（`serve --private`，`SchedDaemon.drivesRemotes = false`）不探测、不预推、不占远端槽、不给任何远端节点派批次；它仍列出配置里的远端节点，只能在远端跑的单元按「结构上跑不了」交回并写明 `kSchedPrivateRemoteWhy`（不会被当成「配置里没有该平台」留给 CI）。私有 checkout 的客户端（`sched_client.dart` `SchedClient.privateScope`）把**可能去别的机器的作业**（有快照、`nodes` 里有本机以外的节点，`schedJobMayGoElsewhere`）经**委托线**交给共用守护进程：hello 的 `purpose: delegate` + `delegate: <kSchedDelegateProtocol>`，共用守护进程**不看客户端代数**、只看委托协议号相同就收（`SchedDelegateLink`），这类作业于是和别人的作业在同一个公平队列里排，本机 / 远端的放置都由共用守护进程决定（本机批次照样 `runLocal` 回客户端在自己的 Job 里跑）；租约和钉在本机的作业仍归私有守护进程。委托线 = `kSchedDelegateMessages`（作业、`placeable`、`status` 的消息，不含租约）及其字段、加上作业携带的 unit / work / snapshot 的键，`sched_protocol_test.dart` 按委托协议号钉这一面（`_releasedDelegate`），字段或含义变了而号没变就红。没有共用守护进程在跑（它空闲 30 分钟自退）或在跑的比 `origin/develop` 登记的代数老时，客户端启动**已发布的**调度器，绝不用自己的代码：`sched_launch.dart` `schedEnsureReleased` 用私有索引（`GIT_INDEX_FILE` + `read-tree` + `checkout-index`，不碰本 checkout 的索引与文件）把 `origin/develop` 的 `tool/` 导出到 `<heavyStateDir>/sched/released/<树哈希>/tool`，配一份把本 checkout 的包写成绝对路径的 `package_config.json`，在那里跑它自己的 `sched.dart ensure`（`FUSHI_SCHED_SCOPE=shared`），由已发布的代码自己编译、退休旧代、拉起共用守护进程。共用守护进程答了却不收委托（代数 39 及更早没有委托线、委托协议号不同）时不替换它：作业只在本机跑（经私有守护进程、去掉快照），事件流里一条 `SchedNote` 写明原因。`heavy.dart --status` 在私有 checkout 下另列共用守护进程的视图。改委托线本身的 PR（号与 develop 不同）合入前它的作业只在本机跑；要实测远端驱动代码，用另一个 `FUSHI_HEAVY_DIR` 配 `FUSHI_SCHED_SCOPE=test` 起一份隔离的调度器，配只有它用的 worker。2026-12-08 起因（BUG-5969 调查）：改了调度器 import 文件的 PR 跑 local_gate 时起的私有守护进程直接占远端节点、不进共用队列的公平排序，self-linux 一个 12 GB 槽被它的全量 dist_test 独占。
- **掉线重投**：守护进程中途消失（断线、退休、`SchedFailed`）时入口重连并**重投一次**（租约与作业都幂等）；第二次仍失败才退 71（`kSchedUnavailableExit`），**绝不悄悄改成本机直跑**。
- **本机任务由客户端在授权下执行**：守护进程不跑命令。本机租约回 `granted`（槽号 + 子进程环境），作业里放到本机的批次回 `runLocal`，命令都在客户端自己的进程（及其 Job）里跑；远端批次由守护进程经 ssh 驱动，结果流回客户端。

## 3. 资源模型

- **本机还剩多少内存按现在的算**（代数 101，BUG-7006）：预算是整机内存的一份，前提是别的都不占。守护进程每次扫描读一次可用内存（Linux 上再取各级 cgroup 上限里最紧的），加上自己放行的进程树占着的，减去 512 MB；不到预算的差额记成别人占的。放不下就等，也会因此去叫云机。Flutter 测试订的 6～8 GB 已含编译进程（实测最高 4.4 GB）。手动设了 `FUSHI_HEAVY_BUDGET_MB` 就不看。Windows / macOS 暂不看。
- **编译进程被杀当场判**（代数 101，BUG-7006，`suite_load_stall.dart` `CompilerWatch`）：`flutter test` 的 `frontend_server` 没了时 flutter 不知道，会一直等。Linux / macOS 上每 10 秒看一次进程树：见过它、现在没有了、又没有用例在跑、也不用 CPU，连着两次就结束这一轮，报「没有结论」，换一批重跑，并写出内核因内存杀了几个进程。
- **单条测试卡死**：4 分钟没有测试事件、也不用 CPU，就结束它的 `flutter_tester`（`kTestHungLimit`），这条测试按名字记失败，其余照跑，不重试。
- **整批到时限**（代数 120，`test_flow/hung_tests.dart`）：widget 测试自带的 10 分钟超时比批次时限还长，所以真卡死的用例以前被当成机器问题，换机器重跑两三遍（2027-01-01 一夜 14 次、246 机器分钟），最后也不说是哪条。现在到时限时已跑满 `kTestHungLimit` 的用例按名字判红、不重跑；同批已跑完的套件结果照算；只有没轮到的套件再派。一条卡死的都没认出时，仍给那台机器记一次失败（连着几次就隔离）；收覆盖率的作业整批重跑，因为被结束的进程没写出覆盖率。
- **按检出记账**（代数 120，`sched_accounts.dart`）：`tasks.jsonl` 每行带检出目录、分支和这批测试的指纹。`heavy.dart --status` 末尾列出最近 24 小时每个检出的机器分钟：真正跑 / 准备 / 白跑（没结论、被停、同一批测试第三次起还红）/ 排队。白跑满 30 分钟且占四成以上的标 `WASTEFUL` 排最前，它再提交作业时直接收到提示，写明浪费在哪。
- **daemon.log 里给人和体检找问题的行**：`<时间> event <种类> <内容>`。现有 `memory`（别人占的内存变了）、`compiler-killed`、`suite-load-stalled`。
- **本机节点 `local`**：
  - **常规槽** = `FUSHI_HEAVY_SLOTS`，否则每 20 GB 内存 1 个、1～4（64 GB → 3）。test / build / 其它占常规槽。
  - **轻槽**：analyze 先占 2 条独立轻槽（编号 100 / 101），满了才占常规槽（2026-10-25 用户反馈 analyze「不怎么吃 cpu 但占住任务槽拖慢测试」；当时测试在 analyze 后面累计排了 11 小时）。
  - **预算**：在跑任务的记账之和 + 新任务的记账 ≤ 预算 = 内存的 **3/4**，向下取整到 256 MB（64 GB → 约 48 GB，32 GB → 24 GB，16 GB → 12 GB；`FUSHI_HEAVY_BUDGET_MB` 覆盖；唯一派生处 `heavy_budget.dart` `defaultHeavyBudgetMb` / `kHeavyBudgetShare`，本机与远端同用）。2026-10-19 用户拍板按上限记账（3 槽 × 12–16 GB 曾许出 48 GB、桌面提交内存耗尽一起崩）；2026-11-20 用户拍板从一半上调到 5/8（1973 条回放：32 GB 排队 146 h、36 GB 97 h、40 GB 86 h、44 GB 79 h）；2026-12-02 用户拍板再上调到 3/4（留 1/4：5/8 下 16 GB 的远端只有 10 GB，放不下实测 14 GB 的全量 analyze，却仍为它排队 72 分钟），远端靠下面的节点侧 MemAvailable 准入保证 3/4 不会压垮机器。再出现提交内存耗尽先 `FUSHI_HEAVY_BUDGET_MB=32768` 退回并记下当时在跑什么。**不看实时可用内存**（2026-10-03 用户拍板删除：忙碌桌面上「可用内存高于预留」常年不成立）。**预算即上限，只认实测**（代数 20 立、代数 21 改为按实测判）：唯一判据 `sched_model.dart` `schedBookMbOn` + `sched_policy.dart` `_memoryLimitBar`，所有作业类、本机与远端同一条。一批在某节点**实测**要的内存超过该节点预算，判定「在那台跑不了」——不为它排队、不计入预测、等待原因写「cannot run on self-mac: its limit 13056 MB < the 14080 MB this needs」；所有节点都跑不了时作业立刻以「no node can run it (…)」交回（`DIST …: NOT RUN`），不无限等。**没测过的按估计记、且不超过节点预算**：本机 = 客户端的记账（固定值、`--cap-mb`）与预算取小，远端 = 作业类上限与预算取小；于是没测过的作业总能在节点上**独占**试一次（远端由 worker 按 `DIST_MEM_CAP_MB` = 预算封顶，本机由 Job 上限封顶），量到的峰值从此就是它的实测。「实测」= 本机：客户端说它的记账来自本机历史（`bookMeasured` / `localBookMeasured`，`heavyMeasuredBookMb`）；远端：该节点该**内存键**的峰值 **p95 + 10%**（≥5 次），或一次「在节点上限处被 worker 收掉」时已涨到的量（`_pastCap`，journal `overCapMb`，一次就算，不用先撞五次；只对形状固定的键，见下「远端节点」）。代数 20 按 16 GB 上限判没测过的 analyze / build，13 GB 级 worker 永远放不上、也就永远测不到，远端 Android 编译检查直接「no node can run it」；pre-push `--parallel` 记 28672 MB，在 32 GB 机器（预算 24576）上永远跑不了——代数 21 改掉。读不到内存时只按槽数。
  - **处理器和内存一样记账**（BUG-7136，`sched_cpu.dart`、`sched_policy.dart` `schedCpuFits`）：在跑任务订的核 + 别人占着的核 + 新任务要的核 ≤ 本机核数才放行，轻槽的活一样计入。
    - **订多少**：该键最近 20 次实测（CPU 时间 ÷ 墙钟）的 p90，记在 `<状态目录>/node_cpu.jsonl`，本机各调度器共用。没测过的按类型估。自己起多进程的工具（`node --test`、vitest、jest、pytest，含 `npm test` 背后的）先按它会起几个进程订（`heavyCpuAsk`，认 `--test-concurrency` / `--maxWorkers` 等），同一仓库同一目录跑过一次后按实测，且不超过它会起的数。运行期间机器曾满载的样本只许调高、不许调低。
    - **别人占着的**：每 2 秒量一次整机忙闲（约 10 秒平滑），超出自己放行的部分按整核记给别人。两次量之间开始或结束的活按它订的核扣掉，刚跑完的不会被当成别人的。
    - **不会饿死**：本机没有自己的活在跑时，不管别人多忙都放行一份；排最久的照内存的办法预留。
    - **编译**：仍只等编译线程，不等核（调用方可能正拿着别人在等的锁）。线程池借出去的线程先扣掉别的活订走的核，每份编译至少留一个。
    - 手动给了内存预算的隔离测试调度器不看处理器。
  - **记账**（`heavy_budget.dart`，客户端算好随请求带上）：test 按 import 闭包（2026-11-05 实测：只依赖 `flutter_test` 的 1 个文件 3.3 GB、整 app 4 个文件 5.6 GB，其中约 3.3 GB 是 flutter_tools + 平台 kernel）：闭包 ≤1500 文件 4 GB、更大 6 GB，每多一个测试进程 +512 MB；纯 Dart `dart test` 2 GB；整目录 / 读不出闭包记上限 12 GB。analyze 上限 16 GB（2026-11-10 用户拍板「32 G 起码给到 16 G」，此前 8 GB 上限下 201 次全量 analyze 崩 42 次），**没有写死的记账**（2026-12-02 去掉 8 GB：整次实测 11～17 GB，拆分的各份记 8 GB 实际吃 7～16 GB）。build / 其它记 16 GB。**实测记账**（2026-11-18；2026-12-02 起本机与远端同一条规则 `heavy_history.dart` `heavyBookFromPeaks`）：同一记账类（analyze 按它分析什么，即 `scope`；test 按闭包档 + 进程数，即 `scope` = `testMemScope`，与远端内存键同一个分键函数——2026-12-02 前 test 行没有 scope，这些旧行不再计入，test 的实测记账从固定值重新攒起）近 14 天在本机有 ≥5 次有效运行（跑满 20 秒、有峰值）时，记最近 200 次峰值的 **p95 + 10%**（取整到 256 MB，test 不低于固定值一半，不高于上限）；**没测够的类记先验**：外一层 scope 在本机的实测（拆分 analyze 的一份 → 整个包 → 整个 analyze 类，`dist_plan.dart` `distAnalyzeScopeParent`），都没有才用固定值 / 上限（`heavyLocalBook`）；**撞过上限的类**（`history.jsonl` 记了 Job 上限 `capMb`，峰值到了上限即撞过，`heavyPastCapMb`）至少记那个峰值 + 10%（与远端的 `_pastCap` 同一规则，超过预算则调度器判本机放不下）。开跑前打 `heavy: books N MB …` 说明来由；build / 其它与 `--cap-mb` 运行不测。小测试优先写成纯 Dart 放进 `packages/` 用 `dart test`，省下 flutter_tools 那 3 GB。
  - **同 worktree 互斥**：「本机上写 `build/` 的运行」只有一个判据——`heavy_budget.dart` `heavyNeedFor` 的 `HeavyNeed.worktreeExclusive`（test / build / 其它是，analyze 不是；作业按 `sched_dist_job.dart` `schedJobWritesWorktree` 把 test / itest / build 映射到同一张表）。所有本机执行路径都从它派生、两层都做：**策略层**请求带 `worktreeExclusive`，调度器不让同一 checkout 的两条独占任务重叠——heavy 本机直跑、`pre_push_check` / `flutter_test_failures` 的租约、作业放到本机的每个 test / itest 批次与单任务（analyze / 编译检查），所以同一作业的两个本机批次、同 checkout 的两个作业、作业批次与 heavy 直跑的 test / build 都不会并行；**执行层**运行期间持 `<repo>/.codex-test/heavy/worktree.lock`，只经 `heavy_job.dart` 的 `holdHeavyWorktreeForRun` / `withHeavyWorktreeForRun` 拿（租约走 `SchedEntry.holdHere`，作业本机任务在 `sched_dist_job.dart` 里包住执行器），挡住别的状态目录的调度器与不经调度器的原生库替换（`ensure_native_libs.dart`），子进程经 `FUSHI_HEAVY_WORKTREE_LOCK` 知道锁是父进程的。守卫 `heavy_worktree_writes_guard_test.dart`：本机入口只能是登记过的四个、只经 `holdHere` 或作业拿本机容量；运行的锁只在 `heavy_job.dart` 拿；每个租约请求带 `need.worktreeExclusive`；作业的两个 `SchedJobRequest` 都用 `schedJobWritesWorktree`、执行器只在 `withHeavyWorktreeForRun` 里启动（唯一例外是下一条的独立检出，它持的是检出自己的锁）。2026-11-30 前作业的本机批次两层都没做，重新打开过互抢 `build/native_assets`（`sqlite3.dll`）/ `build/windows` 的伪红。
  - **工作树锁也是准入资源**（BUG-7135，`sched_daemon.dart` `_lookAtLocks`）：锁被别的调度器或不经调度器的程序持着时，要拿它的运行留在队里，不占槽、不占内存，锁一放（持锁进程死了系统自动放）就放行。放行与上锁之间被人抢先的，客户端等 `kHeavyWorktreeLockBrief`（2 秒）就把槽还给调度器（协议 `giveBack`）重新排队，排队时刻照旧，不算失败也不占重试次数；工作树被外人锁着的作业也不预留核和内存，预留了和占着槽一样挡人；原生库准备等同一把锁时一样还槽。由持锁者自己起的嵌套运行带 `locksWorktree: false`，不被这把锁挡，否则父子互等。锁文件与旧版本相同，旧版客户端照旧是拿到槽再等锁。测试 `sched_worktree_lock_test.dart`、`sched_dist_job_test.dart`。
  - **本机独立检出**（代数 75，BUG-6869，`sched_local_checkouts.dart`）：同一份代码可以同时在本机跑几批测试，几批由槽数与内存预算定。工作树没人用时批次照旧原地跑，零准备；被占着时，别的批次各进一个独立检出。
    - **位置**：`<状态目录>/checkouts/<仓库键>/<n>`，旁边 `<n>.json` 记「本机制建的、给哪棵树备好了」，`<n>.lock` 由使用中的批次持有。同一仓库的所有工作树共用，最多与本机常规槽一样多。
    - **怎么准备**：检出的是作业快照（含未提交与未跟踪的改动），用别的机器同一个 `worker_prepare.sh`。git 对象借用源仓库，third_party 硬链接到本机缓存（`FUSHI_VENDORED_LINK=1`），原生库按内容键从 `fushi-native-cache` 拷。同一棵树第二次用不再准备，但先查 `git status`，被测试改脏了就重新准备。
    - **哪些活进来**：只接别的机器此刻接不了的测试，能外派的仍留给它们。现有批次能在检出备好之前干完的不开（同一工作树的各作业合起来算）。
    - **仍要独占工作树**：集成测试、`--update-goldens`、设了测试会读的本机变量（`heavyEnvReadHere`）、没有快照的、编译与其他命令。golden 失败图等测试写在仓库里的产物会留在检出里，路径见日志的 `in <检出>`。
    - **清理**：两天没人用、或超出上限的检出由下一个作业删掉；盘上不足 30 GB 不新建；连续两次准备失败的删掉重建。只删 `<n>.json` 写明是自己建的、路径正好对得上、且是真实目录的；没有记录的目录、被换成链接的都不用也不删，检出里的链接只删链接本身。
    - **实测**（2026-12-25，本机 CPU 满载）：45 个只能在 Windows 跑的文件，一批接一批 90 秒，检出已备好时两批并行 55 秒。新建一个检出 320～390 秒，换一棵树 46～90 秒，同一棵树 0 秒。`du` 每个约 2.9 GB，其中 third_party 约 1.4 GB 是硬链接，实占约 1.5 GB，3 个约 4.5 GB。
    - **旧调度器**：代数 75 之前的不认识，客户端照旧要求独占。
- **专用机内存**（第 55 版）。只在确实专供 CI 的远端 worker 上配置 `"dedicatedMemory": true`。系统预留由物理内存的 1/8 改为 1/16，下限仍为 1024 MiB。总预算另由 `memBudgetShare` 控制，例如 16 GiB 专用机设 `"memBudgetShare": "15/16"`，总预算上限 15360 MiB，实际准入仍要扣除已占用、其他作业的预留和 1024 MiB 系统余量。不会因配置而放宽单项任务的内存估计。默认关闭，不影响其他机器。修改配置后让调度器平滑重启，核对 status 中的 reserve 和 idle room。
- **远端节点**：`workers.local.json` 里除 `kind: local` 之外的每个 worker 是一个节点（`slots: 2` 是一个节点两个槽）。改配置几秒内按节点生效：条目没变的节点原样留着，变了或删了的不再接新活，做完手上的批次再换（代数 59，BUG-6427）。**远端也有内存预算**（代数 13）：预算 = 探测报的内存（`mem_total_mb`：trusted 探测读 `/proc/meminfo` MemTotal / `sysctl hw.memsize`，shim 的 `hello` 同样回报）的 3/4（与本机同一个 `defaultHeavyBudgetMb`）；某台要用别的比例时在它的 worker 项里写 `"memBudgetShare": "4/5"`（`DistWorkerConfig.memBudgetShare`，形如 `<分子>/<分母>`、0 < 比例 ≤ 1，不填即 3/4；`kind: local` 项不收，本机用 `FUSHI_HEAVY_BUDGET_MB`；2026-12-02 用户拍板专用 worker self-linux、self-mac、wight-mac 按 4/5，本机仍 3/4），远端任务按作业的记账计入该节点：test / build / 其它与本机同一份（整目录 test 12 GB……）；**远端按实测记**（代数 15–19，取代代数 14 按 OS 写死的表）：worker 在作业期间量作业进程组的内存之和（`worker_proc.sh` `wp_mem_watch` / `wp_group_mem_mb`：前两秒每 0.2 秒、之后每 2 秒；开跑那一眼不算峰值。Linux 读 `/proc` 的常驻集；**macOS 读 `top` 的 MEM 物理占用，含压缩与换出**——`ps` 的 rss 不含被压缩的页，2026-12-02 self-mac 压缩器里存着 14.5 GB 时，`ps` 把占 0.6–1.2 GB 的进程量成 0–6 MB；Git Bash 量不到 Windows 程序），结束时回报峰值（`::fushi-dist peak-mb::`），**没量到就写 `::fushi-dist peak-none:: <原因>`**（作业在第二眼前就结束了 / 这台读不到进程内存），tasks.jsonl 记 `peakNone`、不记 `peakMb`：「没采到」不是 0，不算样本，`peak-mb:: 0` 也不算（BUG-5797）；快照早于采样器的作业两者都没有，同样不算。**实测是全机的**（`sched_peaks.dart`，2026-12-02 #4794 复审）：每个远端批次的峰值（及撞上限的记录）由调度器追加进 `<heavyStateDir>/remote_peaks.jsonl`（一行 `{node, memKey, peakMb, overCapMb?, endedUs}`，在 `remote_peaks.lock` 排他锁下追加，超 2 MB 砍掉旧的一半），本机所有守护进程——共用的和每个私有的——读写同一份（文件大小或 mtime 变了就重读），私有守护进程只隔离队列和代码、不隔离测量；文件还不存在时从共用与各私有守护进程的 tasks.jsonl 一次性补起。按「节点 × 内存键」取近 14 天、最近 200 次的 **p95 + 10%**（≥5 次，取整 256 MB，`sched_stats.dart` `schedMeasuredBookMb` = `heavyBookFromPeaks`，与本机同一条规则；2026-12-02 前是 p90）。**内存键**（`schedMemKey`，代数 21）= 作业类，analyze 再加它分析什么（`dist_plan.dart` `distAnalyzeScope`：整包是包目录，带路径的是包目录 + 路径集合的 FNV 哈希），test 再加批次形状（`heavy_budget.dart` `testMemScope`，本机记账类与远端内存键共用这一个分键函数：闭包档 `small` / `large` / 读不出闭包的 `dir`，纯 Dart 为 `dart`，再加测试进程数 `:j<n>`——本机按实际进程数，远端只在显式 `-j` 时带，否则各节点按自己的并发量出来的就是该节点的数；如 `test:large:j4`）：拆分 analyze 的各份不按整次 analyze 记账、各份的小峰值也不拉低整次 analyze 的记账；本机历史同理按 `scope` 分类（`HeavyHistoryEntry.scope`，`heavyAnalyzeScope`），旧行没有 scope，算作整个 analyze 类。**没测够的键记先验**（代数 23，`schedMemKeyChain` / `schedBookMbOn`）：外一层键在该节点的实测（`analyze:fushi:<哈希>` → `analyze:fushi` → `analyze`），先验和估计一样按节点预算取小、不作可行性判据；连外层也没有记录就记该作业类上限与节点预算取小（见上「预算即上限，只认实测」；别人占着的 busy 槽只算占槽、不算记账，那份内存由 worker 按整机可用内存当场把关，见下）；不用客户端在本机量出的数。远端也有上限：trusted 节点的命令带 `DIST_MEM_CAP_MB` = 作业类上限且不超过节点预算（代数 20 起；此前是节点内存减八分之一，`schedRemoteCapMb`），超了 worker 收掉整组，并在 stdout 退出行里带 `over-cap=<上限>/<当时用量>`（代数 40，BUG-5993；此前写在 stderr 的 `::fushi-dist over-cap::`，self-mac 长批次里这行会丢、`flutter test` 收 TERM 又以 0 退出，整批被当成退出码 0 收下），调度器只从退出行读，如实记为「被按内存上限收掉」、不算判决、单元改去别处，峰值照样计入记账；**形状固定的键**（`schedMemKeyFixedShape`：analyze 的一个 scope、build）在该节点此后至少记那个峰值 + 10%，下一批的上限放到节点整个预算（`schedRemoteCapMb` `pastCapMb`：撞到的是类上限时，比类上限大的节点不再在同一个上限上一次次收掉它；超过节点预算则判该节点放不下）；test / itest 的键不这样：批次按节点槽位与并发从队列里切，一个胖批次说明不了别的批次，撞上限只算该键的一个峰值样本、单元改去别处（#4794 复审：此前一个胖批次能让整类 test 在 16 GB 节点上 14 天不可行）（2026-12-02 前 self-linux 64 次全量 analyze 36 次被内核 OOM 杀，exit 247）；**内核 OOM killer / macOS jetsam 照样可能抢先**（采样 2 秒一次）：worker 看作业的退出码，137（128 + 9）或 247（flutter analyze 的 analysis server 吃了 -9）且退出行里没有 `over-cap=`，调度器就按「被外部 SIGKILL」处理（代数 40 起由调度器从退出行的码直接认，`DistExitStatus.killedExit`；此前 worker 在 stderr 写 `::fushi-dist killed::`），这时的红不算判决，按节点内存失败处理（节点按退避歇一阵、单元另派、峰值照记）；Linux 另在作业前后读 `/proc/vmstat` 的 `oom_kill`，涨了在退出行带 `oom-kill=<次数>`（代数 40；此前写 stderr 的 `::fushi-dist oom-kill::`），但这是整机计数、两个槽时会把另一槽的 OOM 算进来，所以只作补充：只有退出码既不是 0 也不是命令自己的 1 时才按内存失败处理（代数 21；代数 20 只认 Linux 计数，macOS 的 247 / 137 仍记 red，另一槽的 OOM 会把本槽真红的 1 吞成无结论；此前 self-linux 一天有 14 条 247 记成 red）；shim 节点的命令由已装 shim 决定，不带上限，记账与可行性规则与 trusted 节点相同；没报内存的节点（装的 shim 早于这项，重跑 worker_setup 才有）只按槽。2026-12-02 起因：此前远端只按槽、远端任务记 0 MB，self-linux（16 GB、无 swap、`slots: 2`）上全量 `flutter analyze` 与一个 test 批次并跑，analysis server 涨到约 10 GB 时被内核 OOM killer 杀掉，`flutter analyze` 只打出「Analyzing fushi...」就以 247（= -9 的低 8 位）结束，`/proc/vmstat` 的 `oom_kill` 与之同步加一。16 GB 的节点因此同一时刻只跑一条 analyze 或一条大 test 批次，两个小批次（各 ≤5 GB）仍可并行。**节点能力 = 探测实测的宿主可执行程序 + 配置里的人工能力**：宿主程序（node、ffmpeg、python、能真起 headless 的 Chrome；登记表 `fushi/tool/test_flow/dist_plan.dart` `kDistHostExecutables`）本机在守护进程启动时探测（`fushi/tool/sched/sched_exes.dart`：PATH / PATHEXT，Chrome 按 `kDistChromeCandidates` 真跑一次 `--headless=new --dump-dom about:blank`，开始服务前探完），远端由带 `executables` 的探测问 `worker_slot.sh exes`（trusted 随探测经 stdin 送脚本；shim 发 `hello <规格…>`，由已装的 `slot.sh` 回 `exes=`），首次探测与之后每 30 分钟问一次；shim / slot.sh 早于这项、不回 `exes=` 的节点当作一个都没有（`--status` 写「not reported」）。人工能力（golden、realdata、itest：`kDistConfiguredCapabilities`）只能配置，写在 `capabilities`（`kind: local` 条目给本机节点）；配置里手填的宿主程序能力照常读入但**不算数**。配置文件由客户端在 `hello` 里告诉守护进程，文件 mtime 变了或换了路径，等远端没有在跑的任务时整组重建。节点速度系数按各批「墙钟 / 权重」的指数滑动平均（`DistSpeed`，新批权重 0.6）在守护进程内存里实测，重启归零。
- **测试要什么宿主程序**：`scanSuiteRequirement` 从测试代码自动识别（按 Dart 词法只看代码）：文件里有 `Process.start/run/runSync` 且代码里出现登记程序名的字符串字面量（map 键 / switch case / 下标不算；先放进变量、候选列表再启动也认）、import 了登记的辅助库（`helpers/node_runtime.dart`、`helpers/unified_ffmpeg.dart`、`helpers/native_registry.dart`）、或出现间接入口记号（`CHROME_EXECUTABLE`、`chromeAvailableVia`、`needsChrome: true`）就要求对应能力；`@Tags` / `tags:` 写能力名照旧有效（兜底扫描看不到的启动方式）。选自动识别不选强制标签：漏标就是只在某台机器上红 / 跳过的伪结果（2026-11-30 `feedback_link_script_test` 直接起 node 被派到没 node 的 wight-mac 判红），识别以「宁可多钉」为准。守卫 `fushi/test/tools/dist_host_exe_guard_test.dart`（并入了原 chrome 标签守卫）：测试按名字启动的程序必须登记为宿主能力或基线程序（`kDistBaselinePrograms`）、按名字启动登记程序的辅助库必须登记在 `helpers`、Chrome 候选与 `worker_slot.sh` / `cdp_client.mjs` 一致、探测参数过得了 shim 与 `slot.sh` 的校验。2026-11-30 全仓 6400 个测试文件里 219 个被识别出要宿主程序（node 196、chrome 45、ffmpeg 9、python 6）。
- **私有 checkout 转交的作业也能上云**（代数 70，BUG-6499）：改了调度器的分支用自己的私有守护进程，可外派的作业经 `delegate` 会话交给共用的；转交时带上客户端自己的上云许可（hello 的 purpose 为 `delegate +cloud`），否则整轮合并门既不派云端，也不去叫云端机器。共用守护进程早于代数 70 时不认识，自动退回不带许可的旧握手并打一行说明。替 GitHub 跑的分片不经转交上云。
- **节点的会话能做什么也是能力**（代数 69，BUG-6497）：同一张登记表 `kDistHostExecutables` 除了程序，还登记「系统让不让 worker 的会话做」的三项，只有 Windows 节点可能缺（`onlyOn`；别的平台不用问就算有，判据只在 `dist_plan.dart` `distLacking`）：`dir-links`（原生程序能走自己刚建的目录链接；开了 RedirectionGuard 的 ssh 会话报 errno 448）、`dpapi`（`CryptProtectData` 可用；用密钥登录的 ssh 会话手里没有主密钥）、`wmi`（能查 `Win32_Process`；标准账户的网络登录被拒，`processTable()` 恒为空）。另有 `python3`：按这个名字能起，与 `python` 是两回事（Windows 安装器只装 `python`）。节点侧由 `worker_slot.sh exes`、本机由 `sched_exes.dart` 各自实测（`WindowsApps` 下的商店占位程序要真能起才算）；测试侧按 `markers` 识别（`Link(`、`mklink`、`WindowsSecureStorageFile(`、`processTable(` 等；插件引擎的凭据库第一次存凭据就要 DPAPI）。测试自己没写、调的产品代码写了的，沿 import 认（`DistEntryScan`，BUG-6861）：产品文件里哪个顶层声明会建链接、用 DPAPI 或查 WMI（含经同文件别的声明），用到这个名字的测试就要该能力；经 `test/` 下的辅助文件一路跟到底，产品文件只看它自己这一层，再往下任何页面都会连到整个 app。2026-12-25 全仓 8397 个测试文件里新认出 49 个（`dir-links` 13、`dpapi` 36），都只避开缺这项的 Windows 节点。
- **脚本里才调的程序**：起 shell 又点名仓库里某个 `.sh` 的测试，要求随那个脚本走（`distScriptCapabilities`：脚本按名字起的程序，连同它再调的脚本；先 `command -v` 找过、或把输出丢掉试一下的不算；同名脚本分不清是哪个的不算）。
- **旧 worker / 旧守护进程**：新的探测参数写成没有任何程序会叫的名字（`dir-links=.dir-link`），旧 `slot.sh` 当普通程序找、找不到，其余能力照报；换成新格式它会把整个请求拒掉，节点一项能力都不剩。没报就是没有：旧的 Windows worker 不接这几类套件，别的平台不受影响。登记项的 `since` 是第一个会探测它的代数，客户端把作业交给更老的共用守护进程时不提这项要求（`schedUnitsKnownTo`），按老办法派，不会被当成「没有节点能跑」。
- **按报错识别节点缺的能力**（代数 69，兜底扫描漏认的）：远端 test 批次红了，而且**每一条**报错都是系统在说缺这项（登记项的 `faults`：`errno = 448`、「不受信任的装入点」、`CryptProtectData failed`、插件凭据库的「系统拒绝保护凭据密钥」；程序类统一认 shell 的 `X: command not found`），就不当判决（`SchedRemoteFailureKind.lacks`）：单元换节点跑，该节点 24 小时内（`kSchedLackingFor`，记在健康记录里）不接要这项的套件，其它活照接、不隔离。每个单元只换一次，换了还红就是红；夹着一条别的报错也照判红；本机的结果从不这样改判。
- **远端整机内存把关**（代数 18，BUG-5746 续）：trusted Linux / macOS 节点的每个批次在 worker 上开工前当场准入（`worker_proc.sh` `wp_mem_admit`）：整机可用内存（Linux `/proc/meminfo` MemAvailable；macOS `vm_stat` 的 free + inactive + speculative 页）− 其它已准入作业仍保留的量 − 余量 `DIST_MEM_FLOOR_MB`（节点内存的八分之一、至少 1 GB，`schedRemoteReserveMb`）≥ 作业估计 `DIST_MEM_NEED_MB` 才开工，否则在 stderr 写 `::fushi-dist mem-short:: <估计> <可用> <保留> <余量>` 并以 77 退出、什么都不起。作业估计 = 该节点该内存键的实测 p95 + 10%，没有就用客户端自己的记账，不超过作业类上限（`schedRemoteNeedMb`）；不用上限当估计，因为 worker 量的是真实可用内存，估低了有下面的兜底。
  - **节点侧预留**：准入在 `/tmp/fushi-dist-mem/`（`DIST_MEM_DIR`）的目录锁下判断，并写一条 `res.<pid>`：`<pid> <起始时间> <估计> <已用> <有效期>`。刚开工的作业内存还没涨上来，MemAvailable 看不出它，预留替它占着「估计 − 已用」；采样器每 2 秒把作业进程组的实测常驻内存写进「已用」，作业涨到估计后由实测接管。预留随作业脚本存在、由采样器 / 心跳续期（`DIST_MEM_TTL`，120 秒），脚本死了或没人续期的下一次准入时丢掉；同一台机器上所有会话、所有协调端都走这一个目录，所以两个准入不会同吃一块内存。
  - **兜底**：`DIST_MEM_CAP_MB` 上限照旧；另外作业超过自己的估计、且整机可用内存已不到余量一半时，采样器收掉它（报 over-cap，`<估计> <实测>`），按「超上限换节点」处理、峰值计入记账——被收掉的是超出准入量的那个作业，而不是内核 OOM killer 随手挑的。
  - **调度器侧**：别人占着的 busy 槽只算占槽、不算本调度器的记账，那份内存由 worker 判断；本调度器自己的记账照旧。worker 拒绝（`SchedRemoteFailureKind.memory`）不算单元的失败、日志结果记 busy，**被拒的那个作业**在该节点按 busy 的退避（连续拒绝翻倍）歇一阵、下一批按 worker 报的空间切，期间这个作业不往那里派，只有被拒之后本调度器在那台上结束的批次腾出了不少于当时所缺的内存，才提前再试（代数 90；连续拒绝的次数照计，真跑过一批才清零，所以占着内存的是别人时不会越试越勤），`--status` 的节点行写「short of memory for N job(s)」。**拒收只记在被拒的作业上，不是节点事实**（代数 36，BUG-5969，`sched_daemon.dart` `_Job.memShort` → `SchedJob.memShortWhy` / `memShortUnits`）：拒收说的是「这个作业这批的需求」对「机器当时的空间」，别的作业（本守护进程的或别的守护进程的）需求不同，照常派、由 worker 各自准入；此前它记在全机共用的节点记录里，一个胖作业 13 GB 的批次在 16 GB 的 self-mac 上一晚被拒 246 次，每次都让 self-mac 对本机所有调度器的所有作业歇 30 秒到 4 分钟。**拒收只算暂时不可用，结构上放不下在派发前就判掉**（2026-12-02 复审改正：同日一版按拒收时 worker 报的「可用 − 余量」判该节点对该作业永久不可行、记进作业的 `memRefused`，可用量是运行期的瞬时值——别的批次、别的运行、主人的程序占着时也会不够，本可几分钟后跑成的 suite 被当场判 NOT RUN 退 72；已删）。结构判据只有一个：远端节点的上限 / 预算 = 按比例算的预算与「内存 − 余量」取小（`sched_model.dart` `schedRemoteLimitMb`，`_RemoteNode.memBudgetMb` 与 `schedRemoteCapMb` 同用），即 worker 在空机上最多能准入的量；一批的记账超过它就是「不可行」（`sched_policy.dart` `_memoryLimitBar` → `SchedWaitKind.cannot`），派发前排除、所有节点都放不下时立刻交回（退 72）。发给 worker 的估计（`_remoteMemory` → `DIST_MEM_NEED_MB`）按上限截住，所以 worker 的 mem-short 只能说明「此刻别的东西占着内存」：节点按退避歇一阵，单元等它（`SchedWaitKind.unavailable`），上界交给 `kSchedStalledFor`——被拒的批次不算开跑，单元的「卡住」时钟不清零（`_Job.ran` 只在批次真跑过后调），反复拒收、偶尔放行的节点也拖不住单元超过 10 分钟；满了按「卡住」交回（退 75，见下）。`memBudgetShare` 写到接近 1（如 `1/1`）时预算曾超过 worker 能准入的量，正是这类「派过去必被拒」的来源，现由上限取小消除。批次跑着被 OOM killer / jetsam 收掉（也是 memory 类，但真跑过）则与其它无结论的失败一样计入该单元在这台的失败次数，同一台第二次就不再派。Windows（Git Bash 读不到内存）与 shim 节点（命令由已装 shim 决定，不带环境变量）不把关，仍按「busy 槽结束空闲」。
  - **拒收后缩小的批什么时候变回来**（代数 66，BUG-6441）：作业被拒收后，它在该节点的单元上限（`_MemShort.units`）有两条解除依据：拒收时在跑的本调度器任务结束（BUG-5978）；worker 每次准入成功在 stderr 报的 `::fushi-dist mem-room:: <可用−保留−余量>`（准入那一刻、不含这批自己），调度器按它逐批重算上限（`_roomSeen`），所以占内存的是别的调度器（换代时并存的旧守护进程、别的机器）或机主程序也一样能恢复。空间不到被拒那批的需求时，单元数始终少于被拒的数量，不会来回被拒。
  - **节点的 room：上限与准入同一口径**（代数 40，拍板 infra-sched-remote-limit-vs-admission）：上面的结构上限只看内存总量（self-mac 13056 / self-linux 15872 MB），worker 却按当时可用准入，空闲时也只有约 11.5 / 16.9 GB，没测过的作业（如 analyze）被估成上限、在远端永远被拒。现在 trusted 节点的探测还回报 `mem_idle_mb`（已装的 `worker_proc.sh` `wp_mem_idle_mb`：此刻可用 + 活着的准入预留已占的量，即「机器上没有 fushi 作业时」准入读到的可用量，只读、不删预留），节点记录存 `memIdleMb` / `memIdleUs`（`sched_remote_nodes.dart`，本机所有调度器共用），3 分钟内（`kSchedMemIdleFresh`）的值给出节点的 **room** = `mem_idle_mb` − 余量，不超过结构上限（`sched_model.dart` `schedRemoteRoomMb`，`SchedNode.memRoomMb`）。room 只用在会随机器负载浮动的地方：没测过的作业在该节点的先验记账与发给 worker 的估计（`DIST_MEM_NEED_MB`，`_remoteMemory`；本内存键自己的实测不截）都按 room 截住，所以空机上一定准入；预算求和（`schedBudgetFits`）按 room 与上限取小；test / itest 批次切到需求放得进 room 的单元数（`_roomOf` → `memShortUnits`）；连最小批次的需求都超过 room 时该节点对这个作业算**暂时不可用**（`memShortWhy`，「its room is N MB … < the M MB a batch of this needs」，不算拥塞，按 10 分钟上界），**不再派过去白跑被拒**。room 从不作为「跑不了」的判据（72 仍只看结构上限）：它随主人别的程序浮动，按它判永久不可行就是 #4821 复审否决的错。没报 `mem_idle_mb` 的节点（shim、已装 worker 文件早于这项、探测过期）没有 room，只按结构上限。
  - 代数 19 的「只对带准入的快照放宽」（`workerAdmitsMemory` / `checksMemory`）在代数 20 随「空闲例外」一并删除：不再有按空闲放行的规则，也就无需判断快照是否带准入。
- **节点隔离**（代数 38，BUG-5975）：一个节点上的批次以「是该节点的事」的失败结束——除 busy / taken / leftovers / 内存拒收或被杀 / 被本调度器杀掉 / 超内存上限之外的**任何种类、任何文本**——记进本机所有调度器共享的节点记录（`sched_remote_nodes.dart` `SchedRemoteNodeState.noteInfra`）；**连续 3 次、来自至少 2 个作业**即隔离：节点不健康（`--status` 写「quarantined after N infra failure(s) in a row (last: …)」），一批也不派。隔离 10 分钟起、连续每次翻倍、封顶 6 小时；到期后只派一个**单单元试探批次**（`SchedNode.trialOnly`，全机同一时刻只有一个，记录写锁下 claim，持有者消失 2 小时后过期），任何一批在该节点得到判决（绿或红）即自动解除，试探失败则翻倍。准备输出里出现「机器本身拒绝」的特征（`sched_worker_config.dart` `distMachineFailureLine`：untrusted mount point / errno 448）是隔离的**立即触发**，不再是另一套 6 小时歇法（2026-12-02 wight-win 140 个批次 139 个 infra，BUG-5745；2026-12-08 又 207 批 205 批 infra，"no Python 3" / "fushidicts cmake configure failed" 都不在特征里）。健康探测通了不解除隔离（探测不跑 prepare）。**只有隔离生效之后发出的批次（即试探批次）失败才翻倍**：同一刻发出、一起失败的几批（4 个槽加 analyze、build）只累计 streak，不会把隔离一口气翻到 6 小时（`noteInfra` 的 `startedUs` 早于 `quarantineSinceUs`）。**prepare 失败默认算快照的**（依赖、CMakeLists 坏了），只按 prepareKey 在该节点歇 30 分钟、不进 streak；只有同一个 prepareKey 已在别的节点 ready 过、或在本机跑出过判决（守护进程的 `_preparedOn`，保留最近 64 个 key）时，才算这台节点的问题。节点的 streak / 隔离 / 试探存在独立的 `<key>.health.{a,b}.json`，槽的 `unsettled` 存在 `<key>.unsettled.{a,b}.json`：第 37 代及更早的守护进程读写节点 / 槽记录时只写自己认识的键，放在原记录里会被它们抹掉，它们从不打开这两份；从这一代起记录写回时保留自己不认识的键（`sched_machine_record.dart` `schedKeepUnknown`）。`heavy.dart --stats` 末尾按节点记录列出当前的隔离 / 连续 infra。getting ready（push + prepare）失败时，最后 200 行写进 daemon.log。
- **节点单独弄错的那类 suite 先不派给它**（代数 76，BUG-6864，`sched_node_wary.dart`）：合并门判定为「该机器问题」的红记在 `<heavy 状态目录>/node_faults.jsonl`，守护进程拿它和 `tasks.jsonl` 里该节点跑过的 suite 数（字段 `spawnUnits` 分出「自己起进程的」）比。① 单个 suite：只在该节点红过的，24 小时内不派去，在新的提交上再犯就翻倍，最长 7 天。② 一类 suite（自己起进程的 / 其余的，分开算）：7 天内错 3 次以上、涉及 2 个以上提交、且占该节点跑过的这类 suite 的 2% 以上，就歇 6 小时，每多错一次翻倍，最长 48 小时；到期自动放回，再错一次又歇，不再错就随跑对的数量降到 2% 以下。**只是优先避开，不会没人跑**：别的节点此刻都接不了（离线、不健康、没有同平台的），或这个 suite 已经等了 20 分钟，就照样派给它。已在别处跑着的 suite 不往它那里派第二份。`--status` 的节点行写明避开了什么、为什么、几小时后再试。不按机器名写死，没有人工开关。没有改成「减并发」：实测 wight-win 本来就只有 1 个槽，单独一个 suite 一批照样超时，慢的是起子进程（中位 2.3 倍，p90 6 倍，个别 25 倍）
- **没跑出测试事件的 test 批次不是判决**（代数 41，BUG-6029）：test 批次以非 0 结束、stdout 里一条 `flutter test --reporter json` 事件都没有时，`sched_remote_ssh.dart` `_judge` 判为 infra，单元改派、不记红。输出里有机器拒跑的信号（`sched_worker_config.dart` `distNodeRefusalLine`：文件被占用 / 拒绝访问，含 `distMachineFailureLine` 那几类）→ `machine`，立即隔离；没有说明 → `noEvents`，同一节点自上次判决起第 `kSchedNoEventsQuarantineAfter`（2）次即隔离，不要求来自 2 个作业。起因：wight-win 的 `build/native_assets/windows/sqlite3.dll` 被批次外的进程占着，每批 40 秒 exit 1，1017 个 suite 被 local_gate 记成 never started 的新红。
- **中途死掉、没报出结果的 test 批次也不是判决**（代数 42，BUG-6030）：runner 以非 0 退出、没有 `done` 事件（或一条事件都没有）且没有任何测试报错时，`dist_results.dart` `DistBatchResult.runAborted` 把它记为 infra；`sched_dist_job.dart` 按「没有公平运行」整批换节点重跑一次，没开跑的 suite 不记红。重跑仍中止的没有公平运行，local_gate 照样判不绿（真回归不会被放过）；报过错的批次照旧是判决。起因：本机 `flutter test` 批次中途以 255 退出、stderr 为空，每次在跑的 suite 都不同，gate 历史里 9 次，一次把 111 个没开跑的 suite 记成新红。
- **说全过却少了几份的 test 批次也不是判决**（BUG-6986）：runner 退出 0、`done` 为成功、没有报错，但给它的套件里有几份一条事件都没有，`DistBatchResult.suitesUnreported` 把它记为 infra，整批换节点自动跑一次；那边还缺或有红，照样不是绿。以前判红，而且因为不知道哪个用例红、一次都不复跑，要人手动重跑。
- **测试进程在套件加载前就没了，也不是判决**（BUG-6861）：某个套件只报「Connection closed before test suite loaded」，一条断言都没跑，且整批没有别的报错时，`DistBatchResult.testerGone` 记为 infra，只重跑没起来的那几个套件一次；不避开原节点（只有本机能跑的套件，避开就没处重跑），重跑还这样仍判红。编译失败的报错不是这一句，照旧直接判红；夹着别的报错也照判。
- **本机也按实测记账**（代数 38，BUG-5976）：本机批次的峰值和远端一样写进共享峰值文件（`node_peaks_v3.jsonl`，node = `local`），客户端没带自己的实测（`memMeasured`，heavy.dart 的 heavy_history）时，本机按该内存键在本机的实测 p95 + 10% 记账，而不是客户端发的数——dist_test 发的是测试上限 12288 MB，本机 dist 批次曾一律按它记账（峰值中位 4.4 GB）。
- **develop 的 worker 脚本接受所有仍在运行的调用方代数**（2026-12-04 #4872 二次复审）：每一代守护进程都从 develop 读 worker 脚本装到 trusted 节点（shim 节点由自动更新换成 develop 的），所以 develop 上的 `worker_*.sh` 必须照常接受还在跑的旧代数的命令形状——新增的参数 / 环境变量一律可缺省，缺省时按旧语义走，不能退 2。现有的两处：`DIST_TENURE` 缺省时取锁的当前 owner（`worker_proc.sh` `wp_claim`；旧调用方不留 `handover` 标记，锁不会在它手里被接走，所以安全）；`worker_prepare.sh` 不带 commit 时跳过 checkout 阶段（代数 ≤30 自己先 checkout）。守卫：`fushi/test/tools/dist_worker_watch_test.dart` group「callers of generation 30 and before」用上一代的命令形状调 develop 脚本，必须照常成功；以后改 worker 脚本的调用约定，就往这组里加上一代的形状。
- **节点状态归本机**（代数 29，`fushi/tool/sched/sched_remote_nodes.dart`）：每个远端节点的探测结果（健康与否及原因、Flutter 版本、内存、host 可执行文件、shim 脚本版本）、机器级失败及期限、prepare 失败的 key 及期限（内存拒收代数 36 起归作业，不在这里，见上），记在 `<heavyStateDir>/remote-nodes/<节点>-<哈希>.{a,b}.json`（同上的双份写），改动在 `.write.lock` 下同步读-改-写，本机所有守护进程共用。**同一时刻只有持 `.probe.lock` 的那个守护进程探测**（自己用不了这个节点的守护进程——trusted 节点它还没读到 develop 的 worker 文件——不拿探测锁、不写记录，只读），别的守护进程每轮读结果（`_syncNodes`），记录里半个探测周期内有过探测就不再探。探测结果在写锁内按记录里的最新状态合成（别的守护进程刚记下的机器级失败不会被盖回健康）；探测或写记录出错都在 finally 里放掉探测锁。只属于某个守护进程自己的不健康原因（trusted 节点它还没读到 develop 的 worker 文件）不是机器事实、不进探测结果：`SchedRemote.ownWhy` 每次现读，`_RemoteNode.unhealthyWhy` = 记录的原因 ?? `ownWhy`，读到 worker 文件当轮即重新放置。2026-12-04 #4869 复审起因：N 个守护进程每分钟各探一遍朋友的机器，一个学到的失败（连不上、prepare 不了、内存不够）别的要各自派活再撞一次。
- **健康探测**：有客户端时每 60 秒对每个远端节点发一次 `hello`（20 秒上限）：连不上、暂停、空闲磁盘低于 `min_free_disk_gb`（worker 没报就按 20）、Flutter 版本读不出都算不健康，**放置前就排除**，探测通了再恢复；作业钉的 Flutter 版本（`fushi/.fvmrc`）与节点不同的也不派。不探测 github / pub 可达性。
- **节点只接本平台专属的活**（代数 86，BUG-6915）：机主在 `~/.fushi-worker/limits` 写 `OWN_PLATFORM_ONLY=1`，`hello` 回报 `own_platform_only=yes`，这台只接平台集合恰好是它自己一个平台的单元（只能在 macOS 跑的套件、macOS 编译检查），别的机器能跑的一律不派，哪怕它空着（`sched_policy.dart` `_unitNeedsBar`）。给机主自己在用的机器：每个测试文件的内核约 420 MB，成批跑时整盘持续 300～400 MB/s，会拖慢机主的程序。早于第 86 代的调度器不认识这一项；要立刻全停用 `shim pause`。
- **节点缓存自动清理**（代数 59，BUG-6402）：每 30 分钟的能力探测（`worker_slot.sh exes`）顺带在后台起 `worker_cache.sh sweep`，磁盘低于下限、派不到活的节点也照样清。清的是 2 天没用过的（`DIST_CACHE_UNUSED_DAYS`）：各检出的 `flutter_build`、测试编译缓存、按键保存的原生库、`native/*/target`，以及 macOS 上被杀的 Chrome 留下的自身副本。每类最近用的一份永远留着；正在干活的检出跳过。只管节点自己的检出，机主别处的旧工作树不碰。
- **失败分型**（`_remoteFailed`）：槽忙（锁被别人占着）→ 该槽当作被占 30 秒，连续再忙一次翻一倍、最多 8 倍（`schedBusyBackoffFactor`，批次真拿到槽后清零）；被占期间是节点事实 `SchedNode.busySlots`，**没有预计结束时刻**，hold-back / 最早完成 / 投机 / ETA 都不把它当作「快空了」（代数 9；此前它被当成一个在退避结束时结束的在跑任务，2026-11-30 一个只能在 Windows 跑的单套件作业因此一直为被别的 dist_test 占着的 wight-win 让路、每 30 秒派过去一次又 busy，等了 6 分钟）；连不上 → 节点不健康直到探测通；**prepare 失败 → 同一 prepare key（代数 50 起为 `tree:<快照 Git 树哈希>`，包含原生源码和未提交改动，成功归因也用它；worker 的 `pub.key` 只用于依赖预热）的作业 30 分钟内不再派到这台（cannotPrepare）**；其它失败 → 这些单元不再派到这台；同一单元在同一台第二次连不上 / prepare 失败也不再派到这台。槽忙不算单元的失败（不进 avoid，同节点别的空槽照用）。一个单元在两台不同机器上都失败后只能回本机（作业允许时）。**「单元还有没有出路」只有一个判定点**（`sched_policy.dart` `schedUnitOutlet`，与放置同一套可行性，加上「每个槽都被别人的运行占着」的节点），守护进程每一轮对每个待放单元都问一次、不缓存结论：再也放不下 → 立刻作为放不下交回（`noNode` 只表示**配置里根本没有**有该平台 / 能力的节点（`schedNoConfiguredNode`，与作业无关），只有这种 Linux 套件才「留给 CI」（`DistNoWorker.forUnit`）；节点存在但对本作业不可用——不在 `--workers` 里、快照没建成所以远端不许、Flutter 版本不同、都失败过——一律算没跑、判红。2026-11-30 前 `noNode` 按「本作业去掉 avoid 后仍放不下」算，Flutter 不符 / 没快照 / `--workers` 排除时 Linux 专属套件没跑也 PASSED）；暂时放不下（能跑的节点都不健康 / cannotPrepare / 每槽都被别人占 / worker 刚报内存暂缺在退避）→ 自上次真正开跑起累计卡住满 10 分钟（`kSchedStalledFor`，排在自己任务后面等槽不算；被 worker 按内存拒收的批次不算开跑）就交回。**拥塞不算卡住**（代数 36，BUG-5969）：能跑它的节点都健康、只是被别的工作占着——槽全被别的运行占着，或 worker 拒收时有别的已准入工作占着内存（`held` > 0）或节点上有别的运行（`SchedJob.memShortCongested`，`SchedOutlet.congested`）——这段时间另记一只钟，上限 60 分钟（`kSchedCongestedFor`），不按 10 分钟判 NOT RUN；节点不健康、prepare 失败、或拒收时节点上没有别的工作（空闲也放不下）仍按 10 分钟。起因：#5015 的 local_gate 有 3 个只能在 mac 跑的 suite，self-mac 只是被别的 gate 的批次占着（可用 5780 MB、其中 2821 MB 被已准入工作占着），等满 600 s 被判 NOT RUN。即有界规则：所有节点对单元都是「配置上就不满足 / 本作业已排除 / 超过节点内存上限 / 已失败过」→ 立即结束（结构上不可行）；只剩暂时不可用的 → 累计 10 分钟后结束（卡住）。交回消息 `unplaceable` 带 `stalled` 区分两者。**退出码分开**：结构上不可行退 72（重排没用，改节点或参数才行），卡住退 75（与 `--wait-max-min` 到点同类：没跑、等可用节点等到了上界，稍后重排可能就跑成）——两者对调用方的处置不同，所以不共用 72。test 作业里没跑的 suite 全是交回的（不留给 CI）、跑了的都绿时：其中有结构上不可行的，末行 `DIST TEST VERDICT: NOT RUN - no node can run N of M suite(s)...: <逐节点原因>`、退 72；全是卡住的，末行 `DIST TEST VERDICT: NOT RUN - no node was available for N of M suite(s)...`、退 75（`sched_dist_job.dart` `schedTestExitCode`；此前退 1，与真红分不开），有红批次仍退 1。单个作业（analyze / build）同理：`DIST ...: NOT RUN - no node can run it: ...` 退 72，`DIST ...: NOT RUN - no node was available: ...` 退 75。2026-11-30 首次联调一个只能在 Linux 跑的单元在唯一的 Linux 节点失败后永远排队（「1 suites left」），根因是「永不可放」结论在失败前就缓存了、复查又是另一套不看平台的判定；守卫是 `sched_daemon_test.dart`「every unit ends, whatever the nodes do」（随机失败序列下作业总会结束）。
- **安卓编译检查断在下载上，就在那台接着编**（BUG-6987，`worker_build.sh` `build_cut_off`）：Gradle 报的每一条失败都是「取不到资源」（断连、超时、5xx、408 / 429）时，在同一个检出里再起 Gradle，最多两次，做完的任务不重做。文件不存在、其它 4xx、夹着任何别的失败，都立刻报红。两次都续不上，才由发起的机器自己编。
- **远端批次怎么结束的**（代数 37，BUG-5974，`sched_worker_config.dart` `distRemoteEnd`）：`worker_run.sh` / `worker_analyze.sh` / `worker_build.sh` / `worker_watch.sh`（prepare）一旦开工，退出前往 **stdout** 最后写一行 `::fushi-dist exit:: <nonce> <rc>[ over-cap=<上限>/<用量>][ oom-kill=<次数>]`（`worker_proc.sh` `wp_exit`；字段由 `wp_work_end` 填，代数 40 / BUG-5993：「这次结束不算判决」的事实与退出码同一行到达，调度器只认这一行，`sched_worker_config.dart` `DistExitStatus`；stderr 上只剩峰值记账与开工前的拒收），含 TERM / INT / HUP trap 路径；开工前的拒绝——busy、refused、内存不够、缺工具链——不写，照旧靠 stderr 标签）。`<nonce>` 由调度器每步现生成（`DistExitLine`）：trusted 走 `DIST_EXIT_NONCE`，shim 走 `exit-line <nonce> <步骤>`（hello 报 `exit_line=yes` 才发）；`worker_proc.sh` 一被 source 就把它从环境取走，工作进程看不到。只认 nonce 对得上、字节完全一致、且是 stdout **最后一行**的那一行（`DistExitTail` 把疑似的一行压到下一行来了再放行为普通输出），工作自己打印的标记行伪造不了结论。调度器据此分四支：有这一行 → 按它的 rc 判结果，**远端测试自己退 255 照样记红**、不换节点；没有这一行且 ssh 退 255 → 连接层失败（infra，换节点）；没有这一行且 ssh 退负数（Windows OpenSSH 下远端被信号杀 = -1）→ 远端进程异常终止（infra，换节点，不再把 -1 当测试退出码）；发了 nonce、工作已开跑（ssh 退 0，或 stdout 有输出）却没有这一行 → 结束报告在路上丢了（`DistRemoteNoExitLine`，infra，换节点；代数 40，不再把 ssh 的 0 当判决）；其余照旧（`distRemoteExitCode` 读标签）。lock / prepare / kill / 装脚本 / 探测这些控制步骤也经同一个 `distRemoteEnd`（`_remoteEnd` / `_stepCode`）：255 → unreachable，负数 → ended abnormally（`other`，不再被当成 prepare 失败或远端退出码）。这一行在 stdout 上、在工作所有输出之后，所以收到它就收全了输出；被采样器收掉后 `worker_run.sh` 不再跑后续分块、`worker_build.sh` 不再跑后续步骤（`wp_over`）；它不转发给作业。ssh 退出后 stdout 在 10 秒（`kSchedOutputDrain`）内还没收尾的批次记 infra（输出途中被截断，BUG-5983）；作业侧 `DistBatchResult.streamCut`：运行器退 0 却没有 `done`、也没有错误事件，同样算 infra（首跑换节点、复跑记 `rerunInfra`），不再判 redOnBoth。trusted 节点在 `workers.local.json` 写 `"scratchDir": "/abs/path"` 时，以 `DIST_SCRATCH_DIR` 交给 worker（BUG-5982；shim 节点由主人写 `~/.fushi-dist/scratch-dir`）。老 worker 脚本（还没自动更新的 shim）和没收到 nonce 的步骤没有这一行，255 仍按连接失败处理；代数 36 及更早的守护进程会把这一行当一行普通输出转给作业（开工后才写，不影响它们的 busy / refused / 内存拒收判定）。
- **重型套件按个数切批**（代数 40，BUG-5993）：单个 tester 就占数 GB 的套件（整仓源码解析成语法树的守卫）在文件头写 `@Tags(<String>['mem-heavy'])` + `library;`（`dart_test.yaml` 已声明；`dist_plan.dart` `kDistMemHeavyTag` → `SuiteRequirement.memHeavy` → `SchedUnit.memHeavy`，随单元上线）。切批（`sched_policy.dart` `_cut`）时一批最多放 `schedMemHeavyMost(批次上限)` 个（上限 = 作业类上限与节点预算取小；`(上限 - kDistTestBatchBaseMb 4096) / kDistMemHeavySuiteMb 5120`，至少 1 个，12 GB 上限即 1 个），多的留给后面的批次；发给 worker 的估计（`DIST_MEM_NEED_MB`）至少是 `schedMemHeavyNeedMb(重型个数)`（`schedRemoteNeedMb` 的 `heavyMb`），尺寸档的实测再小也不低于它。起因：5 个全仓 AST 守卫在 `--concurrency=5` 的同一批里同时加载，self-mac 上组内存越过 12 GB，此前批次只按尺寸档记账。新写的全仓守卫若单跑峰值上 GB 级，加这个标签。
- **远端槽归本机、不归某个守护进程**（代数 29，`fushi/tool/sched/sched_remote_claims.dart`）：一个远端槽（按 host + checkout 路径定键）的 tenure、是否持锁、已推 / 已 prepare 的提交、最近一次使用与使用者，只记在 `<heavyStateDir>/remote-slots-2/<节点>-<哈希>.{a,b}.json`（代数 31 从 `remote-slots/` 挪来：代数 31 的 shim 步骤带 `as <tenure>`，与发裸步骤的代数 30 及以前的守护进程不共用 tenure）（两份交替写，每份带序号与 sha256 校验和，读取取最新的完整一份，写到一半崩溃也只丢这一次写、不会把记录写空；`sched_machine_record.dart`）；谁**此刻**在用由同名 `.lock` 上的 OS 排他锁说了算（`SchedRemoteSlotClaim`）。认领只覆盖一次使用：批次从 `ready()` 拿到 → 任务结束时守护进程 `yieldSlot()` 放（每个远端任务结束都走 `_finishTask` 这一处）；预推、空闲释放只在自己那一段里认领。批与批之间不占认领，本机别的守护进程随即以**同一个 tenure** 接着用（远端锁本来就写着它，不用重拿、不等 15 分钟陈旧），读记录即知 warm / have。别的守护进程正在用的槽（`SchedRemote.inUseElsewhere`，每轮随本机外来占用一起读）放进 `SchedNode.busySlots` 绕开、**不退避**；放置后、拿槽前被别人抢先认领回 `taken`（不算失败、不退避、单元退回）。`busy` 只剩「本机调度器都不认识的 run」（别的机器、本机代数 29 以前的守护进程），消息里写明。空闲释放（`release(idleFor:)`）与退出时的 `close()` 不放别的守护进程刚用过（10 分钟内）的槽；守护进程死掉时 OS 锁随之释放，记录留给下一个。2026-12-04 起因：每个守护进程各记一份 tenure、提交即给所有槽预推拿锁、空闲 10 分钟才放，共用守护进程撞到的 471 次 busy 里 58 个 run id 有 51 个是本机私有守护进程的 tenure（单个 run id 被撞 55 次），self-mac 两槽占用率 0.02。锁丢了（含步骤卡死）一律以原 tenure 重拿，远端若仍以它持锁即认作自己的，不会撞上本机自己留下的锁。**正常续租与接管不可信状态分开**：锁丢过（`lost()`），或读到的记录还标着「在用」（`inUse`，它的守护进程没放就没了）时，这个槽按冷处理（held / warm / have 清空），重拿时走**回收**：trusted 发 `worker_slot.sh take <checkout> <tenure> 0 reclaim`（owner 是自己也先跑 `worker_kill.sh` 收掉上一步留下的进程），shim 在 `lock` 成功后先发 `kill <slot>`，确认收完才 checkout / 跑；kill 失败则这次拿槽算失败，下次再回收；`worker_slot.sh` 回收时没有 `worker_kill.sh` 或它退非 0 都以 2 拒绝、锁仍归自己，新拿锁时 `worker_kill.sh` 退非 0 则放掉刚拿的锁再拒绝（2026-12-04 #4869 复审：同 tenure 重拿时 worker 只 touch 锁，下一批与卡死步骤的残留进程并排跑）。**远端没确认结束的一步也走回收**（代数 38，BUG-5980）：批次（或 prepare）的 ssh 退 255 且没有退出行、远端被信号杀、或本调度器 kill 了但 `worker_kill.sh` / shim `kill` 没答 0 时，远端可能还在跑（掉线的 `worker_run.sh` 要等心跳写失败、最多 30 s 才停），槽记为 `unsettled`（写进本机槽记录，带哪个调度器、哪一步）；本机**任一**守护进程下一次 `ready()` 这个槽先以原 tenure 回收（warm / have 不清、不重新 prepare），成功才清；`run()` 在 `unsettled` 时直接拒。放锁（`finish` / `drop`）后清掉——下一次是新锁，新锁本来就先收残留。2026-12-08 起因：t1932 掉线 23 ms 后 t1936 在同一槽开跑；第 37 代及以前的守护进程不认这一项，靠远端 `wp_claim` 判 busy(75) 兜底（BUG-5973）。日志与远端消息里槽一律按 worker 的编号写 `节点#N`（从 1 数，`sched_model.dart` `schedSlotLabel`，守护进程与 `sched_remote_ssh.dart` 同用）。
- **checkout 当缓存、锁长期持有**（`sched_remote_ssh.dart`）：每个远端槽的 checkout 锁由守护进程以一个 tenure id 拿一次（shim `lock <slot> <id> 0` / trusted `worker_slot.sh take`，从不等），**跨批次、跨作业一直持有**（批间可被别的机器接走，见下条）；空闲 10 分钟或守护进程退出 / 退休 / 配置重载时 `finish` / `drop` 放掉。**哪些槽持着锁按本机的槽记录算**（`SchedRemote.heldSlots`：自己认领着的槽看内存里的状态，没认领的读 `remote-slots-2/` 记录——本机任一守护进程拿的锁都算，在拿锁处登记，`ready()` 与预推都算），守护进程的空闲释放、退出、重载都按它来，且不放别的守护进程 10 分钟内用过的槽；只被预推拿过、从没跑任务的槽从第一次看到持有起算空闲（2026-11-30 前守护进程自己另记一份、只在任务开跑时登记，这种槽要等 worker 侧 15 分钟陈旧接管，继任者期间只收到 busy）。锁心跳只由在 checkout 上干活的脚本给，所以批与批之间超过 8 分钟没确认就先以自己的 tenure 再 `take` 一次续上（worker 15 分钟无心跳即接管）。锁丢了就重拿、该槽按冷处理。
- **批间可让出**（代数 31，BUG-5831，`worker_slot.sh` `take ... handover`）：守护进程拿锁时一律声明可让出（trusted 的 `take` 带 `handover`；shim 的 `lock <slot> <tenure> 0 handover`，老 shim 回 `usage: lock` 就退回不带它的老锁、本守护进程不再问），锁目录里留 `handover` 标记。别的协调端（另一台机器）来拿时，标记在、没有活着的 holder、且锁的心跳已有 `HOLDER_GRACE`（120 秒）没动，就当场接管（照样先跑 `worker_kill.sh` 收残留），不再等原主人 10 分钟空闲释放或 15 分钟陈旧。安全靠每一步都核对 tenure：trusted 每条命令前的 owner 检查，shim 的步骤一律发 `as <tenure> prepare|run|analyze|build ...`，锁已归别人就以 `slot is not locked by <tenure>` 拒绝（只认非空 owner 的老检查会让本机的批次跑在别人的 checkout 上）；每一步核对通过时顺带刷新心跳，所以一批的各步之间不会被接走。动工作树的步骤从第一条命令起就是 holder：checkout 是 `worker_prepare.sh <commit>` 在 `worker_watch.sh` 下的第一个阶段（不再是 shim 的 `quiet_step` / trusted 单独的 checkout 步，那两处在 watch 之外、最长 15 分钟没有活 holder），trusted 的 prepare 也带 owner 检查；每个 worker 脚本（watch、`wp_work_begin`）先写 holder、再核对锁归调用方传入的 `DIST_TENURE`（`worker_proc.sh` `wp_claim`），对不上以 `slot is not locked by` 退 2，不再按「开始时的 owner」认主人。接管一方先把锁目录 `mv` 成 `lock.aside.<pid>`，在挪走的那份上判 owner / 心跳 / holder，不符就放回（`try_lock` / `takeable`）：两边的先后顺序保证总有一方看见另一方。新建锁（mkdir）与挪走—判断—放回整套都在接管者共用的 `take.lock` 的 flock 下串行（经 perl 的 flock 拿，fd 9；Git for Windows 没有 flock(1)，perl 在 macOS / Linux / Git Bash 上都有，一套实现），主人的步骤不进它；被占时来者判 busy，持有者无论怎么结束内核都立刻放锁，没有 pid 文件、没有判死。过渡期（BUG-5836）：代数 ≤30 的调度器发的是旧版 `worker_slot.sh`，不认 `take.lock`；全部调度器升到 31 之前，trusted 节点上还有一个毫秒级窗口，旧接管者的 `mkdir` 可能落在新接管者挪开判断的空位上，进而杀掉原主人的活工作。放回是不合并的改名，锁位上已有锁就两份都原样留着、绝不吞掉；接管者挪走后死掉留下的 aside，由下一个接管者在锁位空时放回原主人。推送（`git-receive-pack`）不核对 tenure：它只写本 run 自己的 `refs/dist/<tenure>`、对象和 `refs/dist/base`（下次推送的协商提示），不碰工作树 / HEAD / 锁，丢了锁的 run 下一步 `as` 就被拒（见 `worker_shim.sh` `cmd_receive` 注释）。批次开跑时发现锁已被接走：没跑、不算单元的失败（`SchedRemoteResult.infraKind` = busy，按 busy 退避，槽按冷处理）。不带 `handover` 的续租撤回标记（代数 30 及以前的协调端拿的锁照旧只按陈旧接管）。选这条、不选「每批拿锁、批完即放」：实测本机日志里 shim 节点一次 `lock` 平均 6.6 秒（205 次），远端批次中位数 14～45 秒，shim 节点（self-linux / self-mac / wight-win）6958 个批次里 2743 个与上一批相隔 5 秒～8 分钟——每批拿放会让这些批次各多付一次拿锁（约 5 小时），而批间可让出只在真有别的机器来拿时才付冷启动。取不到 `worker_kill.sh`（没装或退非 0）时 `take` 一律以 2 拒绝（新拿的锁随即放掉，回收则锁仍归自己），调度器记为 `leftovers`：该槽按 busy 退避，不算单元的失败。
- **推送去重与预推**：每个槽记本 tenure 已推过的快照提交（`have`）与已 checkout + prepare 的提交（`warm`）；`ready()` 只在缺这个提交时推（强推到 `refs/dist/<tenure>`，外加 `refs/dist/base`）、只在不 warm 时重新 checkout + `worker_prepare.sh`（依赖没变约 1～2 秒）。作业一提交，守护进程就给**策略认为能接这个作业的**远端节点（`sched_policy.dart` `schedFeasibleNodes`，与放置同一套可行性：健康、作业 nodes、允许远端、Flutter 版本、cannotPrepare、单元的平台 / 能力 / avoid，不看槽空不空）的每个槽**预推**快照（`prefetch`），批次轮到时不用再等推送；接不了的节点不推、也不为它锁槽。**预推给批次让路、作废就不推**（代数 68，BUG-6496）：派到槽上的批次（`ready`）先于还在排队的预推，在途的预推若是别的快照就停下、过后补推；提交它的作业已经结束就不推了。**准备中的批次停得掉**：取消、被抢先跑完时，`kill` 对推快照 / 准备 / 还在排队的批次同样生效，当场放名额；准备在对面可能没停的，这个槽记为未了结，下一批先清掉再用。发往云端机器的快照只有 git 报了进展才算有动静，机器收工、换了或失联时随即结束。快照 = HEAD + 未提交改动，密钥按 HEAD（`dist_snapshot.dart`）。槽已经停在这批的快照上时，`ready()` 不碰正在推的下一个快照，两件事并排做（BUG-7124）；只有这批自己还有东西要推或要准备时才把预推停掉。以前每派一批都停一次：三小时里停掉 219 次推送，换提交时的准备因此总要等推送。
- **换代时没开跑的一起走**（代数 104，BUG-7017，`_handOver`）：退役的调度器把一份都没开跑的请求退回客户端，客户端改投新的，换几次投几次，按最初提交的时间排，不退 71。已经开跑过的作业、旧客户端（代数 103 及以前）的请求仍由旧调度器跑完。
- **发往云端机器的快照一次一份**（代数 103，BUG-7013，`sched_cloud_box.dart` `CloudUplink`）：它们走同一条上行，十几份同时推会一起超时。排队的那份每 20 秒说一声前面还有几份，看门狗不会当成卡死。信箱里已有同一份内容时，只把那个提交推到新分支，不再传文件。本机仓库里没有信箱里任何一份的基底时（会话作业的仓库只有它自己那份），先把基底的目录取到 `<仓库>-bases`（`--filter=blob:none`），再只传变了的文件。
- **没送到不等于没跑成**（代数 103，BUG-7012）：快照没推出去归 `link`，不算机器的错，也不算测试的错，槽歇一会儿再推。批次没开跑就退回的，只让那几份避开那一台，原因照实写（`not run there: …`）；真开跑过、在两台上都没有结论的才不再上别的机器（`cut short on …`）；一份快照在 3 台上都准备不起来才算快照自己的问题。
- **worker 侧进程树**：作业脚本的子进程一律经 `worker_proc.sh` `wp_spawn` 起在**自己的进程组**里（组号 = 子进程 pid），子进程结束后 `wp_reap` 收掉组里剩下的（工具没停的 flutter_tester、它起的守护进程），trap / `worker_kill.sh` 按组杀；子进程已死而组还在时 `worker_kill.sh` 照样收（内核不会把在用的组号分给新进程）。2026-12-02 前子进程用裸 `&` 起、留在脚本（或 ssh 登录 shell）的组里，`kill -- -<子进程>` 什么也打不到，只能杀到动手那一刻收集到的进程树：self-linux 上一个父进程已是 init 的 flutter_tester 留了一天半（0.9 GB）。守卫 `dist_worker_watch_test.dart`（工作脚本不准用裸 `&` + `$!` 起子进程）。
- **批次临时根放节点声明的 scratch 目录**（BUG-5971 / BUG-5982，`worker_run.sh`）：每批的 TMPDIR 在 `<scratch>/fushi-dist-<uid>-<checkout 哈希>/tmp-<pid>`，不在 checkout 里，也不凭 `$TMPDIR` / `/tmp` 猜。scratch 依次取 `DIST_SCRATCH_DIR`、节点主人写在 `~/.fushi-dist/scratch-dir` 第一行的路径、`/var/tmp`（Windows 为本用户 `%TEMP%`）。开工前检查：目录存在、Linux 上不是 tmpfs / ramfs、可用空间不少于 `DIST_SCRATCH_MIN_MB`（默认 6144），挂载带配额时再以本账户 `fallocate` 试占；不满足就 `error: scratch ...` 退 2（换节点），不让测试撞配额。self-linux 的 /tmp 是带 usrquota 的 tmpfs，kernel .dill 曾撞配额（2026-12-08）。
- **worker 侧**（`fushi/tool/dist_test/worker_*.sh`）：会话绑定、停滞上限、陈旧锁接管、多份原生库缓存不变，见 [dist 规格](../specs/2026-10-24-distributed-unit-tests.md)「worker 上的活绑定会话与进展」。`worker_slot.sh` 是新设计里 checkout 锁的唯一实现（拿锁 / 心跳 / 接管 / 批间让出 / 宿主程序探测），**不是过渡层**，调度器的 `sched_remote_ssh.dart` 是它唯一的调用方；现在只有 `take` / `drop` / `exes`（票队列与 `yield` 已删；`[waitSeconds]` 参数接受但忽略，是给旧 shim 的兼容，见 §8 登记表）。

## 4. 调度策略（`sched_policy.dart`，纯函数，`--replay` 与 ETA 用同一个）

- **可行性**：节点健康；在作业的 `nodes` 内（`--workers`）；本机要 `localAllowed`、远端要 `remoteAllowed`；单元的平台 / 能力（golden、realdata、itest 与 node、ffmpeg、python、chrome …）；远端 Flutter 版本等于作业的；prepare key 不在 cannotPrepare；单元没在该节点失败过；有空槽（foreign 槽算占用）；一批的记账不超过该节点预算（超过即「跑不了」，不排队、不计入预测，等待原因写明两个数；`sched_policy.dart` `_memoryLimitBar`，所有作业类同一条），且与在跑任务的记账之和放得进预算；同 worktree 的独占任务不重叠。
- **优先级**（代数 44，2026-12-09；分支上先占的是 39，合入时 develop 已到 43）：作业带 `SchedPriority`（`normal` / `gate`），排序先按优先级、同级内再走下面的公平规则（加急和开发小作业在它们前面，见后两条）；正在跑的批次不抢占。`gate` 只给合并门：`local_gate.dart` 起的每个 `dist_test` 都只经 `_runDistTest`、带环境变量 `FUSHI_SCHED_PRIORITY=gate`（不用 `--priority=gate` 参数：merge-base 那侧跑的是 base 自己的旧 `dist_test`，不认识新参数会 exit 64，整轮基线作废），别的入口不许要 gate 级（守卫 `sched_priority_test.dart`），别的作业和租约不是 `normal` 就是带理由的加急。gate 作业只被本机内存挡时当轮就预留，不等 5 分钟；normal 的预留不挡 gate。起因：一次本机门墙钟 80 分钟、批次实跑 33 分钟，其余都排在开发会话后面。优先级随委托线走（`submit` 的 `priority` 字段，委托协议 2）：私有 checkout 交给共用守护进程的作业在那边照样按 gate 排。**局限**：只在同一个守护进程内排序；钉在本机、不经委托的作业（租约、无快照的作业）和共用守护进程之间仍先到先得；委托协议号与共用守护进程不同（develop 尚未合入本改动）时作业只在本机跑。
- **加急**（代数 90，2026-12-30 用户要求「速度优化、修复等优先排队」；`fushi/tool/sched/sched_urgent.dart`、`fushi/tool/test_flow/heavy_urgent.dart`）：次序是加急 → 开发小作业 → 合并门 → 其他开发作业 → 协助分片，不抢占在跑的。
  - **谁算加急**：① 声明，`--urgent="<理由>"` 或 `FUSHI_SCHED_URGENT`；② 自动，检出相对 `origin/develop` 分叉点的改动（含未提交、未跟踪）过半落在调度器 / 本机重活 / 测试分发 / 构建提速工具（范围只写在 `kHeavyToolingPaths`，`tool/claude_hooks/` 里只算把重活送进调度器和管等待的那几个钩子；`docs/`、`CLAUDE.md`、`.claude/agents/`、`fushi/test/tools/` 和钩子的 `*.test.mjs` 不参与计数），所以顺带改了几个调度文件的大集成分支不算。自动只给点名测试文件的测试、analyze、构建和租约，成目录的测试要自己声明。判定先只对这几个路径跑 `git diff`，绝大多数检出到此为止。
  - **合并门不受影响**：命令已带优先级（`FUSHI_SCHED_PRIORITY` 或 `--priority=`）时不再判加急，`local_gate` 起的作业从加急的检出或 shell 里跑出来仍是 gate。`FUSHI_SCHED_PRIORITY=urgent` 不存在：加急必须有理由。
  - **轮流先跑，谁也不饿死谁**（`fushi/tool/sched/sched_share.dart`，每台机器一本账）。记的是时间：加急把别人挡在外面多久。
    - **什么算挡**：某个别的作业，假如这台机器上没有加急（在跑的和给它留的内存），此刻就会开跑，现在却开不了（谁先给自己留内存也按没有加急时算）。内存是整台机器共用的，所以轻量道里的加急 analyze 占掉构建缺的内存也算。被别人自己的活挡着的不算：合并门一直占着内存，普通 analyze 本来就轮不到，和加急无关。
    - **记和还**：挡着人时，他等的那种位置（槽或轻量道）全被加急占着，每分钟记 1 分钟；占一半，不记不还；占得更少或谁也没挡，就还，最多每分钟还 1 分钟。两种位置都有人等就按被占得多的那种。还账不看别人有没有真跑起来，所以没有还不掉的账。
    - **冻结**：有人在等、但没有本调度器的活时他也用不了这台机器（槽被别的调度器占满、机器不健康、内存被别人占着），既不记也不还，也不约束加急。
    - **排**：欠满 15 分钟之前加急在那台机器上排最前，之后轮到别人，还清了再轮到加急。还清之后仍没挡着人的时间（别人的批次还没跑完，或没人等）留给加急的下一轮，最多再加 15 分钟。加急排在最前的那个要等别人在跑的批次结束才有内存时，这段等待照样记账，但轮次等它开跑了才换。
    - **轮到别人时**，加急排在其他开发作业后面（同时是开发小作业的按小作业排），只捡别人用不上的空位和内存：不管在跑的按什么先后结束，剩下的旁边原本开得了的别人，有了它也得照样开得了（包括它一占就会给自己留内存、挡住后面人的那个）。例外只有一个：按估算能赶在**别人自己**在跑的批次结束之前跑完的，可以用他们那批腾出来才有的地方；赶在加急自己的批次之前不算，否则估算偏短时一批带一批，永远接得上（2026-12-30 模拟：40 GB 上加急实际用时是估算的 2.5 倍，合并门 40 小时只跑了 4 批；64 GB 上 2 倍时一批没跑）。远端 worker 因内存不够退回过别人而加急正在那里跑时，等它跑完再派。
    - **保证**，不论几个槽、几条道、多少内存、别人之间谁挡谁，也不论估算准不准（`sched_urgent_share_test.dart` 估算准、`sched_urgent_estimates_test.dart` 每批实际用时是估算的 0.4～6 倍且有一种加急长期 2～4 倍，两份合起来 168 组随机机器和活，每组 30 小时）：
      - 只要有人在等又用得上，加急挡掉的平均不超过一半，另加「15 分钟 + 双方各一批」的一半。别的作业合起来至少得到没有加急时的约一半；随机场景里九成在 49% 上下或更高，最差见下表。
      - 加急不会被饿死：最多让「15 分钟 + 双方各一批」，再加在跑的跑完，就又轮到它，而且那一轮至少开跑一批。随机场景里它一般得到独占时的一半，最差见下表。别人的批次比 30 分钟长时，加急每轮只有 30 分钟或自己的一批，可能不到一半。
      - 没人等、或者别人用不上的，加急照用，不计账，所以它跑掉的槽位时间可以超过一半。例如 40 GB 机器上一个构建旁边放不下第二个构建，却放得下一个 analyze。
      - 实测（2026-12-30，单台机器、没有外部占用；份额 = 占到的槽 / 道 / 内存里最多的那项，除以没有对方时的；比测试多抽了种子）：

        | 估算 | 组数 | 别人最差 / 九成高于 / 中位 | 加急最差 / 九成高于 / 中位 |
        |---|---|---|---|
        | 准 | 156 | 44% / 49% / 50% | 34% / 50% / 50% |
        | 每批 0.4～6 倍，内存紧，加急 2～3 种 | 252 | 36% / 49% / 50% | 24% / 45% / 51% |

        最差那几组两边的等待上限都没破：加急最差的是别人一批就跑一两个小时（见上一条）。
    - **最长等多久**（指别人里排在最前的那个，按实际用时，不是按估算）：等在跑的跑完，再加至多 30 分钟和加急的一整批。加急一批 120 分钟，就可能等两个半小时。
      - 在跑的也可能是**别人自己最长的一批**：2 槽机器上合并门一批跑 600 分钟，两边各占一个槽，这 600 分钟里另一个槽可以一直开加急，普通任务等满 600 分钟。
      - 机器被别的调度器占着或掉线的时间不算在内。
    - **边界**：
      - 保证的是「别的作业」合起来那一半，它们之间谁先仍按原规则。合并门一直有活时那一半全归合并门，**普通任务可能为 0**；2 槽、合并门一次只跑一批时也是这样（没有加急时普通任务能用第二个槽）。
      - 等着的才算人。一批跑完才提交下一批的，中间那一刻没人等，加急会接着开跑，他要等那一批跑完。
      - 加急之间先来先跑；先来的给自己留内存时，后来的只要不耽误它（不管在跑的按什么先后结束，它的内存和槽都还够），仍可以先用。
      - 加急声明的小作业在别人那一轮里仍有小作业自己的那份。原生编译不占槽，只与别的编译争编译线程，不记账。
      - 账在守护进程内存里，重启后从零记，共用与私有守护进程各记各的。
    - 换掉的几版都是「别人在这一处真跑掉多少才还多少」，槽和轻量道各记一本。它要逐处判断谁挡了谁、谁在还，每补一处漏一处，最后一版在 64 GB 机器上让加急掉到 0.3%、内存还空着（2026-12-30）。
    - 放在普通作业后面而不是混进公平排序，是因为公平规则先挑剩余工作少的，源源不断的短加急会一直排在长作业前面。`--wait-max-min` 的预测、叫云机的判断和 `--status` 用同一本账。
  - **四条路都带**：租约（`lease`）和作业（`submit`）各有 `urgent` 字段装理由，经委托线交给共用守护进程、经转交信箱交给开发机（[cloud-units.md](cloud-units.md)）时一并带上；叫云机的判断按全部待跑的活算，加急的在内，声明加急也不改变能用哪几家云机。
  - **新旧混跑**：不认识这个字段的守护进程直接忽略，按普通作业排，所以委托协议号不变（`kSchedDelegateOptional`）；`priority` 收到不认识的名字也按 `normal` 排，不再让请求失败。转交信箱的开发机遇到不认识的字段会整个拒收，所以它的心跳写明认得哪些可选字段（`takes`），没写就不带，作业按普通级排。
  - **看得见**：`--status` 的排队和在跑行写 `urgent: <理由>`，另有一行在哪几台机器上欠了多少分钟、哪台已轮到别人先；入队时写进 `daemon.log`，客户端自己也打一行。
- **开发小作业**（代数 72，BUG-6784，2026-12-25 用户拍板；`fushi/tool/sched/sched_quick.dart`）：排在合并门前（完整次序见上一条）。全自动按估算判，没有开关，不抢占在跑的。
  - **什么算小**：非合并门的 test / analyze（含 `dart test` 租约），提交时估算总量不超过 5 分钟。测试按权重合计再乘速度：能跑它的机器里最快那台，最近 9 批「测试实际用时 ÷ 权重」的中位数（`SchedPaces`；记在 `tasks.jsonl` 的 `testedMs` / `weightMs`，本机各守护进程的流水都读，重启和新起的私有守护进程也有数；没量到过按 1）。权重只有比例是准的，直接当毫秒比会在改权重常数时连带改掉「小」的范围（BUG-6969）。analyze 按同一批目录最近几次的中位耗时。运行中追加的活让总量超过 5 分钟就不再算小。
  - **不能靠拆碎多占**：同一检出 10 分钟内提交的小作业合计不超过 5 分钟，超出的按普通作业排；作业结束后改按实际用时计，取消的不占额度。
  - **不会饿死合并门**：有合并门在等某个节点时，小作业越过它开跑的批次要计账，最近 10 分钟里最多占槽位时间的十分之一，本机和远端分开算；用完就排到合并门后面、其他开发作业前面。
  - **内存预留跟着次序走，并扩到远端**（`_Round.waitsFor`）：双槽机器的内存只放得下一个 analyze 或两批测试，以前那边不预留，测试一批接一批，analyze 等过 10 分钟以上。现在一批都没在跑的作业会占住它最早能开跑的那一台，排在它后面的不再往那台派。开发小作业（额度内）和合并门立即占，其他作业等满 5 分钟才占。为它空着的那段时间不计入份额，最长就是那台上正在跑的那一批。
  - **为别处的槽等着，只在那个槽真会轮到自己时**（`_Round.firstOn`）：以前本机放得下的 analyze 会等更便宜的远端槽，而那个槽每次都被合并门接走，一直等不到。
  - **优先热槽**：额度没用完时，如果在跑的槽空出来后能比准备一个冷槽更早跑完，就等那个槽。
  - **参数怎么定的**：把 2026-12-24 22:39～12-25 15:21 的 `tasks.jsonl` 用真实的 `schedPlace` 按模拟时间回放（1165 个作业），比较单个 3 / 5 / 8 分钟、5 / 10 / 20 分钟窗口、10%～40% 份额。选定值下，几分钟内的开发作业总时长 p50 98 → 82 秒、p90 592 → 278 秒；开发 analyze p90 455 → 311 秒；合并门作业平均 190 → 195 秒、p90 514 → 549 秒，其中超过 5 分钟的平均 587 → 596 秒、p90 841 → 876 秒；其他开发作业平均 732 → 826 秒。回放只适合比较两种设置，不是预测。
- **只协助托管分片**。同时跑几轮、每轮几片按能用的云端机器数定：Claude 够用时只数 Claude，不够时加上 Codex，掉线时只数 Codex（见 [cloud-units.md](cloud-units.md#两家都配时claude-优先掉线或不够才叫-codex)）。在本机 workers 配置中与 `workers` 同级写 `"autoAssist": {"enabled": true}`，不要同时配置 `autoGate`。旧守护进程不认识新键，会保持关闭。配了 Claude 云端机器时两个键都不写也算打开，活派给云端、不必等本机空闲（见 [cloud-units.md](cloud-units.md#替-github-跑分片)）。共用调度器沿用本机门的仓库、作者和分支限制。两次连续轮询（默认相隔 120 秒）看到同一头提交的同一全量分片排队，或计划成功且主机库持续排队、分片尚未创建，且调度器空闲，才启动 `local_gate.dart --pr=<编号> --assist-hosted`。草稿也协助（发出去的只是分片结果，草稿照样不能合并）；fork 和不在允许名单里的作者照旧不碰。每次轮询最多新起一轮，同时最多 `maxRunning` 轮（默认跟着云端台数走，8 台是 3 轮、16 台 4 轮），含集成 PR；云端还有活在等就不起。一轮因为没有分片在排队而正常结束的，同一头提交还可以再起，最多 4 次。同代调度器在批次之间优先分配前台任务，协助按约一分钟的预计批次预算取件。跨代委托仍用普通优先级。协助同时领几片也跟着台数走（`schedAssistUnits`，8 台 3 片、16 台 5 片）：一片里云端跑不了、只能在本机跑的几个文件没跑完时，云端先跑下一片；领每一片之前都重新核对云端队列，暂时没有在排队的就等着，直到手上的都跑完。正式合并门仍可同时跑两片。同仓 PR 的正式门每分钟回读 PR 头和分片结果。确认头提交变化后停止在跑的旧分片，旧门不通过，查询失败或无效 SHA 不触发停止。头提交未变时，只有片号、片数、分区摘要匹配且已有成功状态才提前释放该片，最终仍独立核验覆盖情况。若主机库仍在排队，须从同一次运行的计划日志确认全量时间表，只提前领最后一片。出现测试矩阵后按实际排队分片领。每次领片重查实际排队与提交状态，协助副本出现确定的测试失败即停止该片剩余批次，保留失败，协助期间每分钟核对同一运行与提交的测试步骤，确认该片测试已运行就释放本地副本。旧版执行器仍会跑完。只给通过的完整分片记结果，不签发整门、不取消云端。云端可能在认领后开始同一片。轮询看到完整矩阵每片都已启动或结束时，会停止自己启动的协助，列表不全时不据此停止。结束记录独立放在 `fushi-local-gate/assist-claims`。删掉该键或将其 `enabled` 设为 `false` 即停止自动协助。协助不用 Claude 云端机器（它的结果不能变成提交状态）；日常开发的活可以自动派过去，见 [cloud-units.md](cloud-units.md)。
- **自动认领本机门**（代数 45，2026-12-14，`sched_auto_gate.dart`；规则与安全边界见 [rules-detail.md](rules-detail.md#合并走集成-pr)）：共用守护进程（`drivesRemotes`；私有的没有这个对象）在自己的 tick 里每 `pollSeconds`（默认 120 秒）用 `gh pr list` 列目标为 `develop` 的开着的 PR，纯函数 `autoGatePlan` 决定起哪些、结束哪些，起的是配置里 `checkout` 的 `fushi/tool/local_gate.dart --pr=<N>`（一个普通子进程，输出进 `<state>/sched/auto-gate/pr-<N>-<sha>.log`）。守护进程不提交调度器作业：门自己的 `dist_test` 照常作为客户端进来排队，`integ/*` 的是 `gate` 级；其余 PR 由 `FUSHI_LOCAL_GATE_PRIORITY=normal` 降成 `normal`（`sched_model.dart` `localGatePriority`，只能降），并且只在 `_idleCapacity()`（没有任何作业在等槽、本机或某个健康远端有空槽）为真、且没有别的自动轮在跑时才起，所以它在公平序里和开发会话的作业同级、不插队。子进程的环境取守护进程**启动时**的环境（`SchedDaemon.launchEnv`，不含守护进程给自己加的 `FUSHI_HEAVY_DIR`），再去掉 `FUSHI_SCHED_SCOPE`：这两个任一在都会把门的 `dist_test` 强制到共用守护进程，调度器未发布的 PR 会把它退休掉（代数 47）。去重看三处：门的锁、门的记录目录里由本 checkout 门代码判出的整门记录（`--only` 的、别的门代码的不算结论；`test_flow/local_gate_conclusion.dart`，守护进程只 import 这个叶子，不碰门的判定代码）、认领账本 `<git common dir>/fushi-local-gate/auto-claims/<sha>.json`（跨守护进程重启保留 14 天）。新推送 / PR 关闭 / 开关关掉 / 守护进程停止时，自己起的轮按进程树结束（`killProcessTree`），下一个守护进程会重新认领（无结论的头最多起两次）；守护进程退休时不再起新的，已起的跑完（期间新推送 / PR 关闭 / 开关关掉仍会结束它，继任者见锁被占不碰），跑完才退出（代数 47）。子进程输出按行写进有上限的日志（`test_flow/bounded_log.dart` `BoundedLogLines`）。`"autoGate"` 在配置文件 mtime 变化的下一个 tick 就读，不等远端任务跑完（节点重建要等）。`--status` 多出 `auto-gate: on|off …` 一行及其下的 `auto-gate running` / `auto-gate waiting for an idle slot`。
- **公平**：反复挑「在跑的非投机批次最少 → 剩余权重最少 → 最早提交」的作业，给它最好的可行槽；此刻没有节点能接的作业跳过，不挡别人。同目录同命令（运行键）再提交一次时，新提交接管排队中旧请求的位置，旧的以 80 离开（只对还没开跑的）。
- **派发顺序**（代数 46，2026-12-14 拍板 pr5182b）：所有「在几个槽之间挑一个」的地方（最佳槽、hold-back、投机副本放哪）只用一个成本：**等槽时间 + 估计运行时间 × 该节点的价格**。价格只在 `sched_model.dart` 定义一次（`SchedNode.timePrice`）：普通远端 1，备用远端 1.5（`kSchedStandbyTimePrice`；在 `workers.local.json` 给它写 `"standby": true`），本机 2（`kSchedLocalTimePrice`），**本机没人用时是 1**（代数 91，见下一条）。估计运行时间 = 批次权重 × 节点速度，远端冷槽加 20 秒准备。含义：远端优先、本机留给只有它能做的事，但这是兑换率而不是排名——能去别处的批次，只有本机做完它比最好的远端槽快 2 倍以上才留在本机（备用远端同理按 1.5）；平手取便宜的节点，再按名字。每派一批都重新看平台、健康、内存和空槽，同一轮已派的也占槽。只能在本机运行的任务照旧。起因：代数 45 及以前只比完成时间、平手才把本机排后，通常最快的本机拿走大部分单单元作业；#5182 改成「普通远端 → 备用远端 → 本机」严格分档、不看速度，结果 3 秒的定向 analyze 也去冷远端等 20 秒、单单元编译检查去慢 3 倍的节点而本机空着（#5182 审查）。两个价格是策略参数，要调只改那两个常量并在这里记日期与依据。节点速度取该节点 test 批次的实测（`suite_timings` 权重，口径稳定）；analyze / build 的「实际 ÷ 权重」因为各次范围差别大（权重是同类的中位数）不拿来比机器。
- **没人用的本机照常分担**（代数 92，BUG-6949）：本机贵、有云端机器时让出测试，都是为了坐在前面的人。为会话开的一次性机器（`test_flow/session_machine.dart` `isSessionMachine`，与清盘用同一个判据）前面没有人，`SchedNode.attended` 为假：价格 1，有云端机器在线或在路上也照样拿活。槽数和内存预算不变；Linux 上量不到本机批次的内存峰值，这种机器按云端机器（同一种规格）量到的记账，不超过本机预算。自己的电脑规则不变；`--assist-hosted` 的作业在哪都不拿本机顶。
- **hold-back**：单单元作业（analyze / 编译检查 / 单套件测试）若某台此刻忙的机器按**本调度器自己在跑任务**的估计会更早空出、**更早做完**，而且算上等待的成本不高于现在这个空槽，就先不开跑。两个条件都要：只为「结果来得更早」放弃一个现成的空槽，不为把活挪到更便宜的节点而让空槽闲着等；更早但要用更贵的节点（本机）时，还得值本机的价格。只认这一种估计：别人占着的槽（本机 foreign、远端 busy）、不健康 / cannotPrepare / avoid 的节点都没有可预期的空出时刻，从不作为让路理由（守卫：`sched_policy_test.dart`「only this scheduler's own task estimates are waited for」「a free slot is given up for a busy node only when…」、`sched_daemon_test.dart`「a remote slot that keeps answering busy never holds a one-suite job back」）。
- **批大小**（test / itest）：`distChunkBudgetMs` 引导式自调度——该节点能跑的剩余权重 × 它的速度占比 ÷ 2，夹在 20 秒～4 分钟墙钟（未测速的节点先领 1 分钟探测批；coverage 一次领满）；切法同旧队列：钉选的先、重的先、至少一个。批与批之间天然可以换作业，不需要让位。
- **Windows 文件占用查询**（代数 49）：仅 Restart Manager 套件要求 `windows-rm`。本机 Windows 默认执行。远端必须先在 worker 的实际登录会话验证 `windows_restart_manager_test.dart` 全部通过，再由所有者把 `windows-rm` 加到该节点的 `capabilities`。没有可用节点时报告无法派发，不能跳过或提权。进程快照和注册表测试仍可分给普通 Windows 节点。
- **忙的机器算慢**（BUG-7136）：本机的实时速度除了看在跑的测试，还看处理器被要了几倍：自己的活订的加别人占着的，超过核数就按倍数放慢，cargo、cmake、analyze 和调度器以外的程序都算。远端 SSH 节点每次探测报每核负载（`load_milli`，取 1 分钟平均负载），3 分钟内有效，超过 1 同样按倍数放慢；Claude / Codex 云机和 shim 节点不报。
- **节点速度只从可比的批次量**（代数 71，BUG-6502）：速度 = 墙钟 ÷ 权重，两边都得是量出来的才比得了。只有 app 的测试批算数（`suite_timings.json` 里有实测，允许最多四分之一权重是估的）：跑绿、整文件（没有 `--name` / 标签筛选，`--exclude-tags` 除外）、没指定 `-j`、不收覆盖率。各包没有实测，权重取 app 实测的平均值（与 app 同一个尺度，此前拿文件字节数当毫秒），标成 `guessed`，只用来排活、不量速度。app 的批次估计超过四分之一时只作单向证据（BUG-6921，第 87 代）：每个估计至少按 22 秒算（`schedSpeedMostWeightMs`，实测 99% 的套件都不到），跑得比这还久说明机器慢，跑得快不说明什么。编译和装载不算进速度（BUG-6921）：权重只量测试本身，而编译在哪台机器上都得做。一批在第一条测试开始之前花的时间单独记成 `SchedNode.loadMs`（最近 9 批的中位数；本机由客户端只报测试耗时 `schedBatchTested`，其余算装载；远端从事件流里读，与 `overheadMs` 分开），速度只取其后的部分；在跑的批次看不出跑到哪一步，就把应有的装载时间（没量过按 1 分钟 `kSchedLoadUsualMs`）加进分母。排队预测和叫机估算都把它当成每批的固定开销，新机器没量过时按在场最慢的那台算。**本机闲满 1 分钟就忘掉自己量到的速度和装载**（`kSchedRested`）：多半是过载已经过去，旧数会让空闲的本机为两分钟的活去叫云端机器；要是还慢，下一批跑着就看得出来。集成测试按 kind 另记一份，analyze / 构建 / 原生不记。判断只在 `sched_work.dart` `schedSpeedWeightMs`，记完成的批次与看在跑的批次（`_liveSpeed`）共用。
- **短批次**（代数 48；本机自代数 71 起同样适用）：普通测试的模型权重不足 20 秒时，进程启动开销可能占绝大部分，完成后不把这批的墙钟与权重之比记入节点速度；还在跑时按 20 秒算它的权重，跑得远超 20 秒才算节点变慢。量到的速度没有新批次印证时，每 30 分钟向同类机器的速度（没有同类时是 1.0）退回一半：被量慢的机器只分得到小批，小批又不够格重新量，否则会一直慢下去。超时与故障判定不受影响。单槽远端上，候选测试全都受平台或能力限制、其他节点即使空闲也接不了时，剩余权重不超过 60 秒且预计执行不超过 4 分钟就合为一批。试运行仍只派一项，内存上限与拒批后缩批仍优先。
- **每个套件的固定成本是 4 秒**（代数 92，BUG-6949，`dist_plan.dart` `kDistSuiteOverheadMs`）：权重 = CI 实测耗时 + 它。按 2026-12-30～31 云端 216 个批次拟合；此前的 1.5 秒（在 M4 Mac 上量的）让几十上百个小套件的批次实际耗时是计划的约 2 倍，整轮最后都在等这一批。改它之前重做同样的拟合：各种大小的批次「耗时 ÷ 权重」应该一样（守卫在 `dist_plan_test.dart`）。
- **闲着的云端机器按近期用量留**（代数 92，BUG-6949，`sched_keep.dart`）：机器自己空 20 分钟就走。调度器从 `tasks.jsonl` 看最近 24 小时里「同时有 k 台在用」中断过多久又恢复，第 k 台就留到最长那次的 1.25 倍；超过 60 分钟的空档算收工，不计入，也没有哪台留得更久。留的办法是每次探测照样说「还要用你」；这期间守护进程不因空闲退出。各台留多久一遍扫描算出并缓存，流水有增减才重算（`SchedCloudUses`）。
- **批次下限随节点的固定开销走**（代数 65，BUG-6447）：每个远端节点一批测试的固定开销 = 墙钟 − 测试进程自己报的时长，取最近 9 批的中位数（云端机器合用一份，记在 `tasks.jsonl` 的 `overheadMs`，重启后读回）。代数 120 起测试批再加上那一次编译（`loadMs`，约 48 秒；`schedBatchStartMs`）：不算它时，小批测试会摊到每台空机器上，各编译一遍 app 只跑几个文件。下限让开销最多占一批的 1/4，不低于 20 秒、不超过 2 分钟（云端实测约 27 秒，下限约 107 秒；ssh 机仍是 20 秒），也不超过全部待跑的活按各槽空出时间和速度摊开后跑完的时刻，免得最后一大批拖在慢机器上。这里的槽只数真的用得上的（`_slotsFrom`）：节点内存放不下第二批时，第二个槽不算；同一个工作树在本机一次只跑一个，它的几个作业合起来只算一个本机槽，且从它正在跑的那个结束算起；调度器之外占着的槽不算（BUG-6502）。只有 `sched_policy.dart` `schedBatchFloor` 一处；内存定的个数在它之后裁，仍然优先。2027-01-02 起（BUG-7123）测试进程的时长取它自己报的各次 `done` 之和（`sched_stats.dart` `SchedRunnerClock`），后面跟着别的行也照认：Linux 节点的最后一行是 `fushiReads`，以前只看最后一行，云端机器从来没记到过，一直按 20 秒的下限切批。
- **退回后跑绿的批次**（代数 65，BUG-6446）：节点忙 / 内存不够退回的一批仍以首跑的名义改派，跑绿后 `batches.jsonl` 补一行 `settled`，合并门不再当它欠跑；红的、没回来的不补。
- **冷槽的准备时间按实测**（代数 67，BUG-6450）：每次准备的用时记进 `tasks.jsonl`（`prepareMs`，此前什么都没有的机器带 `fresh`），最近 9 次取中位数（同一家的云端机器合用一份）；正在准备的那台已经花得比它久，就按已花的算。没量到过按 20 秒，全新的云端机器按 15 分钟（`kSchedCloudPrepareMs`）。没准备好的槽，如果正在跑这个作业的机器会在它准备好之前把剩下的全做完，就不放过去。准备时间不计入节点速度。
- **准备好了才真的拿活**（代数 77，BUG-6865）：远端槽在准备期间手里的文件只是预订，一个都没开跑，对所有远端节点一视同仁。
  - 预计准备超过 60 秒的槽只预订 1 个最轻的文件（`kSchedBookMostMs`），其余留在队列里。
  - 别的槽没有排队的活可干时，直接拿走预订的文件，条件是能早 30 秒以上做完、按节点价格算也不更贵（`_Round.placeReclaimed`）。同一个文件不会跑两遍，所以测试也适用；作业结束不等预订被拿光的那台。
  - **准备到一半不停**（代数 92，BUG-6949）：预订被拿光、作业取消或客户端走掉时，正在准备的槽只丢掉文件，继续准备完，给下一个用（`_stopTask`；`tasks.jsonl` 的 `outcome` 是 `reclaimed` / `cancelled`，带 `prepareMs`）。备好的依赖、原生库和快照是机器的，不是作业的；停掉就全部作废，下一个作业从头再来。备完之前这个槽算占用，别的作业按「它备完就是这个提交」估算。例外是游客仓库的快照、试跑的节点、配置里要撤的节点、要退出的守护进程，这些照旧立刻停。
  - 准备好的那一刻才按剩下的活切这一批（`schedUnitsWhenReady`），预订里没轮到的退回队列。
  - 准备上限是预计时间的两倍，至少 20 分钟（`schedPrepareLimit`）。超了就停掉、退回文件，这个槽歇 10 分钟，连续再超歇得更久、下次的上限也更长；`sched.dart status` 显示 `never got ready #1`。
  - 云端和本机之间「留给云端」的规则不变：云端机器在线时本机不拿它能跑的。
- **内存预留**：一个作业从**第一次**因本机内存被挡起算（之后等待原因变成「槽满」也不重置，直到它有一批开跑，`schedBlockedSince`）超过 5 分钟，就预留它的本机记账，之后别的作业只能在「预算 − 预留」里拿本机容量。记账超过整机预算的作业在本机跑不了，不预留、不挡别人。等待原因由策略自己的判断给出（`schedWaits`），守护进程不另写一份。（代数 10；此前原因一变成「槽满」就清零，小作业持续进来时大作业永远攒不够 5 分钟。）
- **投机副本**：**只给结论由快照决定的作业（analyze、编译检查，`schedKindSpeculates`）**。作业已无待派单元、某个在跑任务预计还要 ≥90 秒、别处能早 ≥60 秒做完的可行槽（收益不够的槽不是候选，不会因为它更便宜而压掉有收益的）里、成本最低的（同「派发顺序」的成本）、且没有别的作业要用那个槽时，放一份副本；先出结论的算数，另一份停掉；没出结论的一份（本机跑不起来，`localDone.infra`；远端基础设施失败）不停另一份。客户端对每个开跑过的远端批次都会收到结局：有结论是 `remoteDone`，没结论（基础设施失败、槽忙、被停）是 `remoteLost`（代数 11；此前只有一行 note，单次作业的远端副本失败、本机又起不来时永远等那份副本）。每个任务最多一份，不复制副本。测试作业从不投机（代数 10）：同一套件两次运行可能一红一绿或一挂，副本先绿会把原件的红 / 挂盖掉，还会写进 heavy 的绿缓存；跑超时的测试批次按基础设施失败重派。
- **ETA 与 waitMax**：排队中的作业每轮用 `schedEta`（把 `schedPlace` 在模拟时间里往前推，在跑任务按估计结束，在路上的云端机器到点（`SchedNode.arrivingMs`）就能接活，不来新活，故意偏乐观）算还要等多久，变了才推一行 `heavy: queued: N ahead, about M min (原因)`。带 `waitMax` 时：已等满就 `not admitted after N s`，已等 + ETA 超过上限就立即 `gives up now: predicted to wait about N more min`，两者都退 75。只管到第一批**拿到槽**：拿到的是云端还在准备的槽也算，之后准备多久不受这个上限管。谁要放弃只由 `schedGivingUp` 判（先来的先看，走了的不再挡后面的），**叫机器用同一份判断**（BUG-6921）：对 k = 1 到还能叫的台数，算「k 台都在路上时谁留得下」，留下来的活值得第 k 台就叫；或者第 k 台对全部等着的活值得、又多留住了人、留下来的活至少值得一台，也叫（`_worthLasting`）。只看「再来一台」不行：一台在上限内通常只多留住一个作业，单独都不值得，等着的越多越叫不来。叫了之后预测里就有这些机器，留得下的不会被打发走，留不下的照样立刻退出。预测要放弃而这一轮还没估过叫机时，先估一次再定。有上限的测试作业，没有云端机器能马上接时，第一批不为在路上的机器让出本机空槽（`_hurried`），否则守着空槽等到放弃；有云端机器空着就归它，第一批派出去之后其余的照旧留给云端。

## 5. 入口行为

- **heavy 排队前的检查**：先 `fushi/tool/flutter_sdk_store.dart ensure` 本 checkout 的 Flutter SDK 条目（安装版 SDK + 本 checkout 的补丁集，内容寻址；已是当前条目时只读几份文件），裸 `flutter` / `dart` 再按 `FUSHI_FLUTTER` → 本 checkout 记录的 SDK 条目 → `FLUTTER_ROOT` → 跑 heavy 的 SDK → `PATH` 解析，版本与 `fushi/.fvmrc` 不符退 2（2026-10-25：PATH 上的旧 SDK 曾编 155 秒后整批装载失败、还污染 hooks_runner）；可执行文件找不到退 127 并写明从哪个目录找的（2026-11-20：74 次失败的 gradle 有 23 次是 `gradlew` 找不到；`./gradlew.bat` 在 cmd 下起不来）；测试入口按包的 pubspec 定（`test_entry.dart`，2026-11-29）：纯 Dart 包里的 `flutter test` 改成同参数 `dart test`，带 flutter 专有参数或在 Flutter 包里敲 `dart test` 退 64。没给 `--concurrency` / `-j` 的 `flutter test` 补 `--concurrency=4`（只管本机，不外传；显式 `-j N` 会给每台 worker 封顶）。
- **磁盘空间**（BUG-6948，`fushi/tool/disk_room.dart`；规则见 [7c](#7c-磁盘清理)）：写任何东西（包括 SDK 条目）之前看一眼剩余可用字节，提交给调度器之前再判一次够不够。低于 10 GB 先清理再继续；清完仍低于 3 GB（构建和原生编译 6 GB）就不开始，退 75，末段以 `heavy: NOT STARTED - the disk is full` 开头，列出谁占了多少、哪些可以删，以及确认不需要这么多时怎么放行（`FUSHI_DISK_FLOOR_GB` / `FUSHI_DISK_BUILD_FLOOR_GB`、`FUSHI_DISK_ROOM=off`）。只看这条命令要写的盘：它的检出、临时目录、调度器状态目录。这个 75 与「等不完」同义：命令没跑，腾出空间后重跑。已经在跑的不受影响。
- **本机前置步骤**（真在本机跑之前、排队之前）：`fushi/` 下会编译 app 的命令先用命令自己的 SDK 跑 `gen_i18n.dart`（有戳记，没变化只算哈希）；需要宿主原生库的命令先让 prebuilt 对上源码（`host_native_libs.dart`；对不上又备不出退 69），拿到 worktree 锁后再核一次；app 的 analyze 先跑 `gen_shader_bundles.dart`（pubspec 列了、analyze 不跑 hook）；app 的 release 签名构建在没有 `android/key.properties` 时用本机复用的**检查 key**（首次 keytool 生成在 `~/.fushi/android-check-key/`，拷成 `fushi/android/fushi-check.jks`，key.properties 首行带标记；**不要手工造一次性 key**，2026-11-21 用户；没标记的 key.properties 是真 key，不碰；检查 key 签的包只证明能编过、能打包）；`fushi/android/` 下的 app gradle 先 `flutter build apk --config-only` 重写插件注册与 `local.properties`（pub get / flutter test 留下的 debug 注册表会让 release 编译在 `GeneratedPluginRegistrant.java` 上失败）。
- **可外包判定**（`heavy_offload.dart`，纯函数）：`fushi/` 下 app 的 `flutter test`、`packages/<名>/` 下的 `flutter test` / `dart test`（`--coverage` 含在内，lcov 合并写回本机）、`fushi/` 或 `packages/<名>/` 下的 `flutter analyze` / `dart analyze`（见下条）、带 `--check-only` 的编译检查。其余（不带 `--check-only` 的构建、集成测试启动、`--update-goldens`、分片 / file reporter、shim 传不过去的参数）只在本机；test / analyze / 编译检查留在本机时 heavy 在 stderr 打一行 `heavy: no other machine can run this one (<原因>); it runs here`。
- **analyze 作业 = 敲的那个分析器 + 敲的那个目录 + 仓库相对路径（2026-12-01）**：起因是本机每条 analyze 约 16 GB、排队预测 3～5 小时，而 `dart analyze`、从 `fushi/` 带 `../packages/<名>/...` 的路径、在 `packages/<名>/` 下跑的 analyze 全都落回本机。现在 `dist_plan.dart` `parseDistAnalyze` 是唯一判定（heavy 与 `dist_test.dart --analyze` 共用）：运行目录须是 dist 包目录（`isDistPackageDir`：`fushi` 或 `packages/<名>`），每个路径按运行目录解析成仓库相对路径、逐段校验（`kDistAnalyzeRepoPathPattern`：落在 `fushi/` 或 `packages/<名>/` 内，段只含字母数字 `_.-` 且不以 `.` / `-` 开头——没有 `..`、绝对路径、隐藏目录、空格和 shell 字符），且本机存在；选项只认 `--[no-]fatal-infos|warnings`，`--no-pub` 对 flutter 丢掉（远端固定带）、对 dart 拒绝（`dart analyze` 没有这个选项）。远端在同一个包目录里跑**敲的那个分析器**（`flutter analyze --no-pub` 或 SDK 自带的 `dart analyze`），路径换回相对该目录的写法（`distAnalyzeRelative`，`../packages/...` 原样），一次分析器运行覆盖全部路径——所以输出、info 是否算红、退出码都和本机跑同一条命令一致（`flutter analyze` 默认 info 也致命、退 1；`dart analyze` 默认 info 不致命、按严重度退 3/2/1，要 info 也算红就写 `--fatal-infos` 或用 `flutter analyze`）。**不按包挑分析器**：两者是同一 SDK 的同一个 analysis server，诊断相同，只差默认致命级别与退出码；按包改用另一个会让同一条命令在本机与远端的退出码不同。跨包路径不拆分：工作区里每个包本来就是独立的分析上下文，一次运行与按包分几次结果相同，还少起几个 analysis server。线上格式：`SchedAnalyzeWork` 带 `tool` / `dir` 与仓库相对 `paths`；`worker_analyze.sh` 从 stdin 先读 `<flutter|dart> <fushi|packages/<名>>` 一行、再逐行读路径，按同一模式复核、确认存在后才跑；碰到 `fushi/` 时先生成 shader bundles。shim 的 `analyze` 动词与选项白名单没变（stdin 原样交给快照里的 `worker_analyze.sh`），**worker 不用重跑 `worker_setup`**，脚本随快照下发。调度器代数 12 起是这个格式；代数 11 客户端的旧格式（无 `tool` / `dir`、路径相对 `fushi/`）曾由兼容层照旧下发，代数 32 起改由客户端代数下限在 hello 拒绝（[BUG-5737](../bugs/BUG-5737-sched-legacy-analyze-compat.md)）。仍在本机：运行目录不是包目录（仓库根、`fushi/android` 等）、路径落在包外（如仓库根 `tool/`）或不存在、其它选项（`--format=machine`、`--watch`、`--write` 等）。
可外包且有 worker 配置时提交为调度器作业：test 拆成 suite 批次由调度器放到任意节点（**本机也是节点**，`runSchedTestJob`），输出与末行同 dist_test；analyze / 编译检查是单任务（`runSchedSingleJob`），放到别处时末行 `DIST ANALYZE: ran on <节点> in Ns -> exit N` / `DIST BUILD: ...`，放到本机就按下一条照常跑。**编译检查远端红了，只在本机允许参与（不是 `--no-local`、在 `--workers` 里）且本机平台能编这个目标时在本机再编一次，本机结果算数；否则远端的红就是结论**（`sched_dist_job.dart` `schedLocalRecheckBar`；2026-11-30 前一律本机重建，macOS 构建在 Windows 上放不下、退 75「NOT RUN」，真红被吞，还绕过了 `--no-local`）；远端绿直接采信。外包测试的判绿：首轮结果定结论，红的 suite 再到别的机器跑一次只用于报告分型。按名字 / tag 过滤时单批零执行不算红，只要求整次至少执行 1 条。
- **本机授权路径**：不可外包、带着测试会读的本机变量、没有 worker 配置（`FUSHI_DIST_CONFIG` 指向不存在的文件会打一行说明）时，heavy 向调度器要一个本机租约（`lease`），拿到授权后在自己进程里跑命令。排队期间调用方没了就关连接离队（78）。
- **Job Object**（Windows，`heavy_job.dart`）：heavy 一开始就把自己放进 Job：整棵树**低于正常优先级**、heavy 退出时残留的 `flutter_tester` / gradle daemon 全部被杀——**这个 Job 没有内存上限**（`joinHeavyJob()` 不收上限参数）。内存上限只在**命令自己的嵌套 Job** 上（`HeavyStepJob`，经 `StepProcesses(capMb:)`）：heavy 跑的命令、`pre_push_check` 的每一步、`flutter_test_failures` 的每一批、调度作业的每个本机批次各自一个；记录结论 / 峰值 / 历史行的工具进程永远不在自己命令的上限里。包一层 `pre_push_check` / `flutter_test_failures` 时 heavy 不给它们封顶（它们自己给每步封顶，`HeavyNeed.capsItsOwnCommands`）。2026-12-06（BUG-5877）：#4894 把上限放到 48 GB 后本机 analyze 仍以 127（= 0xC0000409）收场，崩的是 **heavy.dart 自己**（崩溃报告的 pid 对得上调度器日志里那次运行的 heavy 会话），不是分析器：分析服务器把共用的 Job 顶满，heavy 的 VM 起新 worker 线程提交不到栈、`Could not start thread DartWorker: 22` 中止，没有结论、峰值、历史行，kill-on-close 又把分析一起带走；Claude 会话 Job 记到的单进程峰值 48347 MB 正是一个进程顶到 48640 MB 上限。**本机命令的上限 = 本机整个预算**（`heavy_budget.dart` `heavyLocalCeilingMb` / `heavy_job.dart` `heavyLocalJobCapMb`，与「超过预算本机放不下」是同一条线；读不到内存才用类型上限，`--cap-mb` 显式覆盖）；类型上限（test 12 GB、analyze / build 16 GB）只是没测过时的记账先验和远端一批的封顶，不再是本机 Job 的上限。作业的本机批次、`pre_push_check` 每个步骤、`flutter_test_failures` 每一批的 Job 上限同为本机预算。2026-12-05（BUG-5862）：11-28 起本机 49 次 0xC0000409（dartvm `Could not start thread DartWorker: 22`，Job 拒绝提交内存）全部是峰值顶在 16 / 12 GB 类型上限上，同时整机提交余量 100 GB 以上；本仓 analyze 正常跑完的峰值 p95 14.6 GB、最高 28.7 GB，按「先撞一次再放到预算」每个新 scope 都要先崩一次。末行报峰值，撞上限明说 `MEMORY CAP HIT`——那种红先当资源问题收窄范围再判。
- **运行守护**（`HeavyRunGuard`）：调用方没了（Windows 上 heavy 的控制台进程列表读到 0，连续两次才算；启动时就没有控制台的 CI / 服务不判）→ 杀树退 78；持槽时整棵树 30 分钟累计不到 1 秒 CPU → 判挂死退 76。起因（2026-11-20）：TaskStop 杀不到经 Git Bash `dart` 脚本起的 heavy，孤儿 heavy 轮到后把命令起进已死的控制台，`0xC0000142` 成串崩。
- **加载停滞**（`suite_load_stall.dart`，2026-11-29）：test 运行有 suite 在加载、6 分钟既没有 reporter 事件、Job 也没用 CPU（一分钟内不到 1 秒）→ 结束、打 `suite load stalled: ... while loading <套件>`、重试一次，再卡就红。heavy 经旁路 `--file-reporter json:<状态目录>/load-watch/…` 读事件、整条重跑；`pre_push_check` / `flutter_test_failures` 只重跑没跑完的套件。只看事件不够：内存耗尽时冷编译 13 分钟没事件但一直吃 CPU。
- **analyze junction**（Windows，2026-11-20）：本机跑的 `flutter analyze` / `dart analyze`（不能外包或被调度到本机时）经 `<状态目录>/analyze-<槽号>`（轻槽 100 / 101 的固定 junction，`mklink /J` 指向当前 checkout）在同一相对位置跑，analysis server 按绝对路径的磁盘缓存因此跨 worktree 保持热（实测墙钟约省 20%、CPU 约省 24%）；输出里的 junction 路径写回真实路径；路径上若是真目录就不碰、退回真实路径。`FUSHI_HEAVY_ANALYZE_VIA=off` 关闭。 **按原样跑的 analyze（插件在分析服务器里），junction 名带插件内容键**（BUG-5777；分两步的那种不经分析服务器编插件，名字里没有键）：`analyze-<槽号>-<插件键>`，键是 checkout 在 `fushi/`、`packages/<名>/` 的 `analysis_options.yaml` 里 `plugins:` 声明的插件目录的文件内容哈希（`heavyAnalyzePluginKey`）——插件相同的 worktree 共用路径与插件构建、分析缓存照样热，插件一变就换路径，analysis server 不会复用别的提交编出的插件。
- **退出码表**（heavy；dist_test 用其中的 0 / 1 / 64 / 71 / 72 / 75 / 78 / 124 / 130）。**唯一定义在 `fushi/tool/test_flow/heavy_exit_codes.dart` `kHeavyExitCodes`**，下表由它渲染（`renderHeavyExitCodeTable`），守卫 `fushi/test/tools/heavy_exit_codes_test.dart` 比对两者、并禁止 heavy / dist_test / flutter_test_failures 直接写数字退出码。2026-11-30 前单作业没有节点能跑、作业事件流没结束就断开都退 75，子代理当成「等不完」重排：

  | 码 | 含义 | 末行 / 输出 |
  |---|---|---|
  | 0 | 成功（含 `CACHED PASS`） | 本机：`heavy: <命令> -> exit 0, slot N, waited N s, ran N s, peak N MB of N MB cap`；作业：`DIST ... VERDICT/ANALYZE/BUILD` |
  | 1 | 作业判红（命令自己的其它非零退出码原样透传） | 同上 |
  | 2 | SDK 版本与 `.fvmrc` 不符 | SDK 检查的说明 |
  | 64 | 用法错误、测试入口不匹配、作业无法规划 | `usage: ...` / `heavy: ...` |
  | 69 | 原生库与源码不符且备不出 | `heavy: <原因>` |
  | 71 | 调度器连不上 / 起不来，或本次运行两次中途消失（含作业的事件流没结束就断开） | `heavy: scheduler unavailable: ...; not running <命令>` / `NOT RUN - scheduler: ...` |
  | 72 | 没跑：**结构上**没有节点能跑它，逐节点写明原因（没有该平台 / 能力的节点，或候选节点都被本次排除：`--workers` / `--no-local`、远端没有快照、Flutter 版本不同、需求超过节点内存上限（远端上限不超过「内存 − 余量」，即 worker 最多能准入的量），或都失败过）。test 作业：没跑的 suite 都是被交回的、其中有结构上跑不了的、跑了的都绿时退它，有红批次仍退 1。**不是等不完，重排也没用**，改节点或参数才行。能跑的节点只是一时不可用（不健康、槽被别人占、worker 报内存暂缺）累计满 10 分钟的不归这里，退 75 | `DIST ...: NOT RUN - no node can run it: ...` / `DIST TEST VERDICT: NOT RUN - no node can run N of M suite(s) ...` |
  | 73 | 命令退 0，但运行结束时工作树内容与开始时不同（或已无法取指纹）：**无结论，不算绿**，不进绿结果缓存；别人不改这棵树时重跑 | `heavy: the working tree changed while <命令> ran ...` |
  | 74 | 运行结束时起跑的 checkout（或其 `.git`）已不在：**判失败**，不管命令自己说了什么，不进缓存 | `heavy: the checkout <路径> is gone ...` |
  | 75 | `--wait-max-min` 到点或预测等不完（含 worktree 锁 / 原生库锁的等待），或分布式作业里能跑的节点都一时不可用（不健康、槽被别人占、worker 报内存暂缺）累计满 10 分钟（test 作业：没跑的 suite 全是这种、跑了的都绿）；没跑，可以稍后重排 | `gives up now: predicted to wait about N more min` / `not admitted after N s` / `DIST ...: NOT RUN - no node was available: ...` / `DIST TEST VERDICT: NOT RUN - no node was available for N of M suite(s) ...` |
  | 76 | 整棵树 30 分钟无 CPU（挂死） | `heavy: <命令>: nothing this run started used any CPU time for 30 min ...` |
  | 78 | 调用方已不在 | `heavy: the caller is gone (...)` / `whoever started this run is gone ...` |
  | 80 | 被同目录同命令的新提交接替 | `superseded by a newer run of the same command` |
  | 124 | `--max-minutes` 到点 | `heavy: <命令> still running after N min; killing it` / `VERDICT: FAILED - over the N min limit` |
  | 127 | 命令起不来 / 找不到 | `heavy: cannot start ...` |
  | 130 | 作业被 Ctrl-C | `heavy: interrupted; ending <命令>` |

### 定向 analyze 的记录

`heavy.dart` 的队列、历史和状态行会在多路径分析的首条路径后显示 `… [N paths]`。不认识的选项可能消耗下一项，改为标明还有多少个参数。旧日志只留命令前三项，例如 `dart analyze a.dart` 也可能带了另外 28 个文件。追查旧批次时用 `dist-batch-logs` 中的 `stdout.log` 核对原始 `Analyzing …`，同名文件还须对照 `memKey`（`dist_plan.dart` 的 `distAnalyzeScope`）。

点名文件的 analyze 曾被 analyzer 插件放大成分析整个工作区（[BUG-6161](../bugs/BUG-6161-analyzer-plugin-scope-whole-workspace.md)）：上游 `analysis_server_plugin` 收到配置后按上下文根重建范围，而点名文件时上下文根是整个 pub workspace（14,210 个 Dart 文件）。各挂载点的 `analysis_options.yaml` 用 `plugins: dependency_overrides:` 换成 `third_party/analysis_server_plugin` 的补丁副本后，插件只分析点名的文件。2026-12-14 本机 Windows 实测，三个只 import SDK 的工具脚本作三个文件参数：修复前 141 秒撞 6000 MiB 上限，修复后冷启动 39 秒 / 975 MiB、再跑 3 秒 / 279 MiB。应用里的文件仍按 import 闭包计费（`audiobook_play_bar.dart` 单文件 123 秒 / 10,435 MiB），不能根据文件个数估算峰值。

### analyze 分两步（2026-12-25）

heavy.dart、dist_test.dart、dist worker（`worker_analyze.sh`）、`pre_push_check.dart` 与 CI 的每一次 analyze 都经 `fushi/tool/analyze.dart`：先跑敲的那个分析器加 `--no-plugins`，它退出、内存还清之后，再在另一个进程里跑 `fushi_lints` 的规则（`packages/fushi_lints/tool/run_rules.dart`），最后按那个分析器的格式、顺序与退出码合成一份输出。

- **为什么**：插件在分析服务器进程里另有一份完整的分析，两份同时在内存里，峰值是两者之和；先后跑，峰值只剩较大的那一份。
- **实测**：同一台 Windows、同一棵树、都经 `heavy.dart` 在本机，一步（`--plugins`）→ 两步：整个 `fushi/` 13.8 → 7.8 GB、383 → 399 秒；`lib` 8.0 → 5.5 GB、298 → 277 秒；`test` 8.1 → 5.0 GB、244 → 211 秒（各一次，机器同时满载，用时只能看出「差不多」；`lib` 和整个那两次的两步含首次编译规则）。各份的记账按实测走，旧的峰值在 14 天窗口里，新的攒进来后自己降。云端还没重测。
- **没有结论就不是绿**：分析器没跑完、规则没跑到某个该跑的文件、规则崩了，都退非零且不打 `N issues found` / `No issues found!`（规则那一步退 70）。规则真的在跑由 `fushi_lints` 的门证明（`packages/fushi_lints/CLAUDE.md` 第 5 项）。
- **规则的可执行文件**按插件内容 + Dart SDK 版本在本机缓存一份（`%LOCALAPPDATA%/fushi/lints-host/<键>`，其他系统 `~/.cache/fushi/lints-host/<键>`，`FUSHI_LINTS_HOST_STORE` 可改），所有 checkout 共用；没有时和第一步同时编译，约 40 秒。
- **按原样跑的**：输出不是常规格式的（`--watch`、`--write=`、`--format=machine`）、显式写了 `--[no-]plugins` 的（要看旧跑法就写 `--plugins`）、IDE 里的、不经 heavy 直接敲的。worker 上没有 `tool/analyze.dart` 的旧提交也按原样跑。
- 守卫 `fushi/test/tools/analyze_two_step_test.dart`：workflow 里新写一条不经它的 analyze 会红。

### 全量 analyze 拆分（2026-12-02）

- **为什么**：一次整个 `fushi/` 的 `flutter analyze` 在一台机器上要 6～11 分钟；按顶层目录分成几份、在几台机器上同时跑，墙钟更短。分份是为了缩墙钟，不是压峰值（2026-12-02 集成方拍板，撤掉「每份 ≤13 GB」）：一份的内存由它的 import 闭包决定，含 `lib/main.dart` 的 `lib` 一份天然接近整次（整次实测 11～17 GB，都是 BUG-6470 修复之前的数）。所以每份按自己的内存键实测记账，没测过的用整次 analyze 的实测作先验（见上「记账」「远端节点」），可行性过滤把大份只派给上限够的节点，都放不下就本机跑并说明原因。
- **一份只是一个分析根**（BUG-5787）：analysis server 里 `flutter analyze <路径…>` 的每条路径都是一个独立的 context root——各有分析驱动（各自把 import 到的库重新解析一遍）、各生成并 AOT 编译一份 `fushi_lints` 插件（`plugin_watcher.dart` `_addPlugins` 按 context root 的路径命名插件包，约 40 秒一份、一个接一个）、各跑一个插件 isolate。2026-12-02 旧拆法的 lib-rest（56 条路径）编了 43 次插件、空等 24 分钟后超过 16 GB 上限，test-rest（67 条）25 分钟编了 29 次还没开始分析。所以一份只给一个目录（`heavyAnalyzeParts` 返回 `List<String>`，类型上不能一份多条路径）。
- **怎么拆**：在 `fushi/` 下、不带路径的 `flutter analyze`（经 heavy、可外包时）由 heavy 拆成若干份并行提交（`fushi/tool/test_flow/heavy_analyze_split.dart`）：每个含 Dart 的顶层目录一份（`hook`、`integration_test`、`lib`、`test`、`tool`……，从 checkout 读；跳过 `fushi/analysis_options.yaml` 整目录 exclude 的 `build` 与平台 runner 目录——直接从分析器读的同一个文件解析，`heavyAnalyzeExcludedDirs`——以及隐藏目录、不含 Dart 的目录），新目录不用登记就会被分析。`lib/`、`test/` 自己有顶层文件（`lib/main.dart`、`test/flutter_test_config.dart`），只有目录本身作一个根才盖得住，所以不再往下拆；`fushi/` 顶层有 Dart 文件时不拆、整次跑。每份是一条独立的 heavy 运行 `heavy.dart <原选项> -- flutter analyze --no-pub <这份的目录>`（环境变量 `FUSHI_HEAVY_ANALYZE_SPLIT=off` 防止再拆，`FUSHI_HEAVY_ANALYZE_PART=<目录>` 进标签，`--status` 里看得出是哪份），各自排队、各自按可行性挑节点、各自按自己的内存键记账与实测，各自进绿结果缓存。父进程只等各份，但也加入一个**不设内存上限、只管 kill-on-close** 的 Job：父进程被单独杀掉时各份随之结束，不留孤儿占着排队与记账。
- **内存花在哪（2026-12-24 实测，BUG-6470）**：`fushi_lints` 插件在同一个进程里另有一份完整的分析，峰值是两份之和。上游的插件服务端还把每个库解析两遍、多记一份细粒度依赖，仓库的副本（`third_party/analysis_server_plugin/`）去掉了这两样。同一台 Windows、空缓存、直接起分析服务，修复前 → 修复后：`lib` 12.4 → 8.9 GB、550 → 211 秒；`test` 14.6 → 9.0 GB、260 → 194 秒；`integration_test` 12.5 → 7.9 GB、170 → 116 秒（各一次，期间机器另有任务，用时仅供参考）。不带插件的 `lib` 是 4.6 GB、106 秒。现在两份先后跑，见上「analyze 分两步」。翻译文件不是大头：`strings.g.dart` 只留接口、去掉 17 种语言的正文，`lib` 只少 0.03 GB（不带插件）。各份的记账按实测走，新的峰值攒进来后自己降，不用改数。
- **语义**：每份仍在 `fushi/` 的分析上下文里（同一 pubspec、package config、`analysis_options.yaml`，含 lints、excludes 与 `fushi_lints` 插件），只报告路径下的文件；所有诊断都只取决于一个文件及其 import，所以各份覆盖全部被分析文件时，并集等于整次运行。
- **合并**：所有份的 issue 行去重，按 flutter analyze 的顺序（文件、行、列、严重度、消息）排序，按本机分隔符输出，首行 `Analyzing fushi...`、末行 `N issues found. (ran in Xs)` / `No issues found! (ran in Xs)`，与整次的格式一致；任一份退 1 即退 1（info 也算，flutter analyze 默认规则）。一份只有打出了分析器自己的结论行且与它的 issue 行一致（`No issues found!` 且没有 issue 行，或 `N issues found.` 且 N 等于它的 issue 行数），或是绿结果缓存命中（`CACHED PASS`：缓存为 analyze 记下运行打出的**全部** issue 行再加末尾几行，`heavy_result_cache.dart` `heavyRememberedOutput`，所以命中的一份照样带上它的非致命 issue，合并结果与整次一致），才算得出结论；退 73 / 74（树在运行中被改 / 被删）的一份不算；否则（排队放弃 75、被杀、heavy 起不来命令的 1、工具崩溃的 1……）整次退那份的码（0 记成 1），末行写 `Analyze incomplete: part <名> came to no verdict (exit N); …`，不说「No issues found」。整次的结论同样按「工作树内容 + 原命令」记入绿结果缓存。
- **拆不拆由调度器的可行性决定**（#4794 复审）：拆之前 heavy 先问调度器（协议消息 `placeable` / `placeableReply`，`sched_policy.dart` `schedRemoteCandidates`）每一份能放到哪些**别的**机器——健康、Flutter 已知且一致、在 `--workers` 内、该份内存键在那台的实测不超过它的预算（不看那台此刻忙不忙）；守护进程刚起、远端还没探测完时等首轮探测（最多 `kSchedPlaceableProbeWait` 30 秒）再答。**至少一份有可行的别处才拆**；一份都没有就整次跑（交给调度器当一个作业，本机或任何放得下的地方）：各份在本机都要解析几乎整个 app，全在本机跑合计远超一次整跑。此前只看配置里列没列远端。
- **不拆**：带路径的、`dart analyze` 的、不可外包 / 没有 worker 配置的、`FUSHI_HEAVY_ANALYZE_SPLIT=off` 的、调度器答「没有一份能去别处」的——这些由一台机器整跑。
- **等价性核对**：参照提交 30c5e924ba 的整次运行（本机，`flutter analyze --no-pub`）退 1、1 条 issue（`test/media/manga/online_manga_chapter_switch_guard_test.dart:68:9 prefer_single_quotes`）。按顶层目录拆成 6 份（hook、integration_test、lib、test、test_driver、tool）在同一棵树上跑（2026-12-02，PR #4794）：每份都得出结论，合并后退 1、同一条 issue——并集 = 整次。峰值：test 13875 MB、tool 4723 MB、test_driver 1307 MB（本机）；lib、integration_test、hook 在 self-mac 上跑，未回报峰值——worker 脚本取自被测快照，30c5e924ba 的 `worker_proc.sh` 还没有采样器（BUG-5797 第 3 条）。
- **插件构建缓存**（BUG-5777，已修）：analysis server 把 `fushi_lints` 插件按插件路径编成 `%LOCALAPPDATA%/.dartServer/.plugin_manager/<键>/bin/plugin.aot`，按 `depfile.txt` 里源文件的修改时间判新旧；经同一条 junction 时所有 worktree 的插件路径一样，可能复用别的提交编出的插件（30c5e924ba 上那条 `ctl_data_routes.dart:578 fushi_preferences_via_prefs_core` 就是这么来的：它自己的账本 `preferences_via_prefs_core.dart:200` 豁免了这个文件，7a14cf21e2 才把豁免挪走）。现在 junction 名带插件内容键（见上「analyze junction」）。插件构建按 context root 的**路径**存一份（`md5(路径)`，不是按插件内容），路径里有槽号与插件键，所以同一插件内容在每个槽、每个分析根上各编一次（约 40 秒），之后按 depfile 复用；做不到「全机按内容只编一份」：路径必须指向本次的 checkout，同时跑的不同 checkout 不能共用一条路径。真正的大头是一份多条路径时每条各编一次（BUG-5787，已改成一份一个根）。

## 6. 绿结果缓存

- **做法（2026-11-22）**：test / analyze 退出码 0 后记在 `<状态目录>/results/<key>.json`，key = 工作树内容（临时 index 拷贝 `git add -A` + `git write-tree` 的 tree 对象，含未跟踪文件、遵守 `.gitignore`，不碰真 index）+ 解析后的命令（含 SDK 路径）+ 相对 checkout 的运行目录 + 会改变结论的项目变量（`FUSHI_*` / `SRS_*`，不含 `FUSHI_HEAVY*` / `FUSHI_DIST_*` / `FUSHI_BUG_*`）。同内容同命令（**任何 worktree**）再跑直接打印 `CACHED PASS` 和上次的末尾输出行（test 在输出走管道时才抓得到；analyze 总是抓，且记下全部 issue 行，`heavyRememberedOutput`），退出码 0，不连调度器。命中记一行到 `<状态目录>/cache_hits.jsonl`（`savedS`）。作业形式（外包）的绿结果同样记。实现 `heavy_result_cache.dart`。
- **结束时复核树（2026-12-02，BUG-5796）**：key 在开跑时取，绿结果只在运行**结束时**由 `heavy.dart` `_Heavy.settle` 写（所有跑过的运行都经它退出）：再取一次工作树指纹，与开始时相同才记；内容变了（或已取不到指纹）则这次的绿判为无结论、不记，退 **73**；checkout 或其 `.git` 已不在则判失败、不记，退 **74**（不管命令说了什么）；红照旧是红（变了会提示「可能来自改动」）。判定是纯函数 `heavyTreeAfterRun` / `heavySettledExit` / `heavyMayRemember`。所以同一 worktree 里一边跑一边改文件会得到 73：改完再跑。heavy 自己往 checkout 写的（`.codex-test/heavy/worktree.*`）、pub 的输出、`packages/*/pubspec.lock` 都在 `.gitignore` 里，不算改动（守卫在 `heavy_result_cache_test.dart`）。拆分 analyze 的一份退 73 / 74 不算有结论。起因：参照 worktree 在一份运行中被删，那份仍报「No issues found!」并被记成绿。
- **不缓存**：红结果、build / other、调用方要读产物或机器输出的命令（`--coverage`、`--update-goldens`、`--file-reporter`、JSON reporter、`--machine`、analyze `--write`、`*_WRITE` / `*_OUT` / 预览截图类变量）、被 `--max-minutes` 截断的；`--no-cache`、`FUSHI_HEAVY_CACHE=off`、CI、`FUSHI_HEAVY=off` 整体关闭。有效期 30 天（2026-12-22 由 7 天放宽）。
- **为什么**：11-15～11-21 本机 test 排队 86 h、运行 45 h；带显式文件的测试命令 30% 是同一代理原样重跑，另有 1200+ 条是同会话别的代理已跑过的（审查代理 536 条）。
- **判绿**：`CACHED PASS` 等同于绿，引用它打印的末行（含执行数）作证据；怀疑 flaky 才 `--no-cache` 重跑并写明理由。

### 逐份测试的绿结果（BUG-6950，代数 94）

上面那份缓存按「整棵树 + 整条命令」答，改一行就全部作废。这一份按**每份测试自己的输入**答：外包的测试作业提交前逐份查，输入没变的不派发，只跑其余的；全部命中时不连调度器。

- **判词**：前缀和条数照旧（`PASSED - X of Y suites, T tests`，X / T 含取自缓存的），末尾加 `; N suite(s) from cache (K tests), M suite(s) run (L tests)`。这就是绿，照抄它作证据。取自缓存的名单在运行目录的 `from-cache.txt`（路径、条数、当时何时在哪个节点跑绿）。整体关闭的办法与整树缓存相同（`--no-cache`、`FUSHI_HEAVY_CACHE=off`）。
- **一份的输入分两半**（`fushi/tool/test_flow/suite_inputs.dart`）：
  1. **编译进去的**，开跑前就能算：测试文件与它最近的 `flutter_test_config.dart` 的 import / export / part 闭包（条件 import 每个分支都算，`dart_directives.dart` 逐 token 读，`heavy_test_closure.dart` 用同一个读取器），加上每份共有的：`.fvmrc`、`ci/patches`、lock、各包 pubspec 与 `dart_test.yaml`、build hook 及它 import 的、pubspec 登记的每一项资产 / 字体 / shader / 许可文件找到了哪里（少一个，打包就失败、全部测试都红）、命令选项（不含并发）、可去的平台与能力、项目变量和会改变结论的外部变量（`kHeavyKeyEnvPrefixes`，漏登有守卫）。读不出 import 的文件（`cut`）按说不清处理。
  2. **运行时看过的**，由系统调用实录，不静态猜：`suite_reads.c`（LD_PRELOAD，Linux glibc）记下该份的进程树（含子进程，含清空环境起的）在 checkout 里读了、问了、列了、没找到、自建了、整个搬走了哪些路径，以及对它跑了哪些 git 命令。路径按内核的走法逐级解析，途中 checkout 里的每条符号链接自己也算输入；libc 收路径的函数要么接管、要么写进测试里的豁免表（`suite_reads_test.dart` 拿 glibc 头文件和导出符号比对）。记录随批次的事件流回来（本机与节点都经 `suite_reads.sh`），换算成「问题 + 答案摘要」存进缓存；查的时候拿当前的树重新回答，摘要相同才算数。
- **宁可不记**：跟不住的（静态二进制、Go 程序、别的 libc、set-uid、没登记的裸系统调用）、读了 git 历史或用了没登记的 git 选项（`suite_git.dart` 是白名单）、按 git 索引列文件而索引与工作树不同（新文件还没 `git add`）、读了来历不明的未跟踪文件、没有记录（Windows / macOS / 没有 C 编译器的节点）一律不记，照跑。生成物要在 `kDerivedFiles` 登记它由什么生成，没登记就不记；清单一律取自产生方（原生库问 `tool/native_crates.py paths`，译文用 `kI18nGeneratorInputs`），不另写一份。测试问过而当时没有的生成物同样换算成「由什么生成 + 现在仍没有」，换算不出就不记。先读过一个未跟踪的文件、再删掉重建它的，也不记（记录的先后由 `suite_reads.sh collect` 判断）；只有运行器自己保持最新的产物例外，见下一条。
- **运行器自己的产物**（BUG-7122，`kDerivedFiles` 里 `renewed: true` 的）：`dart test` 把构建钩子和编译缓存也跑在被记录的进程里，每次都先读旧的 `.dart_tool/hooks_runner/**/output.json`、`.dart_tool/dartdev/`、`.dart_tool/test/incremental_kernel.*` 再写新的。运行器在测试开始前按输入核对它们，所以「原来有没有」只说明检出是冷是热，不算输入，也不追问「现在仍没有」；它们由什么决定照样进键（锁文件、pubspec、SDK、补丁）。仓库里自己的构建钩子，源码闭包在每份的键里，import 以外读的东西必须写进 `kHookInputs`，没写就整次不记、`suite_inputs_checkout_test.dart` 变红。仓库里自己的程序（`dart run <本仓包>`）编出的快照说不清来源，仍不记。`tool/vendored_binaries.json` 里的预编译包由那份清单决定。守卫 `suite_runner_products_test.dart` 在 Linux 上真跑三种包的 `dart test`，出现没登记的新产物就报出路径。
- **资产包**：`flutter test` 开跑前打的包里有什么、每一项来自哪个文件、清单（`AssetManifest.bin`）怎么写，全部由 `suite_assets.dart` 按 flutter_tools `asset.dart` 的规则从树里算出来：按目录登记的新增、逐个登记的文件旁边的分辨率变体（`3.0x/`）、`packages/<名>/` 都算，「包里没有它」也是一个答案。`suite_bundle_test.dart` 和 `suite_inputs_checkout_test.dart` 真的跑 flutter_tools 的打包类，加文件、删文件两个方向逐一比对；升级 Flutter 后规则变了，这两份会红。
- **还不记**：红过的（含另一台机器重跑变绿的）、一条都没真跑的、批次没有结论的、作业中途结束的、快照与开跑时的树不同的、带 `--name` / `--tags` / `--coverage` 的、一份要在两种平台上各跑一遍的、`dart test` 分几段跑而记录份数对不上的。运行中树变了，退出码照旧是 73，但输入没变的那几份照记。
- **存放**：`<状态目录>/suite-results/`，每条一个文件、先写临时名再改名，跨 worktree 共用；上限 256 MB / 4 万条，最久没用的先删，7 天过期（登记在 `disk/products.dart` 的 `kDiskKeptState`）。
- **看不见的输入**：仓库外的机器状态、系统时钟、时区与语言，靠 7 天过期兜底；被忽略的文件只在目录列表里露过名字的不算；自己发系统调用、不经 libc 的动态链接程序读了什么看不见（静态程序与 Go 程序能从文件认出来、按说不清处理，这一类认不出：手写 `syscall` 汇编的、Rust `rustix` 的 `linux_raw` 后端、Zig 写的工具都可能是），测试要起这种程序去读仓库里的文件，就让测试自己先读一遍那些文件。
- **旧资产包**：`flutter_tools`（`_needsRebuild`）在登记目录或变体里只少了文件、依赖的 pubspec 变了、锁文件换了依赖版本时都不重打包，测试就对着别的树的资产跑绿。两头都管：
  1. **开跑前让它重打**：本机在查逐份缓存时核对磁盘上的清单（`suite_inputs.dart` `renewStaleBundle`），对不上就把 `AssetManifest.bin` 的时间改到 pubspec 之前，`flutter test` 随即重打；节点（和本机备用检出）在 `worker_prepare.sh` 里由 `worker_cache.sh bundles` 做：非 Dart 文件名单、各 pubspec、锁文件变了就删掉清单。
  2. **记之前再核对**：逐份的只认记录随批次带回的清单（`suite_reads.sh` 的 `B` 行），没带回就不记，不拿本机磁盘代替；整树的在这次有批次跑在本机时核对本机磁盘，全部外派的不看本机磁盘。`dart test` 没有资产包，不核对。
- **不用它的入口**：`dist_test.dart`、`local_gate.dart` 与 CI 一律真跑。
- **节点上的记录要等脚本更新**：批次由节点上装好的 `worker_run.sh` 起，它是 `develop` 的那份；老脚本不带记录回来，那几份就只是不记。
- **别把应用拖进工具测试**：`fushi/test/flutter_test_config.dart` import 了应用本体，它下面每份测试的编译闭包因此都含整个 `fushi/lib`，应用改一行就全部失效。`test/tools/` 有自己的空配置；里面真要用应用的，自己写 `main() => app_defaults.testExecutable(_tests)`（守卫在 `suite_inputs_test.dart`）。

## 7. 观测

- `<状态目录>/sched/daemon.log`：守护进程的一切决定与错误（节点健康变化、foreign 占用、`gives up`、远端失败、配置重载、退休），超过 4 MB 截掉较旧的一半。异常从不吞：处理消息出错 → 该请求 `failed`；放置轮出错（策略 bug）→ 所有还在等的作业 `failed`，不会无限排队。
- `<状态目录>/sched/tasks.jsonl`：每个结束的任务一行（作业、类型、会话用途、节点、槽、节点槽数 `nodeSlots`、单元数、入队 / 开跑 / 结束时刻（入队 = 单元最近一次进入待放队列）、记账、结局 `outcome`、退出码、基础设施原因、是否被杀、是否投机、峰值）；`--stats` 的节点部分读它，超过 4 MB 截掉较旧的一半。
- **状态目录日志一律有上限**：`daemon.log`、`tasks.jsonl`、`history.jsonl`、`cache_hits.jsonl` 都只经 `fushi/tool/test_flow/bounded_log.dart` 的 `appendBoundedLog` 追加（一次写一整行，超过 4 MB 从行首截掉较旧一半）。守卫 `bounded_log_test.dart` 扫 `fushi/tool/` 下所有 `FileMode.append`：除这个 helper、只开不写的锁文件和单次运行目录里的日志（`sched_dist_job.dart`）外一律红——曾经 `tasks.jsonl` 没有上限。
- `.codex-test/dist/<runId>/run.log` 与 `batches.jsonl`：每个作业打印的每一行，及每个批次（本机或远端）的节点、单元、起止、退出码、结果；另有 `summary.md`、`batch-<id>.<节点>.jsonl|.stderr.log`、`timings.<节点>.json`。
- `<heavyStateDir>/dist-batch-logs/<开始时刻>-<节点>-s<槽>-<随机>/`（代数 37，BUG-5973/5974，`sched_batch_logs.dart`）：每个远端批次的 ssh 都带 `-E <这里>/ssh.log -o LogLevel=DEBUG1`，批次的 stdout / stderr 原样写 `stdout.log` / `stderr.log`。干净结束（退出 0、非 infra、临时目录在）的批次当场删掉；开工前被拒（busy、内存拒收、锁被接走）的也删；其余（红、infra、超时、被杀、临时目录没了）保留，路径写进 `daemon.log`（`batch transcript (ssh log, stdout, stderr) kept at <路径>`），infra 原因末尾带 `[transcript: <路径>]`。每个流只留头尾各 4 MB（中间截掉并注明字节数）；`ssh.log` 由 ssh 自己写并独占（Windows 自带 OpenSSH 不共享该文件，无法原地截断；DEBUG1 每会话约 5.7 KB、与传输量无关），批次进行中每 5 秒查一次大小，过 8 MB 即结束该批记 infra（硬上限），结束后再按头尾截。整个目录保留 14 天、总量 512 MB，超了从最旧的删；进行中的批次目录带 `.open`（在 `.staging/` 下建好再改名到位，不会有半成品被删），清理跳过，`.open` 超过 14 天才算调度器死掉而清。读法：`ssh.log` 里有 `rtype exit-status` = 远端正常交了退出码，`rtype exit-signal` = 远端被信号杀，两者都没有 = 连接在交退出码前断了；非 `debug` 开头的行是 ssh 自己的报错（用了 `-E` 后它们不再出现在 stderr，infra 原因里会摘出来）；`stdout.log` 末行有没有 `::fushi-dist exit::` 说明 worker 脚本有没有走到结尾；`stderr.log` 里 `::fushi-dist tmp-gone::` / `::fushi-dist swept::` 见下条。
- **批次临时目录存否**（代数 37，BUG-5973，`worker_run.sh`）：批次开工建 TMPDIR 时写一个戳 `.fushi-batch`（`pid=<worker_run 的 pid> started=<秒>`）；结束（含 trap）时临时根、TMPDIR、戳三者缺哪个就往 stderr 报 `::fushi-dist tmp-gone:: <缺的路径> (<哪一层>)`，调度器记进 `daemon.log`、结果的 `SchedRemoteResult.tmpGone`，并给作业发一条 note（结果照判，不改判）。戳是 `pid=<worker_run 的 pid> start=<内核记的启动时刻> started=<秒>`。开工前清扫遗留的 `tmp-*` / `peak.*` 只删**主人已不在**的（`worker_proc.sh` `wp_sweep_dead`：按戳的 pid + 启动时刻判，pid 复用不算活；无戳按 pid 判），每删一个报 `::fushi-dist swept:: <路径> (by pid <清扫者>; <被删者的戳>; its process is gone)`；活批次的目录谁清扫都不动。
- **一个 checkout 同时只许一个 step**（BUG-5973，`worker_proc.sh` `wp_claim`）：锁属主是 tenure，同一协调机的调度器共用它，「锁是我的」挡不住同 tenure 的第二个 step（同机另一个调度器、或 ssh 掉线后上一批脚本还没收手时发来的下一批）。所以 `wp_claim` 在 `<state>/claim.lock` 的 flock 下先看 `holder`：记录的是另一个按 pid + 启动时刻核实仍活着的进程，就以 `busy: <what> (pid N) still works on this checkout`、退出 75（`kDistShimBusy`）拒绝，什么都没动；batch / analyze / build / prepare 都经这一处。批次自己的定名文件（`coverage.info`、itest 的 `itest.log` / `entry.new` / `itest-root`）都在本批 `$TMPDIR` 里。
- `<状态目录>/history.jsonl`：每次 heavy 运行一行（类型、地点、排队、运行、退出码、记账、`staticMb`、峰值、`cwd`；`pre_push_check` / `flutter_test_failures` 的行带 `via`），超过 4 MB 丢较旧一半；实测记账与 `--replay` 读它。带 `via` 的行不算实测记账样本；`via=dist-local` 只在 2026-11-30 以前的行里。

## 7a. 自动体检：出问题自动登记成反馈（代数 100）

用户 2026-12-31：「加上自动检测，调度器之类的出问题，任务时间过长，自动丢到反馈」。

- **谁判**：已发布的共用调度器每 30 秒看一次自己（`sched_health.dart` `SchedHealth`），只用它手里的数据，不扒日志文案；私有调度器不判。一段问题（类别 + 节点或作业类型，从何时到何时）记在 `<状态目录>/sched/health.json`，下一个调度器接着记。体检自己出错只在 `daemon.log` 留一行，不影响派活。
- **谁送**：`services/leaderboard/scripts/sched_health.mjs sweep`。开发机由每 10 分钟的 CI 红巡检带着跑（`ci_red_watch.mjs --sweep`，CI 那一半失败也照跑）；云端会话机器没有计划任务，由调度器自己起。会话优先直接写库（环境里有 `CLOUDFLARE_API_TOKEN` 与 `CLOUDFLARE_ACCOUNT_ID`），否则经 `fushi-handoff sched-health` 由开发机代写。
- **一个问题一条**：标题以 `[调度体检]` 开头，按「开发机 / 云端会话 + 类别 + 节点」认同一条，状态存在该条的 `meta.schedHealth`。还没好就每小时原地更新正文；所有机器都好了自动结案；7 天内再犯重开同一条，更久另建。人工结案的不抢着重开：标不修 / 重复的 30 天不报，其余 24 小时后还坏着才另建。自动结案的不进反馈巡检的「复核结案」。
- **送不到不丢**：`health.json` 留 7 天内的每一段，`health-sent.json` 记送到了哪些；没送到的下次再送，断线期间已经恢复的也补记一条已结案的。会话机器回收后没人再报「恢复」，24 小时没有新消息就当它好了。
- **正文只有**机制、时间、次数、节点名、作业类型和一句原因；原因去掉网址、路径、邮箱和像密钥的长串，写库前再按白名单核一遍（会话送来的报告当不可信输入）。

| 类别 | 什么时候报 | 依据 | 怎么算好了 |
|---|---|---|---|
| `push-stuck` | 1 小时内推快照卡死 ≥5 次，且占推送的 1/4 以上 | 2026-12-31 有 136 分钟 141 次；偶尔一次会换节点重推 | 最近一次推到了，且不再超阈值 |
| `cloud-out` | 有能上云的活在等、云机停用且一台都不在，累计 30 分钟 | 到位 3～8 分钟，10 分钟算迟到，失败后 20 分钟再试：至少两次没成 | 有一台到位 |
| `queue-stuck` | 作业 2 小时没有任何一份开始或结束（合并门 4 小时），或等了首次预计的 3 倍且多出 30 分钟 | 本机实录最长真实等待 36 分钟 | 10 分钟不再出现 |
| `queue-long` | 预计等待 ≥2 小时，持续 30 分钟（合并门、协助作业不算） | 2026-12-31 报过 129 分钟；一批活同时进来会虚高几分钟 | 30 分钟不再出现 |
| `task-slow` | 在跑的超过预计 4 倍且多 30 分钟；或该节点两小时内最近 10 份里有 3 份用时 ≥5 倍且多 5 分钟 | 48 秒的测试来回 7 分多钟；一两份可能是首次编译 | 30 分钟不再出现 |
| `slot-idle` | 本机的槽发出去 5 分钟没人持有授权锁；远端的槽占着而一份都不剩，30 分钟 | 2026-12-31 有一个槽这样占了 21 分钟 | 10 分钟不再出现 |
| `cloud-no-show` | 1 小时内叫了没来的有 3 台以上，带会话号 | 2026-12-31 连叫 12 台都没来 | 1 小时不再出现 |
| `phantom-failure` | 1 小时 ≥3 个单元被说成在某节点失败过，而本作业从没给过那个节点 | 同日实例 | 2 小时不再出现 |
| `daemon-error` | 1 小时内部异常 ≥3 次 | | 2 小时不再出现 |
| `daemon-crash` | 同一次开机内 1 小时没留话就没了 ≥2 次（随机器重启的不算） | 单次可能是机器的事 | 同上 |
| `daemon-restarts` | 1 小时启动 ≥8 次 | 闲置 30 分钟退出、换代各一次，正常到不了 | 同上 |
| `daemon-hung` | 端口还接连接而心跳停了 10 分钟，巡检连看两次都是同一个心跳（只在开发机） | 心跳 30 秒一次 | 心跳恢复或进程没了 |

阈值只写在 `sched_health.dart`，改那里再改这张表。时长都只算机器醒着的时间：两次查看隔了 3 分钟以上的那段不计。从没叫过云机不算 `cloud-out`（策略认为不值得叫），真耽误了会落到排队两条上。看现状：`node services/leaderboard/scripts/sched_health.mjs sweep --dry-run`。

`actions-backlog`（GitHub Actions 里还要的 run 等机器超过 40 分钟，最久的一条降到 20 分钟以内才算好）走同一条上报，判据在 `tool/ci_queue.mjs`，见 [ci.md](ci.md) 的「过期 run」。

## 7b. 本机授权由干活的进程持有（代数 8）

- **原因**：2026-11-30 守护进程崩溃后，它发出的本机授权还在跑，下一个守护进程看不见，又把同一份槽与内存发了出去。
- **做法**：守护进程给出本机授权（租约 `granted`、作业 `runLocal`）时在 `<heavy>/` 写 `grant-<守护进程标记>-<任务>.json`（slot-N.json 格式加 `slot`），并在消息的 `hold` 里给出同名 `.lock`；拿到授权的客户端进程（heavy.dart / dist_test.dart）自己锁住它（`sched_launch.dart` `SchedGrantHold`），租约 `release`、作业 `localDone` 之前先放锁、删文件。任何守护进程（`compat` 关着也一样）扫到被别人锁着的 grant 文件就记为 foreign，占它的槽并按登记的记账计入预算。授权消息发出到客户端加锁之间文件还没人锁：每个守护进程从启动到退出（含退休期）都锁着自己的 `grant-<标记>.alive`，签发方还活着的未领取授权同样记为 foreign（代数 10；`.alive` 在 `admission.lock` 下建并加锁（代数 11），与删无人持有 `.alive` 的扫描互斥；此前这段空窗只靠兼容层的 slot 文件挡着，继任者会把它当没人持有删掉、重复授予）；签发方在任务结束时删掉没人领取的 grant 文件（客户端加锁前断线不留残余）。签发方已不在、又没人锁着的才是持有者已放手或已死，直接删；没人锁着的 `.alive` 同样删。自己的在跑任务的 grant 文件不算 foreign。退休交接时同一槽既有旧守护进程的 slot 文件又有客户端的 grant 文件，按槽只算一次。
- **授权要接下才算**（代数 99，BUG-6990）：客户端开跑一批前调 `SchedJobHandle.localBegan(task)`，这时才锁授权文件；返回假表示已被收回，不许跑。`cancel` 带 `begun`（真正在跑的那些），其余守护进程当场收回；没再读事件流、作业已结束都等同取消。客户端连着却一分钟（`kSchedGrantTaken`）没锁，守护进程收回并让作业失败。写新的客户端时，收到 `SchedRunLocal` 必须先 `localBegan` 再起进程。
- **没做的**：不让客户端向新守护进程「重新登记」授权——占用的真相是持有者手里的锁，新守护进程看锁即可，另立一份登记会和锁不一致；代价是孤儿授权在新守护进程的 `--status` 里显示为 foreign、它的 `release` 记录随旧守护进程一起丢失（heavy 自己的 `history.jsonl` 照记）。还没 rebase 的旧 heavy.dart 不认 grant 文件，旧守护进程死后它可能拿到孤儿授权的槽号，这属 §8 过渡期的已知缺口。

## 7c. 磁盘清理

`fushi/tool/disk_room.dart` 是本机可再生产物的统一清理（BUG-6948）。

```
dart fushi/tool/disk_room.dart            # 只看不删：会删什么、什么留着和原因、谁占得最多
dart fushi/tool/disk_room.dart --short    # 只看不删，按「空间紧」判
dart fushi/tool/disk_room.dart clean      # 真删
```

- **何时跑**：云端会话启动时（`tool/cloud_session/start.sh`，结果占一行）；每条重活提交前剩余空间低于阈值时；空间够时每 6 小时在后台清一次闲置的。同一时刻全机只有一个在清。
- **阈值按剩余可用字节**（还能建的文件数按每个 64 KB 折算，用同一组阈值：inode 用尽也算短缺），不看百分比（容器里 `df` 的百分比按宿主盘算，会误导）：低于 10 GB 开始清，清到 16 GB；低于 3 GB（构建 6 GB）不开新重活；小盘（例如内存里的 `/tmp`）按总容量的 1/2、3/4、1/8、1/4 封顶。
- **盘上一个字节都写不进时也要能清**：删除路径上没有一步需要新的块或文件（ext4 上新建目录要一个块，tmpfs 上不要，只在 tmpfs 上测不出来）。目录先在原来的父目录里改名为 `fushi-disk-room-<pid>-<n>.deleting` 再删，改名都放不下就原地删；检出锁文件不在、也建不出来时，没有任何重活能持有它，照样删。清理被杀时留下的旁名由下一次清理认出来接着删（`products.dart` `kMovedAside`，每个登记路径的旁边都找）；这个名字同时登记进仓库公共的 `.git/info/exclude`，`.gitignore` 还不认识它的旧检出跑 `git add -A`（快照、结果缓存）也不会收进残留。某一项做不成（检出只读）只跳过那一项并写进日志。清理自己的锁、日志、状态写不进去也照样清。往 stdout / stderr 说的话也一样（`heavy.dart … > 同一块盘上的日志 2>&1`）：`heavy.dart` 与 `disk_room.dart` 的 `main` 整个包在 `disk/lasting_output.dart` 里，盘满时写不下的那几句丢掉，腾出空间后写的照常落盘。
- **每块盘各算各的**：按文件系统（Linux / macOS 看 `df` 的设备，Windows 看卷 GUID）分组，分别判断是否短缺、分别排序和计目标水位，只删短缺那块盘上的东西。C 盘满了不会去删 D 盘的构建产物。
- 阈值用 `FUSHI_DISK_LOW_GB` / `TARGET_GB` / `FLOOR_GB` / `BUILD_FLOOR_GB` 改，`FUSHI_DISK_ROOM=off` 整个关掉。
- **登记表** `fushi/tool/disk/products.dart`：每类产物写明路径规则、谁生成、怎么重建、闲置多久清（`target`、测试产物与临时目录 3 天，CMake 7 天，app 构建 14 天）。空间紧时用更短的时限，按最久未用先删；自己的电脑上这个时限不短于 1 天。没登记的一律不删。
- **临时目录只认工具自己传给 `createTemp` / `mkdtemp` 的前缀加随机后缀**，不用 `fushi-*` 一类通配：人和 app 也往那里放东西。后缀按创建它的工具在各系统上的确切格式认（`products.dart` `tempEntry`：Linux 上的 Dart 是 6 个大写字母，Python 是 8 个小写字母数字，等等），像数字、日期、单词的留着（Linux 上 Dart 建的除外：6 个大写字母里 `BACKUP` 和随机的分不出来，只靠权限和闲置时间认，所以别用工具前缀加 6 个大写字母给自己的目录命名）；Linux / macOS 上还要求目录只有本人能进（`createTemp` / `mkdtemp` 都这样建，手工 `mkdir` 不是）。`kDiskKeptTemp` 写明故意不删的（app 的 `fushi_scratch`、语音 Hook 的 `fushi_gal_voice` 等）。
- **「自己的电脑」是默认值**。只有 `CLAUDE_CODE_REMOTE=true`，或 `tool/cloud_session/setup.sh` 留下的 `<FUSHI_CLOUD_BASE>/disposable-machine`，才算用完即弃的机器。
- **不删的**：检出和克隆，藏在登记过的目录里多深都算（整棵树里有 `.git` 或裸仓库就整个留着；例外是 CMake 的 `_deps`，和登记为工具自己放进去的 `ownRepositories`）；git 跟踪或没忽略的内容；链接指向的目录（删掉的目录里若有链接，只删链接）；有进程打开着的；重活占着的检出里的产物（清理时持有它的 worktree 锁，拿到锁后重新量一次闲置时间）；马上要用的检出。`kDiskKept` 列出可再生但故意不删的，附理由。
- **各存储自己的规则照用**：SDK 条目、打过补丁的 pub 包、调度器的本机检出、vendored 缓存，由它们自己的清理函数执行，空间紧时只把时限缩短。批次日志、原生库缓存、远端 worker 的检出本来就有上限，这里不碰。
- **新增大目录**：写进 `.gitignore` 的目录、新的 Cargo 工作区、工具建的临时目录，没登记就红（`disk_products_guard_test.dart`）。
- **给 git 传输套超时**必须走 `fushi/tool/git_transfer.dart` 的 `runTransfer`：git 被杀时不删收到一半的包，每次留下一份（`git_transfer_guard_test.dart`）。它只删这次传输期间新出现的文件；历史残留由清理顺带删（一小时没动、没有进程打开）。
- **要人决定的只报告**：别人的工作树、`.git` 里上万个包。重新打包实测要 6 分钟以上 CPU 和约 2 GB 内存，不自动做，报告里给出命令。
- **日志**：`<heavyStateDir>/disk-room/log.txt`，每一项删了什么、多大、为什么，上限 1 MB。

## 8. 过渡兼容层登记表

调度器重写（[spec](../specs/2026-11-30-compute-scheduler-redesign.md)）三期的删除清单已删完；剩下的过渡层全部登记在这里，每条都有**能在本机查的**清理条件，到点按 BUG 文件里的清单删、加代数。不在这张表里的旧机制已不存在；新加过渡层必须先登记到这里与 `docs/bugs/`。

| 过渡层 | 为谁留 | 清理条件与查法 | 2026-12-06 状态 |
|---|---|---|---|
| 本机 slot 文件兼容（[BUG-5648](../bugs/BUG-5648-sched-compat-layer-cleanup.md)，下文） | 早于调度器的 checkout 里只认 `slot-N.lock` 的旧 `heavy.dart` | ① 每个 `git worktree list` checkout 的 `fushi/tool/sched/sched_generation.json` 代数 ≥10；② `<状态目录>/sched-transition.jsonl` 7 天没有新行 | **未到**：4 个 checkout 早于调度器（清单见 BUG-5648） |
| 旧调度器不认 `take.lock`（[BUG-5836](../bugs/BUG-5836-sched-old-slot-no-take-lock.md)，无代码） | 代数 ≤30 的守护进程（共用或私有）发旧版 `worker_slot.sh` | 本机每个 checkout 代数 ≥31，且协作机器 `dart tool/sched.dart status` 首行代数 ≥31 | **未到**：主 checkout 代数 19，可在共用守护进程闲置退出后起代数 19 的共用守护进程 |
| 旧 shim 兼容（§9：两参数 `lock`、`usage: lock` 时退回不带 `handover`、没装 `slot.sh` / 带票队列的旧 `slot.sh`、`[waitSeconds]`、`hello` 不报 `min_free_disk_gb` 时按 20 GB） | 没开自动更新、或更新失败的朋友机器 shim | 每个 shim 节点在 `dart tool/sched.dart status` 里是 `scripts <版本> current` | **未到**：wight-win `behind develop`（它连不上 GitHub，自动更新失败），wight-mac 已 current |
| ~~代数 11 analyze 旧格式（BUG-5737）~~ | ~~代数 11 客户端~~ | — | **已删**（代数 32，改由客户端代数下限在 hello 拒绝） |

**本机 slot 文件兼容（BUG-5648）的做法**（`sched_daemon.dart` 文件头 TRANSITION LAYER，`compat` 默认开）：守护进程每给出一个本机授权，就在 `admission.lock` 下拿对应的 `slot-N.lock` 并按旧格式写 `slot-N.json`，旧工具因此看到槽被占；每 2 秒扫一遍被别人锁着的 slot 文件，记为 foreign——占常规槽，并按其登记的记账（没有就按 16 GB）计入预算。退休中的守护进程持有的槽对继任者也是 foreign。标签不以 `sched: ` 开头（即不是守护进程写的）的持有者，每个只记一行到 `<状态目录>/sched-transition.jsonl`（代数 32，`kSchedTransitionJournal`，带 `slot` / `pid` / `label` / `cwd`）：清理条件 ② 要 7 天的证据，而 `daemon.log` 过 `kSchedLogMaxBytes` 就砍半，本机只留约 2.5 天。影响范围只有本机准入，远端节点不经这一层；它不承担调度器自身的正确性——授权在途的空窗由 §7b 的 `.alive` 锁覆盖（代数 10），删掉这层不会重复授予。删除内容：`_takeLocalSlot` 的文件锁、`_readForeign` 的 slot 文件分支连同日志、`compat` 选项、本节对应行。

## 9. 朋友机器（`ssh-shim`）

- **旧 shim 不用重装也能接**：守护进程按 `lock <slot> <id> 0` 拿锁，旧 shim 只认两个参数时自动退回两参数形式；没装 `slot.sh` 的 shim 把锁的主人自己当 busy 时也认作仍是自己的；旧版带票队列的 `slot.sh` 在只有调度器一个调用方时照常工作（`[wait]` 为 0）。`hello` 没报 `min_free_disk_gb` 时按 20 GB。
- **自动更新（2026-12-02）**：shim 节点的主人用 `worker_setup.sh --auto-update` / `worker_setup.ps1 -AutoUpdate`（`limits` 里 `AUTO_UPDATE=1`）同意后，装在 `~/.fushi-worker` 的 worker 文件（`fushi/tool/dist_test/worker_files.txt` 列的 shim、`slot.sh`、各步的 `worker_prepare / run / analyze / build / kill / watch / cache / proc.sh`、清单本身）由我们更新：守护进程每小时浅克隆一次官方 `develop` 算出这几个文件的版本（`fushi/tool/sched/sched_worker_scripts.dart`，与 shim `scripts_version_of` 同一算法），探测时 `hello` 回 `scripts_version` / `scripts_from` / `auto_update` / `update_error`，落后且开了的节点发 shim `update`（不带参数；每台 30 分钟最多一次，shim 自己 10 分钟内最多真取一次），`--status` 每台写 `scripts <版本> current|behind develop <版本>, auto-update on|off`、失败原因与「主人重跑 worker_setup --auto-update」提示。**信任边界**：开了 = 主人信任「`hajisensai/Fushi` `develop` 上的 worker 脚本」，所以改 `worker_shim.sh` / `worker_slot.sh` / `worker_files.txt` 合进 `develop` 就等于改了这些机器上的 shim，审查按「别人机器上的强制命令」的标准来（请求方的测试本来就以 worker 账户跑任意代码，所以这些保证只针对 shim 协议本身）；来源写死在 shim 里，请求方给不了 URL / 分支 / 提交，推来的快照不是来源；git 在 `env -i` 清理过的环境里跑（只留 PATH / Windows 网络必需变量，与代理变量 `HTTP(S)_PROXY` / `ALL_PROXY` / `NO_PROXY`——不分大小写，取自进程环境与主人 prepare.env；prepare.env 别的条目不进 git。shim `GIT_ENV_KEEP` / `GIT_ENV_PROXY` 与调度器 `kWorkerGitEnvKeep` / `kWorkerGitEnvProxy` 是同两张表，测试钉在一起；prepare.env 里不是 `KEY=value` 的行 hello 报 `prepare_env_ignored=`，更新失败时也附在 `update_error` 里），不读任何 git 配置文件（`GIT_CONFIG_NOSYSTEM=1`、`GIT_CONFIG_GLOBAL=/dev/null`、不传 HOME：账户 `~/.gitconfig` 的 `protocol.file.allow=always` 会盖过命令行 `-c protocol.allow=never`）、只许 https、不用凭据、仓库用 `--git-dir` 点名；任何 checkout 锁在用时、暂停时 `update` 回 busy，调度器只对没占槽也没任务的节点发，只在有 shim 节点时才去 GitHub 读版本；只换清单里的文件，`bash -n` 过了、新 shim 在本机 `UPDATE_SMOKE_MAX_S`（120 秒）内答得出 `hello` 才原子替换（超时连它起的进程组一起结束；更新锁里写着属主，被接管的旧更新既不替换文件、退出时也不删别人的锁）（拿锁与更新的竞态由 `slot.sh` 拿锁后复查更新锁闭合），主人的 `limits` / `path` / `prepare.env` / `pause` / `authorized_keys` 不碰。**关掉**：`worker_setup --no-auto-update` / `-NoAutoUpdate` 或把 `limits` 改成 `AUTO_UPDATE=0`。细节与威胁分析见 spec [§7.2](../specs/2026-10-24-distributed-unit-tests.md)。没开自动更新（或 shim 早于这项）的节点仍只能等主人重跑 `worker_setup`。
- **各步跑的是装好的 worker 脚本，不是快照里的（2026-12-02）**：shim 节点的 `prepare / run / analyze / build / kill` 跑 `~/.fushi-worker` 里装好的那份（没装 = 主人要重跑 worker_setup，直接拒），trusted 节点跑守护进程从官方 `develop` 读到的那份：守护进程把这套文件存在 `<stateDir>/worker-scripts/kept`，探测前与拿锁前以 heredoc 装进节点的 `~/.fushi-dist/scripts/<版本>`（先写进临时目录，一次 rename 放到位；已在的按内容 `diff -r` 核对，不一致就换；并发装同一版本只留一份；留最近 5 版），拿锁时把版本钉在槽上，这一槽各步都跑同一版，各步用 `DIST_CHECKOUT=<checkout> bash <该目录>/<脚本>`；还没读到 develop 的文件时 trusted 节点不接活（探测不健康，写明原因），不拿快照里的顶上。脚本靠 `DIST_CHECKOUT` 找 checkout、靠自身目录找同伴。调度协议（心跳、属主、峰值、进程组）因此不随某次推来的提交变。
- **worker 前置缺失（2026-12-02）**：`worker_prepare.sh --missing` 列出本机缺的前置（现为 python：`vendored_binaries.py` / `native_crates.py` 要用），shim 的 `hello` 与 trusted 的探测回 `prepare_missing=`，非空就不派活、`--status` 写「missing python, which its worker_prepare.sh needs」。起因：wight-win 没装 python，每次 prepare 都在 vendored binaries 一步 127。
- **建议对方重跑一次 `worker_setup.sh` / `worker_setup.ps1`**（不是必须；带 `--auto-update` 则这是最后一次）：装上去掉票队列与 `yield` 的新 `slot.sh`、`hello` 报自己的 `min_free_disk_gb`、**`hello <规格>` 转给 `slot.sh exes` 报宿主程序**（不重跑的 shim 节点拿不到 node / ffmpeg / chrome 能力，只接不需要它们的套件）。**必须重跑**的只有一种：shim 早于 2026-10-30、不认 `analyze` 动词（这台就接不了 analyze）。`SchedProbe.setupWhy`（「shim 太旧需重跑 worker_setup」）字段存在但目前没有任何地方填，`--status` 不会提示这件事。
- 集成测试（`itest`）永远不经 shim。依赖的 git 包需要对方能直连 github 拉取：离线推送依赖未实现（见 spec「与实现的差异」），拉不到时 prepare 失败，该 prepare key 30 分钟内不再派给这台。

## 历史

- 2026-10-01～11-29 的机制是「N 个互相抢的协调者 + 文件锁共识」：`heavy_lease.dart` 的机器级文件锁槽位与排队票（越过放不进预算的队首、同键接替标记文件、持槽者守护）、`heavy_offload_rival.dart` 的本机 / 远端认领竞赛（每 60 秒重问）、`heavy_wait_estimate.dart` 的排队预测放弃、`dist_breaker.dart` 熔断文件、`dist_stop.dart` 停止器、`dist_workers.dart` 的本机 dist worker 整轮租约、worker 侧 `worker_slot.sh` 票队列与批间 `yield`，以及 `dist_test.dart --offload` / `--offload-claim` / `--busy-retries` / `--config`。
- 7 天实测：本机排队 63 h 45 m，远端利用率约 7%，远端问询近一半回答 busy 而别的机器空着，朋友机器 7 天跑批 0～1 次——根因是没有全局视图、调度单位是「一次运行」而不是「一个任务」，2026-11-30 用户「从根本上重新设计」后全部删除，换成本文的常驻调度器。数据、根因与删除清单见 [2026-11-30-compute-scheduler-redesign.md](../specs/2026-11-30-compute-scheduler-redesign.md)；更早各轮的细节在 git 历史里本文件的旧版本。
