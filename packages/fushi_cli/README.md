# fushi_cli

Fushi 桌面客户端（Windows / macOS / Linux）的命令行。它不自己读写数据库，而是经
**本机控制通道**驱动正在运行的 Fushi app；app 没开时自动拉起并等它初始化完成。

桌面命令和 `fushi_server ctl` 共用编译期命令表与分发器。查看帮助无需启动应用或连接
服务器。服务端保留中英文帮助和 `--srs-profile`，离线开库命令仍由服务端入口处理。

新操作先在 [`lib/src/ops/specs/<域>_ops.dart`](lib/src/ops/specs/) 声明 `OpSpec`
（路径、method、带类型的参数表、风险），app 路由、服务端 admin 路由与操作目录都引用
这一个声明；服务端 admin 端点的声明在
[`admin_endpoints.dart`](../fushi_server/lib/src/admin/admin_endpoints.dart)。命令组
只用 `CtlCommandSpec(op:, call:)` 引用声明，只管 CLI 自己的东西：动词拼写、别名、帮助、
argv 到参数的转换与渲染，不写路径字面量。`build:` 自拼请求只留给还没迁到 `OpSpec` 的
旧域（例如复习库的数据命令），只减不增：桌面端由
`fushi/test/ops/op_catalog_ratchet_guard_test.dart` 记存量，服务端命令表由
`fushi_server/test/ctl_registry_test.dart` 判红（请求命中已登记端点却没经 op）。两端
必须不同的地方（选项名、有没有操作目录入口）写成 `CtlSurface` 上的数据，不在命令里按端
写分支。复习命令的共用部分在 [`srs_commands.dart`](lib/src/commands/srs_commands.dart)。
传输细节留在
[`CtlTransport`](lib/src/ctl_transport.dart) 的桌面、管理端和互联实现中。
[`CliOutcome`](lib/src/ctl_dispatch.dart) 统一将用法错误、无法连接、暂不可用或冲突、
未授权映射为退出码 64、69、75、77。

```
fushi_cli status            # app 是否在运行（不拉起；未运行退出码 69）
fushi_cli start             # 确保 app 在运行并就绪
fushi_cli open <路径|URL>   # 打开视频文件 / fushi:// 深链 / 卡片来源 URL
fushi_cli lookup <词>       # 弹出查词
fushi_cli quit              # 落库后退出 app（与关窗口同一条路径）
fushi_cli mcp               # MCP server（stdio）：让外部 AI 客户端调用操作目录
```

`fushi_cli mcp` 的配置与安全模型见 [`docs/mcp-external-ai.md`](../../docs/mcp-external-ai.md)：
默认关，需在 app 设置里打开并生成配对令牌（环境变量 `FUSHI_MCP_TOKEN`）；消息转给控制
通道的 `/mcp`，那里只认配对令牌、不认控制通道 token。

AI 代理做有声书、有声漫画、字幕这类多步任务，照 [`docs/ai/`](../../docs/ai/README.md) 的流程走；`fushi_cli guide [主题]` 直接输出同一份内容，不需要 app 在运行。

改 `docs/ai/`：

- 流程页固定按「必须遵守 → 停下来问用户 →（选做法）→ 做法 → 验收 → MCP 对照」写；硬规则和必须问用户的情况写进前两节，不要只埋在步骤里。
- 章节用名字互相引用，不编 A / B / C。标题里不用标点，GitHub 和官网生成的锚点才一致。
- 新增流程：加一个文件，在 `docs/ai/README.md` 的任务表里登记。
- 改完运行 `dart packages/fushi_cli/tool/gen_ai_guide.dart` 重新生成内置的那份。命令、结构、链接由 `test/ai_docs_commands_test.dart` 检查，内置的那份由 `test/ai_guide_test.dart` 检查。
- 官网 `fushi.moe/ai` 的页面由官网仓从这里同步，不在那边手改。

按域的命令（`fushi_cli <域> --help` 看子命令，`fushi_cli <域> <命令> --help` 看选项）：

| 域 | 覆盖 |
|---|---|
| `library` | 书架 / 媒体库条目 ls / get / rm、导入、打开到指定位置（`--chapter` / `--page` / `--at`）、改名、换封面、标记完成、重置进度、来源库增删改与扫描、最近打开 |
| `collection` / `tag` / `bookmark` / `favorite` | 合集（含播放列表）建删改与成员（成员数只计库页画得出来的成员）、手动定序 `collection order`、一键排序 `collection sort --by title\|imported\|ai`（`ai` = SP / OVA / 汉字卷号等规则判不出的成员交 AI 定位，`--dry-run` 只打印建议序）；标签、书签、收藏句管理与导出 |
| `reader` | 遥控当前打开的 EPUB / PDF / 漫画阅读器：状态、翻页、按章 / 页 / 百分比跳转 |
| `audiobook` / `ocr` | 有声书附着 / 替换音频与字幕、重新匹配、转录（含挂到已有书 `--into`）及任务；漫画整卷 OCR（`--force` / `--engine` / `--consent-upload`） |
| `dict` / `anki` | 词典管理、推荐词典与推荐包下载导入、改名与语言覆盖；Anki 制卡、待发队列（pending / send / retry / discard）、内置同步客户端登录与同步 |
| `config` / `module` / `profile` / `stats` / `keys` | 设置项读写与动作执行（`config get/set/run/reset`，列表型 `config items`；独立设置页的条目也在其中）、模块开关与排序、Profile 及媒体 / 语言绑定、学习统计、快捷键改绑 / 解绑 / 重置；页面背景图从文件导入（`config backdrop-image <路径> [--portrait] [--module <模块>]`） |
| `combo` | 组合设置：一份组合的逐项继承 / 单独设置与生效值（`combo show <id>`）、拆 / 恢复一项（`combo split\|restore <id> <节点>`）、作品的最终生效值与来源层（`combo work <作品键>`）、只对一部作品拆 / 恢复（`combo work-split\|work-restore <作品键> <节点>`）；都可撤销，复习库归属不在这里改 |
| `ai` / `models` / `voice` / `audiosrc` | LLM 提供商与功能指派、OCR / ASR / GPT-SoVITS 模型下载与删除及本机服务起停、TTS 声音与语速、查词音频来源 |
| `task` / `update` | 通用后台任务查询 / 等待 / 取消；检查更新、下载、安装 |
| `backup` / `sync` / `dl` / `sub` / `mediaserver` / `peer` / `storage` | 备份（含按书 / 视频）与恢复、云同步与差异逐条应用、下载中心（直接入队、目标库、字幕策略、执行设备、优先级、互联 host 上的任务）、视频下载订阅（列表 / 逐集历史 / 立即检查 / 启停 / 编辑规则 / 删除；新建走 `aidl`）、Jellyfin / Emby / Plex（含 Plex PIN 授权）、互联配对链接与吊销、存储占用与数据目录迁移 |
| `ext` / `source` / `discover` / `play` / `nav` / `aidl` | 扩展启停、源启停 / 置顶 / 偏好 / 筛选浏览、漫画章节与视频剧集下载任务、发现与一键获取、播放遥控、页面跳转、AI 下载会话（消歧 / 确认 / 取消） |
| `video` | 作品与刮削（含 `video confirm` 回答待确认候选）、播放器音量 / 音轨 / 主副字幕、字幕导入 / OCR / 转录 / 对轴、在线字幕立即补 / 手动搜 / 点名下载（`video sub-fetch` / `sub-search` / `sub-get`）、字幕固定选项与核对（`video sub-choices` / `sub-ask` / `sub-skip-search` / `sub-check`；没搜过现成字幕时拒绝识别）、字幕位置、着色器、制卡与暂存队列、片段导出、长任务、生成日语字幕（`video subtitle-gen` / `video subtitle-glossary`） |
| `tts` | 漫画有声：演出稿查看与改句 / 改角色、AI 看图标注、单句重生成、按角色批量重生成（`tts regenerate-character <key> <角色> [--kind] [--dry-run]`，排进制作队列）、按句换上本地音频（`tts replace <key> <行 id>=<音频路径>…` 或 `--map <映射 JSON>`，全有或全无，`--dry-run` 只预检；只改本机生成的成品）、整卷生成与取消、导入外部做好的成品清单（`tts import <key> <manifest.json>`，已有成品加 `--yes` 才替换） |
| `game`（仅 Windows） | 游戏库管理与刮削、启动 / 附着 / 停止、文本线程与当前台词、音轨与补录、分阶段能力状态、制卡、内嵌查词模式与截图校准、Hook Code 配置列出 / 导出 / 导入（`game hook-codes` / `hook-codes-export <路径> [--overwrite]` / `hook-codes-import <路径>`，导入可撤销） |
| `music` | 音乐库读取、刮削、来源、播放遥控；导入音频文件（`music import <路径>…`）、碟片（`disc-add` / `disc-rm --yes` / `disc-titles` / `disc-chapters --title …`）、歌词 / 元数据插件（`plugins` / `plugin-inspect` / `plugin-install --yes [--digest]` / `plugin-enable` / `plugin-disable` / `plugin-rm --yes`）、歌词导出到音频旁（`lyrics-export <uid> [--format ttml\|lrc] [--overwrite]`）、音频 CD 抓轨导入（`audio-cd [目录]` / `audio-cd-status` / `audio-cd-cancel`） |
| `srs` | 复习库读写；制卡历史导入复习库（`srs import-mined [--language <语言>...] [--since <时间>] [--until <时间>] [--source <来源>...] [--dry-run \| --yes]`，不带 `--yes` 先预览将导入条数，已导入的跳过）；看 / 改牌组的出卡顺序（`srs deck-order <牌组>`、`srs set-deck-order <牌组> --new-order frequencyWaiting`，可撤销） |
| `leaderboard` | 排行榜状态；恢复码导入（`leaderboard recovery-import --from-env <变量> [--consent]`，不带 `--from-env` 时从 stdin 读；AI 助手 / MCP 调用一律拒绝） |
| `debug` | 限时远程调试：本机窗口 `status` / `open --hours N` / `close`（只由用户本人开关，AI 调用一律拒绝；到点自动关）；看所连主机的日志 `host-status` / `host-logs [-f]`；本机当互联主机时看各设备推来的日志 `peers` / `peer-logs <id> [-f]` |

app 侧路由在 `fushi/lib/src/ops/ctl_*.dart`，CLI 侧命令在 `lib/src/commands/*_commands.dart`；
每条路由都调用 app 里 UI 按钮背后的同一个方法，不另写业务逻辑。破坏性操作（删除、恢复备份、覆盖）必须加
`--yes`：其中不能恢复的删除由操作声明的风险级派生（`OpSpec.irreversibleDelete`），在 `CtlCommandSpec.request`
一处判定，命令里不各自写，参数给了空串也按用法错误拒绝；能撤销的删除（移出合集、摘标签、清除已获取封面、删单个网页书签）不用加；需要用户同意的上传 / LLM 处理用显式参数（`--consent-upload` / `--consent-llm`）表态，不在 app 里弹框；
凭据只经 stdin 或环境变量传入。长任务立即返回任务 id，用对应的 `job` / `task get --wait` 查进度、`cancel` 取消，
进入写盘阶段后拒绝取消。多给的位置参数一律是用法错误（64），不会只处理前面的。

**新增 UI 操作必须同时接 ctl 路由与 CLI 命令**：`fushi/test/ops/ctl_cli_route_coverage_guard_test.dart`
双向钉死「每条路由都有 CLI 命令、每条 CLI 请求都落到路由」；设置页动作由
`fushi/test/settings/settings_cli_action_coverage_test.dart` 要求声明 CLI 入口。界面里的导入 / 导出 / 选文件流程（`pickAnd*` / `import*` / `export*`）由
`fushi/test/ops/ctl_ui_flow_cli_coverage_guard_test.dart` 盯住：没接路由的必须登记理由或待补 bug。

全局选项：`--json`（机器可读输出）、`--app <路径>`、`--timeout <秒>`（默认 90）、
`--no-launch`。

退出码与 `fushi_server ctl` 同一套 sysexits 约定：0 成功 / 1 app 拒绝或请求失败 /
11 批量写操作只做成了一部分（失败明细在输出里）/
64 用法错误 / 69 app 未运行、找不到或起不来 / 75 等待就绪超时（稍后重试；`ai ask`
的那句话没送进对话也是它）/ 76 app 的回复不合约定（缺字段、形状不对）/ 77 鉴权失败 /
78 控制通道目录解析不出。退出码只取 `lib/src/cli_output.dart` 的那张表。`--json` 时失败
（含用法错误）在 stdout 给 `{"ok":false,"exitCode":…,"error":…}`，原因同时写 stderr；
参数本身解析不出来时认不出 `--json`，只写 stderr。

批量写操作的回包在顶层标结论：`ok: false` = 一项都没做成；`partial: true` = 有成有败，这时
**不带 `ok: false`**（`ok` 可能是 `true` 或没有）；都没有 = 全部成功。脚本判断「全部成功」要
看退出码是不是 0，或 `ok != false && partial != true`，只看 `.ok` 会把部分失败当成功。退出码
11 由命令行按 `partial` 算出：旧版 `fushi_cli` 不认识它，连新版 app 时部分失败也退出 0，
命令行要和 app 一起更新。

## 控制通道

- app 启动时（`fushi/lib/main.dart` 的 `_startCtlServer`）在 `127.0.0.1` 随机端口开
  一个 HTTP 服务，每次启动新生成 token，把 `{port, token, pid}` 原子写到发现文件
  `endpoint.json`。请求一律 `Authorization: Bearer <token>`；带 `Origin` 头（网页
  fetch）的请求直接 403。
- 发现文件目录（两侧同一套解析，见 `lib/src/ctl_paths.dart`）：`FUSHI_CTL_DIR` >
  测试根 `<FUSHI_TEST_ROOT>/ctl` > Windows `%LOCALAPPDATA%\Fushi\ctl` / macOS
  `~/Library/Application Support/Fushi/ctl` / Linux `${XDG_STATE_HOME:-~/.local/state}/fushi/ctl`。
  POSIX 上目录 700、文件 600。
- 路由沿用 `fushi_server` 管理 API 的 `/api/admin/*` 形态：`GET /api/admin/status`；
  桌面独有动作在 `POST /api/admin/app/{open,lookup,quit}`。
- `open` 只认 argv / 单实例转交认的那组候选，并交给同一个出口落地，不另开打开路径。
- `FUSHI_CTL=off` 时 app 不开控制通道。

## 找 app

`--app` > `FUSHI_APP` > CLI 同级目录的 `fushi(.exe)` > 默认安装位置（Windows
`%LOCALAPPDATA%\Fushi\fushi.exe`，macOS `/Applications` 与 `~/Applications` 下的
`fushi.app`）。Windows 安装包把 `fushi_cli.exe` 放在 `fushi.exe` 旁边。

## 构建

```
dart compile exe packages/fushi_cli/bin/fushi_cli.dart -o fushi_cli.exe
```

纯 Dart、无原生资产，`dart compile exe` 即可（与 fushi_server 不同，不需要 `dart build cli`）。
