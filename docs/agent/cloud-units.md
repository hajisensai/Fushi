# 在 Claude 云端机器上跑重活

Claude 云端会话是一次性 Linux 虚拟机（4 核、16 GB），外面连不进去。两种用法：

- **自动接活**：调度器把它当远程节点，有活就叫一台，叫来后连着做，闲了自己退；
- **手动跑全量**：开几台，各跑几片，只报告红绿。

两种都**不产生 commit status**，见「它不替代 CI」。

## 自动接活

> 代码：`fushi/tool/sched/sched_remote_cloud.dart`（本机这一端）、`sched_cloud_box.dart`（信箱格式）、`fushi/tool/cloud_worker.dart` 与 `tool/cloud_worker/start.sh`（云端那一端）。测试 `fushi/test/tools/sched_cloud_test.dart`。

`dart tool/heavy.dart`、`dart tool/dist_test.dart` 照常用，不用改命令。配好之后：

1. 有 Linux 能跑的活提交进来，调度器向主人的云端定时任务发一次请求，叫一台机器。机器来之前，活照旧在本机和别的节点上跑。
2. 机器装好 Flutter 后报到，调度器把它当普通远程节点派活。远程节点的时间比本机便宜（本机按两倍算），所以它在的时候优先用它。
3. 做完一件接着做下一件，检出、依赖缓存、编好的原生库都留着。等着的活每多约 20 分钟，才多叫一台，不超过 `machines`。
4. 连续 20 分钟没活，机器自己退出。编好的原生库会留在信箱里给下一台用。
5. 叫了 15 分钟没来就再叫，连着三次没来歇 6 小时。机器中途没了音讯（210 秒），手上的批次按断线处理，改派别处。

双方靠一个 git 仓库当**信箱**传话：各写各的分支，另一边轮询。派一件活、收一次结果各多十来秒。

实测（2026-12-23，两端都在一台云端机器上，信箱是本地仓库；没有经过真的定时任务和 GitHub）：提交任务后 5 秒内发出请求；同一台机器接第二个改过的快照，从提交到跑完 59 个文件、465 条测试共 4 分 11 秒，全过，没有重编原生库，提交任务的那一端只用了约 4 秒 CPU。换一块空盘、用信箱里现成的原生库，准备到能跑约 3 分钟（现编要 9～13 分钟）；真机器还要先花约 3 分钟装 Flutter。

**本地门的活不上云。** `local_gate.dart` 会用主人的凭据写提交状态，它起的一切都带 `FUSHI_SCHED_NO_CLOUD=1`，守护进程也只给明说可以的客户端用云端节点（旧检出的本地门没说，所以也不会）。要改这一条，先由仓库主人决定。

### 主人要做的（各一次）

1. **建一个私有的空仓库当信箱**，给 Claude 的 GitHub 应用授权。快照含没提交的改动，所以别用公开仓库；能往信箱推送的人就能让云端机器执行命令、伪造它的结果，协作者只留自己。第一次推送约 200 MB，之后只推差异。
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
     "machines": 2,
     "box": "https://github.com/<你>/<信箱>.git",
     "fireUrl": "https://api.anthropic.com/v1/claude_code/routines/<任务>/fire",
     "tokenFile": "D:/fushi-cloud.token"
   }
   ```

   存盘后不用重启，调度器几秒内生效；删掉这个文件就停用。`dart tool/sched.dart status` 里能看到 `cloud-1` 等节点和它没来的原因。

单独一个文件，是因为旧检出的工具读到 workers 配置里不认识的 `kind` 会整份拒绝，丢掉所有远程节点。一个信箱只给一台跑调度器的机器用。

### 用量

机器不另收钱，但每台是一次 Claude 会话，算订阅用量。会话只负责守着：每约 9 分钟醒一次，重跑同一条命令；测试输出不进会话。

按官方价目推算（没有实测，见下）：会话上下文约 3 万 token、用 Haiku 5.5，叫一台约 $0.01，守一小时最多约 $0.04（每次醒来都没命中缓存）。一次全量约 $0.2；4 台每天各开 12 小时、各叫 10 次，一周最多约 $16。对比：在普通项目会话里用大模型守一台，实测约 $1.48（2 台取平均，价目表口径）；照 639 片/周、一片一台算，一周约 $946。没有实测是因为开发会话里建不了主人环境里的定时任务；建好后跑一次，在 claude.ai 的用量页核对。

不用模型的办法仍然更省：自己的机器和托管 runner 不花订阅用量。

## 手动跑全量

> 代码：`fushi/tool/cloud_units.dart`（跑哪些、怎么跑）、`tool/cloud_units/`（装环境、入口）。测试 `fushi/test/tools/cloud_units_test.dart`。

同时开 m 台，每台带编号 `lane=k/m`，合起来正好把全量单测（`main.yml` 的 9 片）跑一遍，不占托管 runner，也不占自己的机器：

```bash
bash tool/cloud_units/run.sh pr=5514 lane=0/9       # 第 0 台，共 9 台
bash tool/cloud_units/run.sh ref=develop units=3,5  # 只跑这两片
```

每台检出 PR 头提交（或分支尖端），按托管分片的办法准备（同样的补丁、锁文件），现编原生测试库，再用托管分片那条命令逐片跑，最后一行是 `CLOUD UNITS VERDICT: <提交> digest <分区摘要>: green …; red …`。几台的摘要相同，结果才能拼成一次全量。

只跑本仓分支，或本仓分支上、作者在合并白名单（或带 `merge-approved`）、目标 `develop` 的开着的 PR。**fork 的 PR 一律拒绝**：会话手里有能推送的 GitHub 凭据。

## 它不替代 CI

**云端跑绿不会让托管分片少跑，也不算 `gate`。** 云端会话写不了 commit status：Anthropic 的 GitHub 代理对 `repos/…/statuses/…` 的写入回 403（2026-12-23 实测）。这是平台的限制，不要拿推分支、自带 token 之类的办法绕过去把分片标绿。手动跑全量适合这些时候：

- 推送前或排队时想先知道全量红不红；
- 自己的机器和 dist 节点忙，开发会话要跑全量。

托管队列要靠别的办法缩短，见 [heavy-lease.md](heavy-lease.md) 的 `autoAssist` 与 [ci.md](ci.md)。

## 怎么开

在 claude.ai/code 选本仓开 m 个会话（或建一个带 API 触发的定时任务，触发 m 次），每个发：

```text
In the repository root run
  nohup bash tool/cloud_units/run.sh pr=<N> lane=<k>/<m> > /tmp/units.log 2>&1 & echo $! > /tmp/units.pid
then repeat, with a 600000 ms timeout, until it prints FINISHED:
  timeout 580 tail --pid=$(cat /tmp/units.pid) -f /dev/null; kill -0 $(cat /tmp/units.pid) 2>/dev/null && echo RUNNING || echo FINISHED
Do nothing else: no code changes, no commits. Reply with the failures in /tmp/units.log and its last line.
```

云端镜像没有 Chrome，默认网络也下不到，驱动真实 Chrome 的那些测试在那里必红（最后一行会写明 `no Chrome here`）。要它们也能过，在云端环境的 Allowed domains 里加 `dl.google.com`，`setup.sh` 会装上（这一步没有实测过）。

其余不用特别配：没装过时 `run.sh` 自己先跑 `setup.sh`。常用的话，把下面这行填进云端环境的 Setup script，结果会缓存约两天：

```bash
curl -fsSL https://raw.githubusercontent.com/hajisensai/Fushi/develop/tool/cloud_units/setup.sh | bash
```

## 要多久、哪些必红（2026-12-23 实测，提交 `384c7fd3`）

7 台同时开、每台一片，从第一台开机到最后一台结束 46 分钟。单台 38～46 分钟：装环境 3 分钟，现编原生测试库 9～13 分钟，跑一片 25～31 分钟（托管约 19 分钟）。台数少时每台多跑几片，约为「14 分钟 + 每台片数 × 27 分钟」（推算）。

机器没有交换空间，16 GB 刚好够：照托管的每批 400 个文件跑，9 片里有 2 片的测试进程中途没了，当时只剩约 1 GB 内存。所以这里每批 200（`kCloudSuitesPerRun`）。

跑出完整结果的 6 片共 43743 条，红 19 条。查到的都是环境不同，不是代码的问题：

- 驱动真实 Chrome 的测试（没有 Chrome）；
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
| 全量 `flutter analyze` | 不搬：实测要 11～17 GB，超过这种机器的内存 |
| Windows / macOS / iOS 构建与测试、金图、模拟器 | 不能，只有 Linux x64，没有 `/dev/kvm` |
| 发布、签名 | 不搬：密钥不进这种会话 |
| 任何要写 CI 状态的 | 不能，见上 |

## 限额与没有定论的事

- 机器本身不另收钱，但每台都是一次 Claude 会话，用量算在所有者的订阅里。
- API 触发是实验性接口，每个任务每小时最多 30 次、每个账户 100 次，没有幂等键。
- Anthropic 的文档写明订阅额度按「普通的个人使用」设计；拿它长期当 CI 算力算不算，文档没有说。
