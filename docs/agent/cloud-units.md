# 在 Claude 云端机器上跑全量单测

> 代码：`fushi/tool/cloud_units.dart`（跑哪些、怎么跑）、`tool/cloud_units/`（装环境、入口）。测试 `fushi/test/tools/cloud_units_test.dart`。

## 用来做什么

Claude 云端会话是一次性 Linux 虚拟机（4 核、16 GB），外面连不进去，所以当不了 dist 节点（调度器靠 ssh 推活），只能开起来自己跑。同时开 m 台，每台带编号 `lane=k/m`，合起来正好把全量单测（`main.yml` 的 9 片）跑一遍，不占托管 runner，也不占自己的机器：

```bash
bash tool/cloud_units/run.sh pr=5514 lane=0/9       # 第 0 台，共 9 台
bash tool/cloud_units/run.sh ref=develop units=3,5  # 只跑这两片
```

每台检出 PR 头提交（或分支尖端），按托管分片的办法准备（同样的补丁、锁文件），现编原生测试库，再用托管分片那条命令逐片跑，最后一行是 `CLOUD UNITS VERDICT: <提交> digest <分区摘要>: green …; red …`。几台的摘要相同，结果才能拼成一次全量。

只跑本仓分支，或本仓分支上、作者在合并白名单（或带 `merge-approved`）、目标 `develop` 的开着的 PR。**fork 的 PR 一律拒绝**：会话手里有能推送的 GitHub 凭据。

## 它不替代 CI

**云端跑绿不会让托管分片少跑，也不算 `gate`。** 云端会话写不了 commit status：Anthropic 的 GitHub 代理对 `repos/…/statuses/…` 的写入回 403（2026-12-23 实测）。这是平台的限制，不要拿推分支、自带 token 之类的办法绕过去把分片标绿。所以它只适合这些时候：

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
| `fushi/test` 全量分片 | 能，就是这个 |
| packages 测试、Linux 上的 Rust 测试 | 机器跑得动，这里没接 |
| 全量 `flutter analyze` | 不搬：实测要 11～17 GB，超过这种机器的内存 |
| Windows / macOS / iOS 构建与测试、金图、模拟器 | 不能，只有 Linux x64，没有 `/dev/kvm` |
| 发布、签名 | 不搬：密钥不进这种会话 |
| 任何要写 CI 状态的 | 不能，见上 |

## 限额与没有定论的事

- 机器本身不另收钱，但每台都是一次 Claude 会话，用量算在所有者的订阅里。
- API 触发是实验性接口，每个任务每小时最多 30 次、每个账户 100 次，没有幂等键。
- Anthropic 的文档写明订阅额度按「普通的个人使用」设计；拿它长期当 CI 算力算不算，文档没有说。
