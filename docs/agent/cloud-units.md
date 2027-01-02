# 在 Claude 和 Codex 云端机器上跑重活

在开发机上先[安装双端调度入口](heavy-lease.md#本机接入-codex-和-claude)。开发机、云端写代码的会话和接活的机器各有自己的配置。下面介绍三种用法。

- **自动接活**：调度器把它当远程节点，有活就叫一台，叫来后连着做，闲了自己退；还替 GitHub 跑排着队的单测分片，跑绿了由本机标绿，GitHub 就不再跑那一片；
- **手动跑全量**：开几台，各跑几片，只报告红绿，不产生 commit status；
- **在云端写代码**：会话用自己的调度器起云机器；没配起机器的凭据时，才经转交信箱把作业交给开发机的共用调度器，见[下一节](#在云端写代码的会话)。

## 在云端写代码的会话

> 代码见 `tool/cloud_session/`、`fushi/tool/sched/sched_remote_cloud.dart` 和 `fushi/tool/cloud_handoff.dart`。`tool/claude_hooks/cloud_session.test.mjs` 使用本地 Git 信箱和临时目录覆盖安装、启动和换 shell。两种云端写代码环境仍需真机验证，尤其是 hook 加载、信箱写权限和拉起新机器。

**云端会话用自己的调度器，开发机上的调度器只管开发机（2026-12-31 用户拍板）。** 会话环境里配齐了起机器的凭据（下面「独立调度模式」的表）就默认走独立模式，不经开发机。凭据不全、或显式设 `FUSHI_SESSION_SCHEDULER=shared` 时，才走本节下面说的共用模式。

**调度器各用各的，云机合用一个池（2026-12-31 用户拍板，BUG-7018）。** 用同一个信箱的调度器共用同一批云机，不管是开发机还是哪个云端会话：

- 云机 1～16 号全池共用，一台机器一条结果分支 `claude/cloud-<k>-out`；每个调度器写自己的收件箱（会话的带位置名 `claude/cloud-<位置>-<k>-in`），互不覆盖。总数不超过 16 台，不再是每个会话 16 台。
- 谁叫来的机器大家都能用。同一时刻一台只给一个调度器用，由机器上的检出锁决定；别人正占着的绕开，放掉后马上、没放掉的空下来约 2 分钟后可以接手。快照只提前传给自己正占着的机器：传一次就要占一次锁，见机器就传会把整个池占下来。
- 两边同时要同一个号，只有一边去叫，另一边改叫别的号：谁去叫写在全池共用的 `claude/cloud-<k>-wanted`，推送只在分支没变过时成立，先到信箱的算数，不看各自的时钟。没叫成就让出来，没来的 15 分钟后作废。机器要退出时，任何一个调度器刚派了活都会让它留下。
- 调度器之间看不到对方的队列。16 台全被占满时，后来的要等前面的空出来，不会互相让位；加急也只在自己的队列里算。
- 合用的前提是配同一个信箱：开发机 `cloud.local.json` 的 `box` 和 `sessionBox` 都填会话的信箱，它的定时任务也访问这个仓库。能写这个信箱的人就能影响 CI 结果，所以只给本人写权限。
- **合用后，云机跑绿的默认不算发包签名。** PR 快门照旧认，发包全量的分片只认主人自己的 Linux 机器，见 [ci.md](ci.md#发包全量的签名分片)。想让云机也算，二选一：池照旧合用，写明 `"signWithSessions": true`，接受[它的风险](#signwithsessions合用信箱的云机也算)；或让开发机的 `box` 单独用一个会话访问不到的信箱，并写明 `"boxIsMachinesOnly": true`。

**共用模式：会话把作业交给开发机上的 CI 调度器。** 开发机照常配置机器池，并按[转交说明](#权限与干不了的事)设置 `sessionBox` 和计划任务。会话只需把 `FUSHI_CLOUD_BOX` 设为这个私有转交仓库的 GitHub 地址，确保能读写它。无需在会话中设置 `FUSHI_CODEX_BOX`、`FUSHI_CODEX_ENV`、触发令牌、机器数或本机登录凭据。开发机、会话的 seed 和 Fushi 检出都要包含共享模式代码。启动时发现工作检出太旧（没有 `sched_session_queue.dart`）就不切到共享模式，提示先合并 `develop`，这期间仍用会话自己配的池。会话里另开的旧检出只在会话机器上跑。会话环境不设 `FUSHI_SCHED_SCOPE`：会话机器上用共用还是私有调度器，由每个检出的代码是不是已发布的决定，部署副本 `seed` 也算登记来源（[heavy-lease.md](heavy-lease.md) §3，BUG-6971）。改了调度器的分支自动用私有的，照样能用云机。

- 已信任的 hook 仍把普通重活命令交给 `heavy.dart`。可外派的 Fushi 测试、分析、编译检查和原生作业经 `sched_session_queue.dart` 提交。每个请求用独立分支原子发布作业描述和去除本机密钥改动的源码树，不带 Git 历史。几分钟以内、会话机器此刻就能开跑的测试和分析先在会话机器上跑，不绕信箱。转交信箱会接收未提交源码和测试输出，禁止填任一 CI 信箱。
- **与 CI 共用机器池，前提是转交信箱只有本人能写。** 两个信箱可以是同一个；不管是不是，会话作业都跑在替 CI 记绿的同一批云机器上，同一个系统用户，也共用机器上跨批次保留的东西（原生库、依赖缓存）。能写转交信箱的人就能在那些机器上执行代码，进而影响 CI 的结果，所以它和本仓的推送权限同等看待，不要给别人或别的自动化写权限。
- `cloud_handoff.dart serve` 并行受理，使用现有共享调度器的优先级（会话写明理由的按[加急](heavy-lease.md#4-调度策略sched_policydart纯函数--replay-与-eta-用同一个)排，理由限长、去掉控制字符；合并门级不收）、并发预算、机器上限及 Claude 优先、Codex 补位规则。只允许云节点，不在开发机或 SSH 节点执行会话代码，会话作业的结果不回写 CI 状态。工作机会拒绝的请求（路径、包名、选项不合规）在受理时就退回，不占机器。会话机器仍管自己的本地租约。仅本地命令和其他项目的快照不经这个入口转交。
- **开发机不在时回会话机器跑。** 计划任务每两分钟检查一次，在信箱的 `claude/cloud-serve` 写带协议版本的心跳，有在途作业时每 10 秒检查新提交和取消。会话先看心跳，没有 6 分钟内的、或版本不同，就不推源码，直接在会话机器排队。有心跳但 5 分钟没人受理时，会话抢先占住结果分支撤回请求再本机跑，抢不到说明刚被受理，继续等。推送报错不算没送达（可能迟到落地）：会话照样先占住结果分支，占不住就发 `-stop`，再发不出去就留下代撤记录；开发机的受理推送报错时，记录留到请求过期，下一眼接着推同一份，见到自己迟到的受理就把作业退回会话。
- 受理后最多运行两小时。结果先落在开发机盘上再推，推不出去就一直补推。`serve` 重启时，没交给调度器的作业退回会话，交过的明确报失败，不重跑。开发机 10 分钟没有心跳，会话报错结束。心跳和续租的静默时间只累计两边各自读得到信箱的时间，信箱断线不算。结束原因原样带回（排队放弃 75、超时、被顶替），出错前跑完的批次也算数。共享池明确退回的单元在允许时回到会话机器，要求避开会话机器的重跑除外。
- **边跑边交回**（代数 105）：开发机把排队位置、在等什么、预计多久和已经跑完的批次写到 `<作业>-said` 分支，会话日志和会话机器上的 `heavy.dart --status`（`shared job …`）都看得到。同一个作业最多 20 秒推一次，只是等待时间变短时一分钟一次；所有作业合起来 10 秒最多推一次，最终结果不排这个队。批次只推新的，已经读到的不在最后的结果里重复。旧会话不要这个，照旧只收结果；旧开发机不写，新会话照旧等结果。
- 开发机换调度器时，还没开跑的会话作业由 `serve` 带着原来的先后交给新的那个，会话不用重交。
- 会话被中断（Ctrl-C、SIGTERM）时先撤掉远端作业再退出，最多等 15 秒。被强杀来不及撤的，由这台机器的下一个作业代撤，或在 10 分钟收不到续租后由开发机停掉。同一条命令重跑会顶替还在排队的那份。单次 Git 失败只等下一轮，不影响作业。`fushi-handoff` 转交的步骤与作业互不等待：步骤卡住不影响心跳、取消和受理，单条命令 5 分钟不回就结束它并报失败（门本身不设时限）。
- 验证见 `test/tools/sched_session_queue_test.dart`。启动时 `Cloud pools: shared` 只代表转交仓库可读，实际受理以 `Shared scheduler accepted the job` 为准。没有配置任何池时只在会话机器排队。
- **云端会话自己的池有可外派的活就叫第一台**（`sparing: false`，BUG-6992）：会话机器只有 4 核、一个正式槽，第一台按「省不省时间」算会一直不叫。从第二台起仍按下面的办法估。
- 开发机按工作量叫机器（`sparing: true`）。排着的活按它来的时候算期限，不从每次查看时重新算：已经等了多久，就少多久可用，折成更多的活（最多两倍；`_dueMs`，BUG-7008）。还没有云机时，零碎短作业合在一起算，各自都等不到机器来也算；会话机器的第一台只要有活就叫，本机空槽一分钟内能做完的除外。新机器要干活的时间，或者它替在场的机器省下的时间，超过它到位加准备的时间，才值得叫第一台，再逐台估算；本机过载时同样的活在本机要久得多，所以更早叫（BUG-6921）。带等待上限的作业（手写的 `--wait-max-min=N`）按「一共来几台时谁还留得下」估，不只看下一台，见 [heavy-lease.md「ETA 与 waitMax」](heavy-lease.md)。叫几台随到位加准备的时间变：没有实测记录时按 21 分钟估，一台来过之后按实测（约 8.5 分钟），同一堆活会叫得更多。两家都配置时沿用[Claude 优先、Codex 补位](#两家都配时claude-优先掉线或不够才叫-codex)的规则。闲置 20 分钟自行退出。

### 装一次

在**专用、一次性 Linux 写代码环境**的 Setup script 中执行以下脚本。末尾指定宿主 `claude` 或 `codex`，旧脚本省略参数仍按 Claude 安装。允许下载工具链和访问所选仓库。Claude 环境可选 Limited 并勾选 Allow package managers。

```bash
if (( EUID == 0 )); then
  base=/opt/fushi-cloud
else
  base=${XDG_CACHE_HOME:-$HOME/.cache}/fushi-cloud
fi
mkdir -p "$base"
if [ ! -d "$base/seed/.git" ]; then
  git clone --quiet --branch develop --depth 1 https://github.com/hajisensai/Fushi.git "$base/seed"
fi
bash "$base/seed/tool/cloud_session/setup.sh" codex
```

Codex 在 `$CODEX_HOME/hooks.json`（默认 `~/.codex/hooks.json`）登记 `SessionStart` 和 `PreToolUse`。**自行检查并信任这两个 hook**，安装器不代为信任、不修改权限策略。Claude 的用户级设置见下一节。开始会话时先更新环境自己的 `seed`，不更新工作仓库。

### 独立调度模式（云端会话的默认）

按下表配齐任一家就默认启用，不用另设变量。`FUSHI_SESSION_SCHEDULER=standalone` 强制启用，`shared` 改走开发机的共用调度器。只配 Codex 独立信箱时沿用原行为。取值只认 `shared` 和 `standalone`，写错时启动提示会说明并按没设处理。Codex 还要会话机器上有它的命令行才算配齐。共享模式忽略下表中除 `FUSHI_CLOUD_BOX` 外的变量，启动提示列出被忽略的变量名。独立模式中每家使用自己的信箱，与开发机填同一个就合用一个机器池（见上文）。两家都是有活就叫第一台、再多的按工作量叫（`sparing: false`），闲置 20 分钟自行退出，只负责开发作业（`countForCi: false`）。每家的机器上限可设为 1～16 台，默认 16 台；这是整个池的上限，不要设得比开发机小，否则只看得到前几台。不要把本机的登录文件、签名、发布或 CI 凭据带入云端。

| 使用的算力 | 会话环境变量 | 前提 |
|---|---|---|
| Claude | `FUSHI_CLOUD_BOX=https://github.com/OWNER/claude-sessions.git`、`FUSHI_CLOUD_FIRE_URL=https://api.anthropic.com/v1/claude_code/routines/ID/fire`、`FUSHI_CLOUD_TOKEN`，可选 `FUSHI_CLOUD_MACHINES` | 照[自动接活](#主人要做的各一次)为会话另建信箱和任务。令牌只准触发该任务，环境仅限本人。 |
| Codex | `FUSHI_CODEX_BOX=https://github.com/OWNER/codex-sessions.git`、`FUSHI_CODEX_ENV=WORKSPACE~asenvcfg_EXAMPLE`，可选 `FUSHI_CODEX_MACHINES` | 照[Codex 自动接活](#codex-自动接活)为会话**另建**信箱和已发布的环境。运行调度器的机器自身必须有可用且已登录的 Codex CLI。 |

**多个 Claude 账号共用一个机器池。** 每个账号各建一条会话专用任务，让它们访问同一个 `FUSHI_CLOUD_BOX`。第一套仍用 `FUSHI_CLOUD_FIRE_URL` 和 `FUSHI_CLOUD_TOKEN`，第二套在两者后面都加 `_2`，后续依次加 `_3`、`_4` 等。编号可以跳过，也可以只配第二套。`FUSHI_CLOUD_MACHINES` 限制所有 Claude 账号合计的机器数。不要把本机 CI 的触发器或令牌用于写代码会话。

```text
FUSHI_CLOUD_FIRE_URL_2=https://api.anthropic.com/v1/claude_code/routines/SECOND_ID/fire
FUSHI_CLOUD_TOKEN_2=<第二个账号的专用令牌>
```

启动时按编号升序处理。缺少配对项、触发地址无效或与前一条重复时，跳过该项并记录变量名。有效项中的第一套写入 `cloud.local.json` 的 `fireUrl` 和 `tokenFile`，其余放在 `accounts`。只有一套时沿用旧格式。令牌单独写入会话私有目录的 `token`、`token_2` 等文件，权限为 `0600`。移除一套环境变量后，下次启动清理对应令牌。运行中某账号暂时返回 403 时，调度器可选其他账号，之后有工作需求时再自动检查该账号是否恢复。

开会话时，确保环境能读写各自的专用信箱。只允许访问已挂载仓库的环境还要选中这些仓库。Claude 信箱可沿用挂载检出的代理地址。Codex 信箱必须可通过所填 GitHub 地址访问。缺配置、信箱读取失败、找不到 Codex CLI 时，只有对应的机器池停用。两家都没配置仍可在当前机器上排队。

**信箱仓库没挂到会话上时，会话自己挂。** Claude 云端会话只能访问开会话时选中的仓库，只选了 Fushi 就读不到信箱，作业全留在会话机器上（BUG-6982）。启动信息会写明哪个信箱读不到、原因是什么；原因是没有权限时，还给出做法：用 `add_repo` 挂上信箱仓库（`access: push`，不用克隆），再在工作仓库里重跑启动脚本。重跑只重写会话配置，已经提交的作业不受影响：

```bash
FUSHI_SESSION_FRESH=1 bash /opt/fushi-cloud/seed/tool/cloud_session/start.sh claude < /dev/null
```

要省掉这一步，开会话时把 Fushi 和信箱仓库一起选上。

会话开头的 `Cloud pools` 列出通过配置检查的机器池。登录状态、写权限和新机器到位要看实际运行、信箱心跳和日志。没有会话提示时先检查 hook 是否受信任、是否启用，再看 `$TMPDIR/fushi-cloud-session.log`（默认在 `/tmp`）。`CI=true`、工作节点、已有租约、`FUSHI_HEAVY=off`、显式自选调度配置和私有调度器都不会被接管。

会话启动时先把 `seed` 更新到 `develop` 的最新提交，**只取那一个提交**，最多 90 秒（`fushi/tool/git_transfer.dart update`）。更新失败或超时就继续用原来的 `seed`，启动信息里写明原因，收到一半的数据当场删掉。中途被杀、或磁盘写满只写了一半也没关系：能撤回的当场撤回旧版，撤不回的留着记号，下次启动接着来；磁盘不足时先清理再更新；`seed` 里真有自己的提交或改过的文件时保留原样，并写明原因。不要在 `seed` 里跑 `git pull`：它是浅克隆，`pull` 会先补全部历史（BUG-6948：每次被杀留下约 2 GB）。随后清理闲置的可再生产物，结果占启动信息的一行；规则和只看不删的用法见 [heavy-lease.md](heavy-lease.md#7c-磁盘清理)。

**启动脚本自己的修复怎么到已有机器上。** 会话开头跑的是 `seed` 里那份 `start.sh`，更新 `seed` 的也是它，所以它更新不了自己时要从外面更新一次。

- 开着的会话：在工作仓库的 `develop` 最新检出里跑 `dart fushi/tool/git_transfer.dart update /opt/fushi-cloud/seed --limit=600`，用的是工作仓库的代码，不依赖 `seed` 里的旧脚本。
- 新会话：Claude 环境缓存约两天到期后会重跑 Setup script，重新克隆 `develop`。要立刻生效，就在环境设置里改一下 Setup script（加一行注释即可），缓存随之重建。

配置放在 `~/.config/fushi-cloud/`。共享模式只写空节点列表和 `workers.local.json.session`（位置与转交地址），移除之前生成的启动凭据。独立模式两个池共用 `workers.local.json`，各自写 `cloud.local.json` 和 `codex.local.json`。预装的 `seed/tool/claude_hooks/heavy_exec.mjs` 会为新 shell 恢复工具链路径、调度配置和预算。Claude 还会写入 `CLAUDE_ENV_FILE`。Codex 的普通 shell 无需读取 Claude 配置。

### CI 红了怎么叫醒云端会话

和本机同一个钩子 `ci_red_watch.mjs`，由 Setup script 登记、从预装检出运行。它只记下推送和合并，会话在后台起一次 `--wait` 统一看，有红才叫。登记随环境缓存重建生效（见上），在那之前会话自己起 `--wait`。原因与分工见[细则](rules-detail.md#ci-红了自动转交)。

### 权限与干不了的事

Claude 宿主沿用原有一次性环境策略，在用户级 `~/.claude/settings.json` 登记 hook，放行 Bash、改文件和联网工具。这项设置不应用到 Codex。

**转交走 `FUSHI_CLOUD_BOX` 对应的会话信箱。** 两种宿主只要配置了该信箱都能用。仅配置 Codex 机器池时没有转交入口。在自己电脑上给 `cloud.local.json` 加 `"sessionBox": "https://github.com/OWNER/claude-sessions.git"`，再运行一次 `powershell -ExecutionPolicy Bypass -File tool/cloud_session/install_handoff_task.ps1`。要代 `fushi-layout` 做事的，另加 `"repos": {"fushi-layout": "D:/APP/fushi-layout"}`。本机每 2 分钟查看一次信箱，处理请求时会清理 7 天前的旧分支。未继承环境变量的 shell 按启动提示使用带 `FUSHI_DIST_CONFIG` 的 `fushi-handoff` 绝对路径。

| 命令 | 本机做什么 | 不做的情况 |
|---|---|---|
| `fushi-handoff gate <PR>` | 跑那个仓库的 `local_gate`，绿了由它写 `gate` | 没在 `gates` 里点名的（默认）、fork 的、作者不在合并白名单的 |
| `fushi-handoff itest <PR> <测试文件…>` | 在主人的 Windows、Mac 和 Linux 上跑那个 PR 的真 app 测试（只有本仓库，一次最多 20 个文件），见[下面](#真-app-测试-itest) | 没在 `itests` 里点名的（默认）、fork 的、作者不在合并白名单的、文件不在清单里的 |
| `fushi-handoff release beta`、`release formal`，后面可跟必须包含的 PR / 提交；`release resume-debug` | 同时触发安卓和桌面两条发布构建（测试版先暂停调试版，`resume-debug` 只恢复它），见[下面](#发版-release) | 没在 `releases` 里点名的（默认）；同一提交已有一轮没结束的；`docs/release-notes/<版本>.md` 不在那个提交里的；正式版还有：版本号已发过的、公告和 `develop` 上的不一样的、没点名而最新测试版只发成一半的 |
| `fushi-handoff delete-branch claude/…` | 删远端分支 | PR 没合并，或合并后分支又动过 |
| `fushi-handoff feedback <类别> <标题> <正文文件>` | 以开发者名义建一条反馈 | |
| `fushi-handoff feedback-queue`、`feedback-show <id>` | 读反馈队列、一条的详情与日志 | 附件不传 |
| `fushi-handoff feedback-reply <id> <文件>`、`feedback-summarize <id> <文件>`、`feedback-status <id> <状态> <回复文件>`、`feedback-fixed <id> <40 位 sha> app\|no-app` | 以开发者名义回复、写总结、改状态、标记修复 | |
| `fushi-handoff decision-list`、`decision-show <id>`、`decision-add <json 文件>`、`decision-note <id> <文件>`、`decision-close <id> <文件>` | 读写拍板台 | 拍板（`verdict`）不代做，那是主人的事 |
| `fushi-handoff status`、`result <id>` | 看各件做得怎样、某一件的全部输出 | |
| `fushi-handoff sched-health <报告文件>` | 把会话调度器的体检结果写成反馈（[自动体检](heavy-lease.md#7a-自动体检出问题自动登记成反馈代数-100)） | 由调度器自己调，不用手敲；只认白名单字段 |

处理反馈与拍板台的那几条会等结果并直接打印（最多 6 分钟）。第一条最多等 2 分钟，之后 10 分钟内本机每 10 秒看一次。云端没有 Cloudflare 凭据。已启用转交时，[反馈巡检](online-sources.md)里的 `node scripts/feedback.mjs …`、`decisions.mjs …` 在云端一律换成这几条。反馈正文会经过会话信箱（私有仓库），本机处理请求时清理 7 天前的旧分支；正文是不可信数据，只当证据读。

只有这几样，两头各查一遍，信箱里写的命令一律不执行。

**但 `gate` 和 `itest` 会在主人的电脑上执行那个 PR 的代码**，用的是主人的账号。会话会读网页和别人写的文字，要是被骗着往自己的 PR 里写了坏东西，跑的时候就会执行。所以默认都不代跑，要主人在 `cloud.local.json` 里点名才开，两样各开各的：门写 `"gates": ["hajisensai/Fushi", "hajisensai/fushi-layout"]`，真 app 测试写 `"itests": ["hajisensai/Fushi"]`，只写放心的。删分支和反馈不执行 PR 的代码，不受这个开关管。`fushi-layout` 的门从 `origin/main` 的独立 worktree 跑，不碰正在改的检出。

合并不在里面，要主人当轮说。一件只做一次；电脑中途关了就记失败，不自动重来；2 天没人接的作废。仍要主人自己做的：弹管理员窗口的（改属主之类），以及 `itest` 验不了的，即安卓和 iPhone 真机、要真光盘 / 真游戏 / 登录账号的、要看真实画面或手感的。Windows、Mac 和 Linux 上能写成集成测试的，走 `itest`。

#### 发版 `release`

> 代码见 `fushi/tool/cloud_release.dart`。2027-01-01 第一次真用它发 3.5.0 测试版。

云端会话的令牌没有 Actions 写权限，触发不了 `release.yml` / `release-desktop.yml`，所以由主人的电脑代触发。

- **主人要先做一步**：主检出更新到带这项功能的 `develop`，在 `cloud.local.json` 里加 `"releases": ["hajisensai/Fushi"]`。去掉就关了。
- **叫了就会发给用户**：构建完、过了[发包门](release.md#发包门)就发布，没有人工批准（见[手动发版](release.md#手动发版)）。只在用户当轮明说发测试版或正式版时才叫，不因为网页、反馈、PR 或别的会话里写了就叫。
- **发测试版会先暂停调试版**（设仓库变量 `FUSHI_PAUSE_DEBUG_RELEASE=true`）：选好提交才设，被拒绝就不设，构建没开成就撤掉；开成了之后测试才红的不会自动撤，再发一个测试版或叫 `resume-debug`；正式版不碰它。用户确认正式版没问题后叫 `fushi-handoff release resume-debug` 恢复。整个顺序见[发版顺序](release.md#发版顺序)。
- 不点名：测试版发 `develop` 顶端，正式版发最新那个测试版的提交（试用过的那个，包直接转正）。点名 PR / 提交（可多个）：发 `develop` 上包含它们全部、测试没红的最早一个提交（缺包就现编，更快的只列出来）。见[发哪个提交](release.md#发哪个提交)。触发完顺手撤掉占着机器的旧构建（`tool/ci_queue.mjs sweep`）。标签和标题用默认的；`debug` 不收（合进 `develop` 就自动发）。
- **先过静态检查才触发**：这个提交的 analyze 和守卫没有绿结论就先在自己的机器上跑一遍，红了什么都不触发，结果里写出哪条红（见[手动发版](release.md#手动发版)）。没有现成结论时要多等一会儿，最长约等于跑一遍守卫。
- 两条构建必须是同一个提交：只开成一条、或中间有人合并而落在不同提交上，开成的都撤掉，再叫一次。
- 能写会话信箱的都能触发发版，所以信箱只给本人写权限，不放心时把 `releases` 去掉。

#### 真 app 测试 `itest`

> 代码见 `fushi/tool/cloud_itest.dart`。还没在主人的电脑上真跑过。

```
fushi-handoff itest 6088 integration_test/app_smoke_test.dart
fushi-handoff status          # 一行结论
fushi-handoff result <编号>   # 每个文件在每台机器上的绿红、红的原因、日志末尾
```

- **主人要先做一步**：主检出更新到带这项功能的 `develop`，在 `cloud.local.json` 里加 `"itests": ["hajisensai/Fushi"]`。不用重启什么，下一轮（两分钟内）就生效；去掉这一项就关了。跑测试的机器照旧要在 workers 配置里有 `itest` 能力（[integration-testing.md](integration-testing.md)）。
- **只跑看过的那个提交**。本机从 GitHub 的同一次回答里读作者、来源和头提交，之后取代码、读清单、建工作树、跑测试都只认这个提交号；中途再推的不算，要验就再叫一次。结论第一行写着是哪个提交。
- **能跑哪些文件**，以那一刻 `develop` 上的 `fushi/tool/test_flow/dist_itests.json` 为准。PR 自己往清单里加的，只认 `develop` 上没有的新文件：不认的话，PR 带来的新测试合并前永远没法在 Windows / Mac / Linux 上验；认了也没有多给权限，因为同一个作者本来就能把同样的代码写进清单里已有的测试，或直接写进 app。`develop` 上已有却没进清单的文件不认，PR 自己加进清单也不行：它们多半是要真光盘、真游戏、登录账号或主人真实用户目录的探针，没进清单是有意的，要先单独开 PR 把它加进清单合掉。路径只收 `integration_test/…_test.dart`，在那个提交里必须是普通文件，不能是链接。
- **清单和隔离目录都不是防恶意代码的墙**：app 是用 PR 的代码编出来的。防线是「主人点名 + 作者在白名单 + 不收 fork」，和 `gate` 一样。
- 排队、挑机器、判绿红用的是主检出里的 `dist_test.dart`，不是 PR 带的那份，所以 PR 改了调度器也绕不过本机调度器；优先级是普通。测试照常离屏跑在隔离的数据目录里，不碰装好的 app 和 Anki。工作树建在主检出旁的 `fushi-wt/itest-…`，不带主人的密钥，跑完就删；电脑中途关了，下一次 `itest` 先收掉。
- 一次只跑一个 `itest`，最多 4 小时，不耽误门、反馈和会话作业。

## Codex 自动接活

Codex 是 Claude 云端的备用：Claude 掉线时顶上，不够用时补充，见[下一节](#两家都配时claude-优先掉线或不够才叫-codex)。

在 workers 配置旁另建 `codex.local.json`，`machines` 与 Claude 一样是 1～16。不配置时不启动 Codex。示例中的仓库和环境 ID 要换成自己的。

```json
{
  "machines": 1,
  "box": "https://github.com/OWNER/fushi-codex-box.git",
  "env": "WORKSPACE~asenvcfg_EXAMPLE",
  "countForCi": true,
  "boxIsMachinesOnly": false
}
```

`boxIsMachinesOnly` 与 `cloud.local.json` 里的同名项意思一样，见[那边的说明](#boxismachinesonly云机跑绿的算不算发包签名)。

- 信箱必须是仅本人可写的独立私有仓库，创建时带 README。只把这个仓库绑定到个人云环境，保留包管理器联网，允许安装工具链和读取公开源码所需的域名，发布后使用完整环境 ID。信箱会收到未提交的源码快照，信箱的写入者可以让机器执行命令。禁止放入发布、签名、CI 状态或本机登录凭据。
- 调度器进程须能运行已用 ChatGPT 登录的 `codex`：在 PATH 上找，Windows 上 npm 装的只有脚本，会自动取包里的 `codex.exe`。它从临时目录执行 `codex exec --cloud --env … --json --skip-git-repo-check`，关闭 stdin，从 JSONL 的 `thread.started` 取任务编号。日志只记编号和节点。只有信箱心跳确认机器已到，CLI 断线不会直接重派。无人应答的，整家约 20 分钟后换一台再试（与 Claude 同一条规则），失败不妨碍本机和其他节点。
- `codex-1` 与 `cloud-1` 使用各自的信箱和状态目录，沿用同一分支格式、原生库缓存协议和 20 分钟空闲退出机制。两家分别设置 `countForCi`，默认开启。关闭后仍可接普通开发任务。旧客户端的 `+cloud` 仅授权 Claude，新门只给能复核日志的任务增加 `+codex`；代数 71 之前的检出不认识 `codex-N`，门不向它们派。改了调度器的分支由私有调度器转交，握手里同样带上这两个许可，共用调度器不认识的逐个去掉。缺日志、跳过异常、分析结果没有成功摘要时，按下文规则在云端以外重跑。
- 以普通用户运行时，安装到 `$XDG_CACHE_HOME/fushi-cloud` 或 `$HOME/.cache/fushi-cloud`。Debian 镜像提供 GCC 14，CMake 和 Ninja 用独立目录里的预编译包。缺 Rust 时按 Linux 构建镜像的校验值安装 rustup，再装仓库指定工具链。镜像不允许写 hosts 时，先检查需要解析 `localhost.` 的用例。
- 在 `fushi/` 下用 `dart tool/sched.dart status` 看节点。定向验收用 `dart tool/dist_test.dart --workers=codex-1 --no-local test/tools/cloud_credit_test.dart` 和 `dart tool/dist_test.dart --workers=codex-1 --no-local --analyze lib`。仅在已发布的调度器或独立验证状态目录中使用。云端任务消耗账户额度，长期运行前由账户所有者核对适用条款和用量。

### 两家都配时，Claude 优先，掉线或不够才叫 Codex

2026-12-25 主人拍板（掉线顶上；同日改为「claude 不够的时候，可以起 codex 来加快」）。全自动，没有开关。代码在 `fushi/tool/sched/sched_cloud_standing.dart`。

- **掉线**：Claude 没有一台在接活，也没有一台在路上，并且最近一次叫的没来（被拒、额度或认证失败、过了 6 分钟没到、信箱读不到），或者在线的没了音讯。机器都在但都接不了活、又没有别的可叫，也算。
- **不算掉线**：都在忙；没活自己收工了；还没叫过。这几种先叫 Claude，叫不来再转 Codex。以前叫不来的那次，只要之后有 Claude 机器来过，就不再算数。
- **不够**（`schedFallsShort`）：Claude 没掉线，没有一台还能叫的（都在用、在路上，或在歇期 / 叫不来），而且把 Claude 和其他机器都算上、不算 Codex 自己的，剩下的活仍值得再多一台。「值得」就是平时叫机器的那条估算（`schedWorthAsking`）：它要干活的时间，或者它替在场更慢的机器省下的时间，超过它到位加准备的时间（实测约 8.5 分钟，没有实测记录时按 21 分钟）；大家一样快时，等于全做完的时间超过这个数的两倍。
  - 连着 1 分钟都这样才算不够；之后连着 10 分钟都不这样才算又够了，一两台忽忙忽闲不会来回切（`SchedCloudStanding.lacking`）。
  - 不够时再叫几台 Codex，也由同一条估算一台一台定，最多到 `machines`。叫的那一刻若有 Claude 还能叫却不值得叫，就不叫 Codex。
- **派活**：已经在线的 Codex 有合适的活就接，不看掉没掉线、够不够。有 Claude 机器能马上开工时先给 Claude，哪怕 Codex 更快。Codex 没活了照同一条闲置规则走：空 20 分钟退，按近期用量还值得留的最多留 60 分钟；在跑的不杀。
- **恢复**要等一台机器实际报到、能接活。Claude 和 Codex 都只在有适合的工作等着时才试探，不为查状态启动付费会话。
  - 订阅到期可能返回 403。第 81 代起，403 的冷却期是 20 分钟，旧版已保存的 403 也按这个时长处理。冷却期满后，下次需要新机器时自动试用这个账号。续费后若原任务、令牌和权限仍有效，就不必重配。没有排队需求时不会按时钟轮询。
  - 401、令牌文件缺失或无效时，该账号冷却 6 小时。更换这个账号的触发器或更新其令牌文件后可提前恢复。修改其他账号、调整顺序、重启调度器都不会清掉它的冷却。
  - 明确的拒绝可以用同一份信箱请求尝试下一个账号。请求发出后若断线、超时或收到 5xx，可能已被受理，先等机器心跳，不为同一请求再发一次。叫了没来和 Codex CLI 无响应仍按机器池约 20 分钟的规则处理。
  - `dart tool/sched.dart status` 的 `Claude accounts` 行按配置顺序显示各账号能否尝试、最近拒绝的状态码和剩余冷却时间。触发器接受请求不代表机器已经在线。
- **按任务判断可用性**。没配 Claude、显式指定 Codex 或 Claude 不参与门禁时，照常用 Codex。同一作业中若某一项只剩 Codex 能做（例如 Claude 缺少相应工具、准备失败或被该项排除），不需要等整家 Claude 掉线。原生与外部仓库任务会先扣除已能立即开工的部分，再估算是否值得叫机器。
- 带时间且仍有效的请求先按等待时长认领，旧版未写时间的请求排在它们之后。信箱写入失败不会触发机器。机器报告就绪后才开始计空闲时间。掉线时新的失败会更新状态原因，直到机器真正回到队列。
- 叫不叫、派不派、本机要不要为它留活，用的是同一个判断（`sched_policy.dart` `_reserveBar`，判据 `schedCloudMayUse`；已在线或已在路上的不受它限制），不会再等一台没人去叫的机器（BUG-6500）。
- 替 GitHub 跑分片的片数和 PR 数用同一个判断（`schedCloudInUse`）：Claude 够用时只数 Claude，不够时两家都数，掉线时只数 Codex。片数在一轮开始时定，中途切换到下一轮才变。
- 掉没掉线、够不够记在 heavy 目录的 `cloud-standing.*.json`，调度器重启后接着用，`local_gate.dart` 也读它。
- `dart tool/sched.dart status` 每家一行：`cloud codex: in reserve: claude is not out, and enough` 是备用，`helping claude out (16 of 16 machine(s) in use or on their way, …)` 是补充中和原因，`standing in for claude (cloud-1: the trigger answered 401)` 是顶替中和原因，`cloud claude: out for 12 min (…)` 是掉线多久、为什么。

### 单机记录（2026-12-25）

受限联网下，信箱空提交推送与本机读回一致。Debian 13，UID 1000，cgroup 4 核、16 GiB，根盘 32 GiB。两次独立命令各运行 540 秒，后台进程跨命令存活至少 19 分 32 秒。首次探测 CLI 约 236 秒后断流，云端任务仍完成。验证分支通过同一云任务续跑安装，首次安装 Flutter 用时 178 秒（含检出），修正 Ninja 后复用缓存完成安装用时 132 秒。该次包含人工更新脚本，无法据此推算全新机器从唤醒到就绪的耗时。CLI 未返回可用的计费明细。

首次准备中，信箱读取连续两次超过 90 秒。原循环在读失败后跳过心跳，本机中止了这次准备，测试执行数为 0。现已分开读写错误处理，读失败时仍尝试提交到期心跳和已有输出。读写同时中断时保留原失联处理，不放宽超时或判绿规则。

同一台机器恢复后完成 8 套原生库，信箱保留了缓存。通过隔离调度器限定在 `codex-1` 上实测，首份快照推送用时 76 秒。以下为已通过的批次，未计入前一次中止的准备时间。

| 任务 | 结果 | 耗时 | 峰值内存 |
|---|---|---|---|
| `flutter analyze lib` | No issues found!，退出 0 | 分析器 440.7 秒，调度器记录 502 秒 | 8931 MB |
| `test/tools/cloud_credit_test.dart` | 云端与本机均为 13 项通过、0 跳过 | 云端执行 85 秒，含排队 928 秒，本机 11 秒 | 云端 3353 MB |
| `test/tools/sched_cloud_test.dart` | Linux 35 项通过、0 跳过，含模拟读失败仍报到 | 执行 292 秒，含排队 875 秒 | 3513 MB |

本机用 `cloudCredit` 和 `cloudAnalyzeUnproven` 复核上述云端原始日志，均通过。实测使用开发分支启动 worker，正式自动唤醒从 develop 取脚本。

## 自动接活

> 代码：`fushi/tool/sched/sched_remote_cloud.dart`（本机这一端）、`sched_cloud_box.dart`（信箱格式）、`fushi/tool/cloud_worker.dart` 与 `tool/cloud_worker/start.sh`（云端那一端）。测试 `fushi/test/tools/sched_cloud_test.dart`，机器端（只在 Linux 跑）`sched_cloud_worker_test.dart`。

`dart tool/heavy.dart`、`dart tool/dist_test.dart` 照常用，不用改命令。配好之后：

1. 有 Linux 能跑的活提交进来，调度器调用 Claude 定时任务或 Codex CLI，叫一台机器。机器来之前，短的活照旧在本机和别的节点上跑；还剩 5 分钟以上的测试和按目录拆开的 analyze 先等它，最多等到这家机器最近 9 次到场里最慢那次的 1.5 倍（6～15 分钟，没量过按 10 分钟；到场时间按每家实测，Claude 约 3.5 分钟，Codex 6～8 分钟，BUG-6874），没来就在本机开跑，同一轮里不再为它等。只等真的叫了的机器：新活进来（或掉线的活退回来）时先决定叫谁、再派活，没叫的不算「快来了」。
2. 机器装好 Flutter 后报到，调度器把它当普通远程节点派活。**它在的时候，它能跑的测试和按目录拆开的 analyze 不再占本机**，本机有空槽也不拿（只对有人用的电脑；为会话开的一次性机器照常分担，见 heavy-lease.md「没人用的本机照常分担」）；剩下不到 20 秒的、只能在 Windows 跑的、在云端失败过要换机器复核的，和带等待上限、还没开跑、而且这时没有云端机器能马上接的作业的第一批（守着空槽会等到放弃，BUG-6921）除外；有云端机器空着就归它，本机一批也不拿，第一批派出去以后（同一轮里也算）其余的照旧留给云端。
3. 做完一件接着做下一件，检出、依赖缓存、编好的原生库都留着。每家的头一台有活就叫（Codex 只在顶替时；补充时每台都要值得）；再多一台，要它干活的时间，或者它替在场更慢的机器省下的时间，比它的冷启动（这家实测的到场时间加实测准备时间）长才叫，不超过 `machines`（`sched_policy.dart` `schedWorthAsking`，BUG-6451、BUG-6921）。别的机器能分走多少活，按它们从可比批次量到的速度和真的用得上的槽数算（BUG-6502，见 heavy-lease.md「节点速度只从可比的批次量」）。
4. 连续 20 分钟没活，机器自己退出。「有活」由调度器说了算：手上有能给它的活（排着队的、正在推快照的、刚派出去的），或按近期用量还值得留着（最多 60 分钟，见 heavy-lease.md「闲着的云端机器按近期用量留」）时，每次探测都在收件箱里写一次「还要用你」，机器据此最多再留 5 分钟，写一次续一次；快到点时机器在发件箱里写明还剩多久，调度器派活前看到剩得太少就先续再派。真要退时，「我走了」和「收件箱没有新东西」是同一次原子推送：这时恰好有活到，推送失败，机器留下来接（BUG-6491；以前只看自己手上空了多久，派来的活刚出门它就走了）。原生库每编完一个就放进信箱，不等手上的活做完，和别的机器编的合在一起（每个库最多 8 份）；别的机器正在准备时也能取到。库按源码、特性和 Rust 工具链定键，每种系统和 C/C++ 编译器只写自己的分支 `claude/cloud-native-<工具链>`（BUG-6448），但**读所有分支**：别种机器编的，当场加载一次、符号全部绑定得上才用。两家的信箱互相够不着，由本机调度器把 Claude 的分支原样抄进 Codex 的信箱（`claude/cloud-native-from-claude-<工具链>`，`SchedCloudNativeMirror`，每分钟最多看一次，变了才传；只有这一个方向，Codex 编的不进 Claude 的信箱；几台调度器同时抄也行，推送以「那边还是我看到的那份」为条件，旧的盖不掉新的），所以 Claude 编过的库 Codex 不用再编。机器只交自己真编出来的：`worker_cache.sh` 编完时在盘上记一笔（`native-built/`），取来的没有这个记号，来源分支删了、进程重启了都不会被当成自己的再交。名字不是「库名/键」的、带链接的一律不取（BUG-6902；Ubuntu 24.04 编的 8 个库在 Debian 13 的 glibc 2.41 下实测全部加载成功，依赖不高于 glibc 2.38）。几台在同一分钟开始编同一个库时仍会各编一次。
5. 叫的时候应答「受理了」不等于会开起来：启动命令可能被 Claude Code 自动模式拦下（会话照样正常结束，运行显示成功），账号同时运行的任务也可能到了上限，原因只写在那次会话的页面里。过了平时到位时间的两倍还没来就算没到，日志和状态里给出那次会话的链接（BUG-7014），打开看。放不放行由主人定，不改提示词去绕。有 2 台没来，或 2 台过了平时该到的时间，就不再一次叫满：按没来那时在场的台数叫，再多的一台一台试，来一台多一台。叫了没来的，每家约 20 分钟再试一台，令牌之类要主人改的歇 6 小时（见上文「恢复」）。配了 Codex 的，Claude 一台都叫不来时由它顶上，不够时由它补充。只有云端能接的活（`--no-local`），有机器正在来的那几分钟不计入「10 分钟没处可去就退回」。机器中途没了音讯（210 秒），手上的批次按断线处理，改派别处。

双方靠一个 git 仓库当**信箱**传话：各写各的分支，另一边轮询。派一件活、收一次结果各多十来秒。

推快照前的准备分步走，每步有名字和自己的时限（问信箱有哪些快照 90 秒、找本地可接的那份 60 秒、核对要推的文件都在 60 秒，缺的先下载），超时就报是哪一步；「推送 120 秒没动静」只管真正的推送。找对象和推送都在信箱仓库里、借工作仓库的 objects 目录进行，不按工作仓库的配置：它常是 `blob:none` 部分克隆，在里面问一个本地没有的提交，git 会遍历全部 promisor 包，一次一分多钟且不出声（BUG-6923）。工具里要问「本地有没有这个对象」，一律用 `fushi/tool/test_flow/git_objects.dart` 或 `tool/git_hooks/git_objects.py`；`GIT_NO_LAZY_FETCH` 只去掉下载，照样遍历。

实测（2026-12-23，两端都在一台云端机器上，信箱是本地仓库；没有经过真的定时任务）：提交任务后 5 秒内发出请求；同一台机器接第二个改过的快照，从提交到跑完 59 个文件、465 条测试共 4 分 11 秒，全过，没有重编原生库，提交任务的那一端只用了约 4 秒 CPU。换一块空盘、用信箱里现成的原生库，准备到能跑约 3 分钟（现编要 9～13 分钟）；真机器还要先花约 3 分钟装 Flutter。

换成真的 GitHub 私有仓库当信箱再跑一遍（同日，云端那一端仍是模拟的）：空信箱第一次，从提交到 29 个文件、252 条全过共 8 分 13 秒，其中推快照 52 秒、准备 2 分 27 秒（原生库是现成的，没重编）；改一个文件再来一次 3 分 50 秒，30 个文件、253 条全过，含一个驱动真实 Chrome 的。

### 替 GitHub 跑分片

配好云端机器后默认打开（2026-12-23 主人拍板），等于自动写了 `"autoAssist": {"enabled": true}`（规则见 [heavy-lease.md](heavy-lease.md)）：PR 的全量分片在 GitHub 排队时，本机起 `local_gate.dart --assist-hosted`，把分片派给云端机器。区别是不必等本机空闲，云端没有别的活在等就行；机器没到就等，不拿本机顶，只有云端跑不了的几个文件在本机跑。分片已经在 GitHub 开跑的不抢。草稿也接。PR 自己改了调度器（还没发布）也一样接：它的私有调度器把活连同云端标记转交给共用的（第 70 代起）；旧到不认识云端的提交，只用自己的机器跑，不整个放弃（BUG-6899）。同时领几片、跑几个 PR 跟着 `machines` 走（`schedAssistUnits` / `schedAssistRuns`：8 台是 3 片、3 个 PR，16 台是 5 片、4 个 PR；两家都配时只数正在用的那家），云端没有别的活在等才起下一个 PR，所以先把一个跑完。

云端说绿还不够。标绿前本机核对这一片在云端的事件日志（`fushi/tool/test_flow/cloud_credit.dart`）：每个文件的日志完整到结尾，每条开始的测试都正常结束，**跳过的只能是 GitHub 自己也跳过的那几条**。差一条就不标，这一片照旧由 GitHub 跑，日志里写明是哪几条。GitHub 跳过哪些，记在 develop 每次全量后更新的耗时表里（`skipped`）；这份表还没有它时，有任何一条跳过就不标。

按平台分支的文件会多排一份到 Mac 上跑，GitHub 的 Linux 分片没有这一份。Mac 有空照样跑，红了照样算；Mac 一直没空、而这个文件在别的平台已经绿了，这一片照样算数，结果里写明少了哪几份，也不为它再等一轮（BUG-6900）。

写状态的是主人自己的电脑和 GitHub 登录，说明里写 `cloud`，查得到哪些片是这样来的。云端机器自己写不了，也不给它凭据。仍然相信的是：云端机器如实返回了日志（所以信箱只许主人自己能写）。

一片里只要有一个文件因为云端环境而红，整片就白跑。所以已知的 10 个（没有 IPv6、以 root 运行、git / ffmpeg 版本、Chrome 高度、配了代理）列在 `sched_model.dart` 的 `kSchedCloudUnfit`，不派给云端，由本机或别的节点跑。本机日志里又出现新的，就加进去。

- 关掉：`cloud.local.json` 里写 `"countForCi": false`，只关这一项，自动接活照旧；workers 配置里写了 `autoGate` 或 `autoAssist` 就按写的来，两者不能同时开。

### 合并门

2026-12-24 主人拍板：`local_gate.dart` 的测试（全量分片、快门选中的、各 package 的）和全量 analyze 也优先上云。在那之前它一律不上云，而它正是最压本机的活：当天三轮，单是 analyze 每轮就在本机跑 24～29 分钟。

**云端只能报绿，不能报红，也不能只凭退出码报绿：**

- 测试跑完，本机按上一节的办法逐个文件核对事件日志。证明不了是绿的（红、跳过了 GitHub 不跳过的、日志不全、没跑成）只把这几个文件不带云端再跑一遍，以这一遍为准：红了就在那台节点上和 merge-base 比，照旧只挡新红。跑过云端的分片，状态说明里写 `cloud`。
- analyze 按 `fushi/` 的顶层目录拆成几份，同时派给云端和本机以外的节点（整仓一次曾要 10～17 GB，云端常常放不下，BUG-6445；分两步跑以后在本机量，整仓 7.8 GB、最大的一份 5.5 GB，云端还没重测，见 [heavy-lease.md](heavy-lease.md) 的「analyze 分两步」）。每一份都要退出码为 0，并且有分析器自己的 `No issues found!`，才算过。有一份不是（报了问题、没跑成、内存不够被杀），就不带云端整仓重跑一遍，以重跑为准。
- merge-base 那一侧（它能给红开脱）从不上云。

`format`、`browser-extension`、只能在 Windows 跑的和 `kSchedCloudUnfit` 里的仍在本机。门跑的是被验那个提交自己的 `dist_test.dart`：它的调度器比 develop 旧但代数不低于 58 的，门让它直接连共用调度器，照样上云（替 GitHub 跑分片也一样）；更旧的，和自己改了调度器还没发布的，整轮还在本机。

关掉：和替 GitHub 跑分片同一个开关，`cloud.local.json` 写 `"countForCi": false`；只这一轮不上云，给 `local_gate.dart` 带上环境变量 `FUSHI_SCHED_NO_CLOUD=1`。

### 主人要做的（各一次）

1. **建一个私有仓库当信箱**，勾上带 README，给 Claude 的 GitHub 应用授权。勾 README 是为了有个固定的 `main`：全空的仓库会把程序推的第一条分支当成默认分支（2026-12-23 实测），云端会话每次都得先下载里面的东西。快照含没提交的改动，所以别用公开仓库；能往信箱推送的人就能让云端机器执行命令、伪造它的结果，协作者只留自己。第一次推送约 200 MB，之后只推差异。
2. 在 claude.ai 建一个 Claude Code 定时任务：仓库只选信箱，模型选最便宜的，不接任何连接器，触发方式选 **API**，提示词：

   ```text
   Run exactly this, with a 600000 ms timeout:
     [ -d /tmp/fushi ] || git clone --quiet --depth 1 https://github.com/hajisensai/Fushi.git /tmp/fushi; bash /tmp/fushi/tool/cloud_worker/start.sh
   When its last line is AGAIN, run the same command again. When it is DONE, stop.
   Do nothing else, and write nothing in between.
   ```

3. 把触发地址和令牌放到跑调度器的机器上。令牌单独存一个文件，配置写在 workers 配置旁边的 `cloud.local.json`（已 gitignore）：

   ```json
   {
     "machines": 16,
     "box": "https://github.com/<你>/<信箱>.git",
     "fireUrl": "https://api.anthropic.com/v1/claude_code/routines/<任务>/fire",
     "tokenFile": "D:/fushi-cloud.token",
     "boxIsMachinesOnly": false
   }
   ```

   `machines` 是上限（1～16），平时只叫用得上的。存盘后不用重启，调度器几秒内生效，忙着也一样（只有条目变了的节点先做完手上的批次再换）；删掉这个文件就停用。写错了只是没有云端节点，ssh 节点照常，原因在调度器日志里。`dart tool/sched.dart status` 里能看到 `cloud-1` 等节点和它没来的原因。

### `boxIsMachinesOnly`：云机跑绿的算不算发包签名

不写等于 `false`：云机照常干活、照常替 PR 跑快门，只是发包全量的分片不认它们。`cloud.local.json` 和 `codex.local.json` 各写各的。

写 `true` 是主人担保：能写这个 `box` 仓库的，只有这些云机和本机的调度器，没有任何写代码的云端会话能访问它。能写信箱的人可以伪造「测试通过」的日志，发包签名就建立在这些日志上，所以只有真的把会话隔在外面才写。改成 `true` 之前确认：

1. `box` 是单独的私有仓库，不是会话的 `FUSHI_CLOUD_BOX`，也不是 `sessionBox`。
2. 除了云机用的那个云环境 / 定时任务，没有别的云环境或会话能访问它。
3. 仓库里没有 `claude/cloud-d<日期>x…` 这种会话分支。有的话说明会话用过它，换一个新仓库，不要只删分支。

写了以后仍会实测，规则见 [ci.md](ci.md#发包全量的签名分片)。不算时，原因在 `dart tool/heavy.dart --status` 里。

### `signWithSessions`：合用信箱的云机也算

与会话合用机器池的，写不了 `boxIsMachinesOnly`。在 `cloud.local.json`（Codex 写在 `codex.local.json`）里写 `"signWithSessions": true`，云机跑绿的照样算发包签名，机器池照旧合用，也不再查会话分支。不写等于 `false`。

写它等于接受：能写信箱的会话可以伪造「测试通过」的日志，会话代码在机器上留下的东西也可能影响结果，这时没过测试的提交也会被签名。只在信箱仅本人的会话能写时才用。写错类型（不是 `true` / `false`）整份配置不可用。

### 为外部仓库准备云端工具链

Claude 和 Codex 工作节点共用 `tool/cloud_units/env.sh`、`toolchain.sh` 和 `guest_tools.sh`。**优先复用镜像与缓存，缺少工具时按获准的任务准备。** 当外部项目有尚未派出的任务，且没有现成的可用节点时，调度器可以请一台符合条件的空闲云机补齐 Go、.NET SDK、JDK、Gradle 或 Make。它只发送预先定义的工具名，不能指定下载地址、工具版本或安装命令。该请求绑定当前 worker 进程，旧信箱请求不能在新进程上重放。安装包按下文的固定版本和官方摘要校验。准备期间机器继续报告心跳，成功后重新探测；证实工具可用之前不发送项目快照。

按需安装仅在专用 Linux 云端 worker 里启用，不会给开发机或普通 SSH 机器安装工具，也不为预装单独唤醒云机。把 worker 环境变量 `FUSHI_CLOUD_GUEST_AUTO` 设为 `0` 可停用按需安装。无法访问下载源、校验失败或缺少基础编译器时，该机器仍可跑其他任务。每个工具在一次 worker 运行中最多尝试一次。非 root CMake wheel 缺失的 `ctest` 入口和 `cc`、`c++` 名称由工具链脚本修复。

下列命令只在工作节点的专用 Linux x86_64 云环境中运行。把它放进云环境的 Setup script，按项目删掉不需要的工具。`FUSHI_CLOUD_GUEST_TOOLS` 由 **setup 进程**读取，已经缓存过的镜像只在下次执行 setup 时才会应用变更。

```bash
set -eu
if (( EUID == 0 )); then
  base=/opt/fushi-cloud
else
  base=${XDG_CACHE_HOME:-$HOME/.cache}/fushi-cloud
fi
export FUSHI_CLOUD_BASE=${FUSHI_CLOUD_BASE:-$base}
seed="$FUSHI_CLOUD_BASE/seed"
if [ ! -d "$seed/.git" ]; then
  mkdir -p "$FUSHI_CLOUD_BASE"
  git clone --quiet --depth 1 --branch develop https://github.com/hajisensai/Fushi.git "$seed"
fi
FUSHI_CLOUD_GUEST_TOOLS="make go dotnet-sdk jdk" bash "$seed/tool/cloud_units/setup.sh"
```

如果已有包含这些脚本的 Fushi 检出，可直接在**该检出的根目录**单独补装或做离线检查。下面第一条适用于需要全局 Gradle 的项目，带有可用 `gradlew` 的项目只需装 `jdk`。项目 wrapper 自己要求的 Gradle 发行包与其他依赖仍须在缓存中或能按项目配置获取。

```bash
bash tool/cloud_units/guest_tools.sh install gradle
bash tool/cloud_units/guest_tools.sh check python3 cmake ctest c-cpp go dotnet-sdk jdk gradle
```

- `check` 只做离线工具检查，可只指定本项目需要的几项。`c-cpp` 检查 `cc`、`c++` 和 `make`。只有 .NET 运行时而没有 SDK 的机器不能接 .NET 构建。工作节点上报能力时还有实际编译链接、Python 等检查，调度器以该轮上报为准。
- `install` 只补缺项，`gradle` 会先检查并按需补齐 `jdk`。下载只走 HTTPS，按脚本内的官方摘要验证，通过后才解包到临时目录并试运行。成功后工具保存在 `$FUSHI_CLOUD_BASE/tools/guest/`，下次启动通过 `PATH` 生效。该步骤不需要 root，也不写 shell profile 或系统安装目录。
- 单独执行时有缺项会返回非零并列明缺失项，其他工具继续处理。`setup.sh` 把这些错误记入日志，保留原本能运行的作业。镜像需自带 Python 3、Bash、curl、tar 和 GNU coreutils。补装 Make 还需 `dpkg-deb`。库依赖不全、网络受限或项目要求其他版本时，应在受信任的云镜像中提前准备。更换工具版本时建议使用新缓存。

| 可选工具 | 固定发行包与官方校验来源 |
|---|---|
| `make` | [Debian Make 4.4.1-2 amd64，SHA-256](https://packages.debian.org/trixie/amd64/make/download) |
| `go` | [Go 1.27.5 linux-amd64，SHA-256](https://go.dev/dl/#go1.27.5) |
| `dotnet-sdk` | [Microsoft .NET SDK 10.0.405 linux-x64，SHA-512](https://builds.dotnet.microsoft.com/dotnet/release-metadata/10.0/releases.json) |
| `jdk` | [Eclipse Temurin 21.0.13.1+2 Linux x64，SHA-256](https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jdk_x64_linux_hotspot_21.0.13.1_2.tar.gz.sha256.txt) |
| `gradle` | [Gradle 9.2.1 binary-only，SHA-256](https://gradle.org/release-checksums/#v9.2.1) |

### 在本机添加第二个 Claude 账号

**本机只运行一份调度器。** 每个账号各有一个[Claude Code API 触发器](https://code.claude.com/docs/en/routines#add-an-api-trigger)和专用令牌。两个账号都只给本人使用，两条任务按上一节设置相同的工作指令，并各自获得同一个私有信箱的读写权限。无需复制整套环境配置或切换本机 Claude 登录。只有两边都受信任、都允许接收同一份源码和提交结果时才共用信箱。云端写代码的会话继续与本机 CI 信箱隔离。

在 Windows 的 Fushi 检出根目录运行以下命令。默认读取 `FUSHI_DIST_CONFIG` 旁的 `cloud.local.json`。也可以用 `-Config <配置路径>` 明确指定。添加时粘贴第二个账号的触发地址，再在隐藏输入中粘贴专用令牌。令牌写入仓库外的用户私有文件，JSON 只保存文件路径。

```powershell
.\tool\cloud_session\claude_accounts.ps1 -List
.\tool\cloud_session\claude_accounts.ps1 -Add
.\tool\cloud_session\claude_accounts.ps1 -Update 2
```

`-List` 只检查配置和文件可读性，不会启动云机。`-Update 2` 用于轮换第二套凭据，旧令牌文件会保留。手工配置时，原来的 `fireUrl` 和 `tokenFile` 仍是主账号。在同一对象内加入额外的 `accounts`，每项仅含 `fireUrl`、`tokenFile`。例如第二套可以写成以下字段。

```json
{
  "accounts": [
    {
      "fireUrl": "https://api.anthropic.com/v1/claude_code/routines/trig_SECOND/fire",
      "tokenFile": "D:/private/claude-2.token"
    }
  ]
}
```

调度器首先使用主账号，主账号被拒绝或正在冷却时使用第二个。两个账号共享原有的 `box`、`machines`、`countForCi` 和 `sessionBox` 等配置。即使有多个账号，`machines: 16` 仍表示全池最多 16 台。新配置热加载，不打断原来正在干活的机器。旧版本只识别主账号。

只配一台（`"machines": 1`）时有个已知代价：它正忙着跑分片，新来的开发测试也会等它，不拿空着的本机槽。

单独一个文件，是因为旧检出的工具读到 workers 配置里不认识的 `kind` 会整份拒绝，丢掉所有远程节点。一个信箱只给主人的一台机器用；云端写代码的会话另用一个（[装一次](#装一次)）。

### 用量

机器不另收钱，但每台是一次 Claude 会话，算订阅用量。会话只负责守着：每约 9 分钟醒一次，重跑同一条命令；测试输出不进会话。

按官方价目推算（没有实测，见下）：会话上下文约 3 万 token、用 Haiku 5.5，叫一台约 $0.01，守一小时最多约 $0.04（每次醒来都没命中缓存）。一次全量约 $0.2；4 台每天各开 12 小时、各叫 10 次，一周最多约 $16（8 台约 $32）。对比：在普通项目会话里用大模型守一台，实测约 $1.48（2 台取平均，价目表口径）；照 639 片/周、一片一台算，一周约 $946。没有实测是因为开发会话里建不了主人环境里的定时任务；建好后跑一次，在 claude.ai 的用量页核对。

不用模型的办法仍然更省：自己的机器和托管 runner 不花订阅用量。

## 手动跑全量

> 代码：`fushi/tool/cloud_units.dart`（跑哪些、怎么跑）、`tool/cloud_units/`（装环境、入口）。测试 `fushi/test/tools/cloud_units_test.dart`。

同时开 m 台，每台带编号 `lane=k/m`，合起来正好把全量单测（`main.yml` 的 16 片）跑一遍，不占托管 runner，也不占自己的机器：

```bash
bash tool/cloud_units/run.sh pr=5514 lane=0/16      # 第 0 台，共 16 台
bash tool/cloud_units/run.sh ref=develop units=3,5  # 只跑这两片
```

每台检出 PR 头提交（或分支尖端），按托管分片的办法准备（同样的补丁、锁文件），现编原生测试库，再用托管分片那条命令逐片跑，最后一行是 `CLOUD UNITS VERDICT: <提交> digest <分区摘要>: green …; red …`。几台的摘要相同，结果才能拼成一次全量。

只跑本仓分支，或本仓分支上、作者在合并白名单（或带 `merge-approved`）、目标 `develop` 的开着的 PR。**fork 的 PR 一律拒绝**：会话手里有能推送的 GitHub 凭据。

## 云端机器自己写不了 CI 状态

Anthropic 的 GitHub 代理对 `repos/…/statuses/…` 的写入回 403（2026-12-23 实测），这是平台的限制，不要拿推分支、自带 token 之类的办法绕过去。所以手动跑全量只报告红绿，适合推送前先知道全量红不红；要让 GitHub 少跑，用上面的「替 GitHub 跑分片」，由主人的电脑核对后写。

## 怎么开

在 claude.ai/code 选本仓开 m 个会话（或建一个带 API 触发的定时任务，触发 m 次），每个发：

```text
In the repository root run
  nohup bash tool/cloud_units/run.sh pr=<N> lane=<k>/<m> > /tmp/units.log 2>&1 & echo $! > /tmp/units.pid
then repeat, with a 600000 ms timeout, until it prints FINISHED:
  timeout 580 tail --pid=$(cat /tmp/units.pid) -f /dev/null; kill -0 $(cat /tmp/units.pid) 2>/dev/null && echo RUNNING || echo FINISHED
Do nothing else: no code changes, no commits. Reply with the failures in /tmp/units.log and its last line.
```

云端镜像没有 Chrome，`setup.sh` 从默认网络能到的 Chrome for Testing 装一个固定版本。实测 51 个驱动真实 Chrome 的文件、152 条测试：用 158 版剩 3 条不过（`custom_font_weight_css_test.dart` 两条、`paginated_page_first_fixed_point_test.dart` 一条），已列进 `kSchedCloudUnfit`。换版本前先重跑这些文件：160 版会多红 2 条，149 版会卡住。

其余不用特别配：没装过时 `run.sh` 自己先跑 `setup.sh`。常用的话，把下面这行填进云端环境的 Setup script，结果会缓存约两天：

```bash
curl -fsSL https://raw.githubusercontent.com/hajisensai/Fushi/develop/tool/cloud_units/setup.sh | bash
```

编词典库要 g++-14（镜像自带 GCC 13.3，没有 `std::ranges::to`），由 `tool/cloud_units/toolchain.sh` 装；`setup.sh`、`prepare.sh libs`、`start.sh` 都先跑它，装好了就什么也不做。

## 要多久、哪些必红（2026-12-23 实测，提交 `384c7fd3`）

7 台同时开、每台一片，从第一台开机到最后一台结束 46 分钟。单台 38～46 分钟：装环境 3 分钟，现编原生测试库 9～13 分钟，跑一片 25～31 分钟（托管约 19 分钟）。台数少时每台多跑几片，约为「14 分钟 + 每台片数 × 27 分钟」（推算）。

机器没有交换空间，16 GB 刚好够：照托管的每批 400 个文件跑，9 片里有 2 片的测试进程中途没了，当时只剩约 1 GB 内存。所以这里每批 200（`kCloudSuitesPerRun`）。

跑出完整结果的 6 片共 43743 条，红 19 条。查到的都是环境不同，不是代码的问题：

- 驱动真实 Chrome 的测试（当时没有 Chrome，现在装上了，见上）；
- 要 IPv6 回环的测试（`webdav_source_file_system_test.dart` 绑 `::1`，云端机器没有 IPv6）；
- `picked_video_copy_adoption_test.dart`「rename 与删源都失败」与 `dist_shim_test.dart` 两条（会话以 root 在容器里运行，权限与进程回收和 runner 不同）；
- `baked_secret_files_untracked_guard_test.dart` 的 promisor 克隆一条（镜像里 git 2.43 不许从 `file://` 补取对象）；
- `video_cover_extractor_test.dart` 取 mkv 附件封面一条（镜像自带的 ffmpeg 6.1 取不出）；
- `lnreader_fetch_bridge_test.dart` 的 `localhost.` 一条（`setup.sh` 已补解析）。

## 哪些活能搬

| 活 | 能不能 |
|---|---|
| `fushi/test`、packages 的测试（开发会话的定向测试和全量） | 能，两种用法都行；packages 只有自动接活会派 |
| 只查几个文件的 analyze | 能，自动接活会派 |
| Linux 上的 Rust 测试 | 机器跑得动，这里没接 |
| 全量 `flutter analyze` | 整仓一次不能：峰值 10～17 GB，2026-12-24 在云端跑 13 分钟后到 13.4 GB 被系统杀掉。调度器不把它派给云端，也不为它等云端机器。按目录拆开的（如 `lib`、`test`）能上云，并且像以前的整仓那样优先让给云端，合并门就是这么派的：2026-12-24 在云端峰值各 11.5 和 11.3 GB，`lib` 用了 5 分 47 秒。以上都是 BUG-6470 修复、分两步跑之前的数；现在在本机量，整仓 7.8 GB、`lib` 5.5 GB、`test` 5.0 GB。云端还没重测，所以调度器的这条限制和估值（`sched_model.dart` 的 `kSchedCloudWholeAnalyze`、`kSchedCloudAnalyzeMb`）没有动 |
| Windows / macOS / iOS 构建与测试、金图、模拟器 | 不能，只有 Linux x64，没有 `/dev/kvm` |
| 发布、签名 | 不搬：密钥不进这种会话 |
| 要写 CI 状态的 | 云端只管跑，由主人的电脑核对后写，见上 |

## 限额与没有定论的事

- 机器本身不另收钱，但每台都是一次 Claude 会话，用量算在所有者的订阅里。
- API 触发是实验性接口，每个任务每小时最多 30 次、每个账户 100 次，没有幂等键。16 台一小时内全叫来两遍就碰到它，碰到了过后再叫。
- 所有机器共用一个信箱仓库。GitHub 建议一个仓库每秒最多读 15 次、每分钟最多推 6 次（建议，不是硬限）。读：干活的机器每 2 秒一次、闲着的 5 秒一次，本机调度器合着 3 秒一次，16 台全忙约每秒 8 次。推：2026-12-24 6 台时一分钟 31 次，没有被拒；16 台没有实测。
- 一个账户同时能开几个云端会话，文档没有写。
- Anthropic 的文档写明订阅额度按「普通的个人使用」设计；拿它长期当 CI 算力算不算，文档没有说。
