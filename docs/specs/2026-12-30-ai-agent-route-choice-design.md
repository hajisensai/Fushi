# AI 功能改由外部代理完成：选择机制

状态：待拍板（拍板台 `design-ai-route`、`design-ai-route-assist`、`design-ai-route-ocr`）。拍板前不写实现代码。

## 要解决的问题

用户用 Claude Code 这类代理经 `fushi_cli` 或 MCP 操作 Fushi 时，代理自己就能看图、改字、归类，不必再让 Fushi 调一次 AI 提供商、多付一次钱。想用 API 的人仍要能用。所以第一次用到某个 AI 功能时问一次，答案可以记住。

用户原话：「各种api都可以不经，并且第一次调用的时候让用户选择。 全、这个、本次 这种，这样想用api的用api不想用的不用」。

现在的缺口：

- PR 6019 的 `docs/ai/` 只用文字要求代理先问，程序不拦，也没有地方保存决定。
- 请求从 `AiChatClient` 发出，但它不知道自己在为哪个功能工作（`packages/fushi_engine/lib/ai/ai_chat_client.dart:399`）。功能到提供商的解析散在约 25 处，没有一个能统一拦的点。
- 操作声明里没有「会不会用 AI」这一项，新操作漏接时没有东西会报错。

## 用户看到的行为

1. 代理第一次触发某个 AI 功能时，操作不发请求，返回「需要用户选择」。代理去问用户两件事：用 API 还是代理自己做；这个决定管全部功能、只管这个功能、还是只管这一次。
2. 代理带着答案重试。「全部」和「这个功能」记下来，以后不再问；「这一次」不记。功能级决定优先于全部。
3. 设置里能看到、能改、能清掉。
4. 选 API 不等于同意上传或计费，`consentUpload` / `consentAi` 照旧单独确认。
5. 在 app 里点按钮，以及 app 自己的后台自动任务（自动整理、下载后识别作品等），行为不变。
6. app 内置的 AI 助手也不变：用户在那里说话就是在用 API。

人在终端里手敲 `fushi_cli` 时，程序分不出是人还是代理，所以同样会问：交互式终端直接在命令行里列选项；非交互时返回机器可读结果。

## 存储

- 偏好键 `ai_agent_routes`，值为 JSON：`{"_default":"agent","mangaAudio":"api"}`。键用 `AiFeature.storageKey`，值只有 `api` / `agent`，没有键就是没决定。
- 只存本机，与 `ai_feature_providers` 同列进不备份、不同步、不进 Profile 的名单（`fushi/lib/src/sync/sync_repository.dart:2985`）。
- 解析顺序：本次参数 > 功能级 > 全部 > 未决定。只写一处，放在 `packages/fushi_engine/lib/ai/ai_agent_route.dart`，由 `AiFeature` 派生。
- 服务端（`fushi_server`）用同一个解析器，决定存在服务端数据目录。

## 操作怎么声明

`OpSpec` 与旧的 `OpDescription` 都加一项 `aiUses`，每条写功能键和角色：

- `primary`：没有 AI 这个操作就没有意义，例如 `tts.manga.annotate`。
- `assist`：AI 只是顺带帮忙，没有它操作照样有结果，例如 `video.scrape.start`。

声明了 `aiUses` 的操作自动得到两个参数，不用各自手写：

| 参数 | 取值 |
|---|---|
| `aiRoute` | `api` / `agent` |
| `aiRouteScope` | `once`（默认）/ `feature` / `all` |

CLI 对应 `--ai-route`、`--ai-route-scope`。`fushi_cli` 包不依赖引擎，所以 `aiUses` 里写的是功能键字符串，由守卫核对它确实是 `AiFeature` 的键。

## 返回结构

`CtlFailure` 增加可选的 `details`（只增字段，旧客户端不受影响），HTTP 与 MCP 都带出。

没有决定时，HTTP 422，CLI 退出码新增 12（`kExitChoiceRequired`，加在 `cli_output.dart` 那张表里；76 已是 `kExitProtocol`）：

```json
{
  "error": "ai_route_required",
  "message": "这个操作会用到 AI，请先问用户",
  "details": {
    "op": "tts.manga.annotate",
    "features": [
      {
        "feature": "mangaAudio",
        "role": "primary",
        "sends": "页图和 OCR 文字",
        "provider": "Gemini",
        "estimatedRequests": 182,
        "agentPath": ["tts.manga.annotation.input", "tts.manga.annotation.submit"]
      }
    ],
    "routes": ["api", "agent"],
    "scopes": ["once", "feature", "all"],
    "retryWith": {"aiRoute": "<用户的选择>", "aiRouteScope": "<范围>"}
  }
}
```

- `provider` 为空表示还没指派，选 API 前要先去设置里配。
- `estimatedRequests` 算不出来时为空，不编数字。

已选「代理做」而操作的主要工作就是 AI 时，返回 `ai_route_agent`，同样带 `agentPath`，不发请求。

「代理不能替用户选」这一条，程序只能做到：没有答案就不执行、每次选择都记进操作记录（时间、来源、范围）、设置里可见可改。代理谎称用户选过，程序识别不了，CLI 和 MCP 都一样。MCP 下不可逆或标了强制确认的操作，原有的 app 内确认弹窗仍在。

## 拦在哪里

两层：

1. **入口**：`FushiOp.run` 在调实现之前按 `aiUses` 解析选择，未决定或选了代理就在这里返回。预计请求数由各操作提供估算函数。
2. **出口兜底**：`AiChatClient` 的构造参数加必填的 `feature`，编译器会逼每个调用点写明。发送前查当前调用上下文（`CtlCall.current` 已经用 zone 把调用带进异步续体，`packages/fushi_cli/lib/src/ctl_routes.dart`）：来自代理的调用、而这个功能没有拿到 API 许可，就抛错，不发请求。

`CtlCall` 增加来源 `origin`：`app`（界面与后台）、`assistant`（内置助手）、`mcp`、`cli`。现在的 `fromModel` 分不出内置助手和 MCP。只有后两种受选择机制约束。

测试连接（`settings.ai.provider.probe`）是用户点名要测某一家，不属于任何功能，单独放行。

## 每个功能的代理路径

`AiFeature` 现有 19 个。任务原文没有提到 `mediaLinks`、`musicVisualizerTheme`、`agent`，这里一并列入。

| 功能 | 会触发它的操作 | 代理路径 | 现状 |
|---|---|---|---|
| `mangaAudio` | `tts.manga.annotate` | 读页图、OCR 块、现有角色表；提交整份或部分页的角色表与逐句标注 | **要补** 读、写两条 |
| `mangaOcr` | `library.ocr.start`、`video.player.subtitle.ocr`（开了大模型重读时） | 见「漫画 OCR」一节 | 等拍板 |
| `subtitleProofread` | `video.subtitle.generate` | `--no-ai` 出稿，再读写字幕稿和专名表 | 专名表已有 `glossary.get` / `glossary.set`；字幕稿现在只能直接改文件，绕过校验且不能撤销，**要补** 读、写两条 |
| `audiobookCast` | 另一个会话在做 | 由该会话的读写命令提供 | 这里只接选择机制 |
| `libraryOrganize` | `library.organize.run`、`library.curate.run` | `library.map` + `library.changes.apply` | 已有 |
| `collectionOrder` | `library.collection.sort`（`by=ai`） | `library.collection.get` + `library.collection.order` | 已有 |
| `mediaLinks` | `links.infer`、`library.curate.links.infer`、`library.curate.run` | `links.candidates` + `links.add` / `links.accept` / `links.reject` | 已有 |
| `videoIdentify` | `video.scrape.start`、`library.curate.run`、`library.curate.scrape.retry` | `video.work.candidates` + `video.work.identify` | 已有 |
| `videoSearch` | 走补字幕服务自动挑选的操作，实现时逐条核对 | `video.subtitle.search` + `video.subtitle.download` | 已有 |
| `acquire` | `downloads.ai-session.*` | `video.discovery.search` / `resources` / `acquire`、`online.discovery.search` / `acquire` | 已有 |
| `srsTemplate` | 无 | 读写可视化布局与字段说明 | 现有 `srs.model.templates*` 只有 HTML 模板，**要补** 可视化布局 |
| `srsNoteField` | 无 | `srs note` + `srs set-field` | 已有 |
| `dictStyle` | 无 | 设置项 `lookup.custom_css`（规则表与 CSS） | 已有 |
| `lapisStyle` | 无 | 设置动作 `lapis_visual_editor`（CSS、区域、字段映射） | 已有 |
| `customTheme` | 无 | 设置里的自定义主题条目 | 已有 |
| `galgameTextProcess` | 无 | `game.textproc.get` / `set` | 已有；`pipeline` 声明成字符串数组，实际要对象数组，模型按声明填会出错，**要改声明** |
| `musicVisualizerTheme` | 无 | 读歌词与当前主题、写主题 | **要补** 读、写两条 |
| `cloudTranscription` | 目前没有操作会触发 | 代理处理不了音频，替代项是本机识别（`--no-ai`、`video.player.subtitle.transcribe`、`library.audiobook.transcribe`） | 登记「做不了」及理由 |
| `agent` | `fushi_cli ai ask`、服务端 AI 会话 | 代理自己就是助手，直接调操作 | 登记理由。用户明说要用内置助手时选 API |

「触发它的操作」为「无」的功能，今天只能在 app 界面里用 AI，不会弹选择；代理直接走读写入口即可。

新增写回操作的统一要求：

- 与 AI 结果走同一个解析和校验（`parseMangaRosterReply`、`parseMangaPageReply`、`parseAiLineReply` 等），不另写一套。
- 支持 `dryRun`，返回被丢弃的行和原因。
- 可撤销，进操作记录。
- 用 `OpSpec` 声明。

## 顺带用 AI 的操作（待拍板 `design-ai-route-assist`）

`video.scrape.start`、`library.curate.run`、`links.infer` 这类操作，AI 只是规则判不出来时的补充。用户选了「代理做」以后：

- **a（建议）**：照常跑规则部分，不发 AI 请求，结果里用 `aiSkipped` 列出跳过了哪个功能、代理接下来该用什么操作补上。
- **b**：整条拒绝，代理要加参数才能只跑规则部分。

任务原文写的是「明确拒绝」。但按 b，用户选一次「全部由代理做」，刮削和整理就都跑不起来了，而它们不用 AI 也能完成大部分工作。`primary` 操作两种方案下都是拒绝。

## 漫画 OCR（待拍板 `design-ai-route-ocr`）

`feature-blacklist.md` 里「漫画 OCR 文本手动校订」是永远不做：在漫画里逐处手改已识别文字，并在重识别时保护。让代理提交重读结果与它接近。

- **a（建议）**：只允许提交本机标为低置信的文字块；走 `parseMangaAiOcrReply` 同一套校验；没有界面；重新识别时照常覆盖，不保护。它只是把「谁来重读」从 API 换成代理。
- **b**：不做。选「代理做」时跳过重读、保留本机识别结果，并告诉代理这一项没有替代路径。

## 设置里的位置

设置 › AI，「各功能单独指定」下面加一节「代理操作时」：

- 第一行「全部功能」：每次询问 / 用 API / 代理做。
- 下面每个做过单独决定的功能一行，可改，可恢复成跟随全部。
- 「全部清除」。

默认折叠，摘要写当前状态。CLI 与 MCP 对应 `settings.ai.route.list` / `set` / `clear`。

## 守卫

- 每个 `AiFeature` 必须登记代理路径或「做不了」的理由，路径里的操作 id 必须真实存在。用不带默认分支的 `switch` 写，漏了编译不过。
- `aiUses` 里的键必须是 `AiFeature` 的键。
- 除解析器外不得直接调用 `aiFeatureAssignments.resolve(...)`。
- 从代理来源触发、没有声明却走到 `AiChatClient` 的，运行时抛错；测试把每个声明了 `aiUses` 的操作都跑一遍，断言未选择时请求数为 0。

## 分批

1. 选择机制、返回结构、来源标记、出口兜底、守卫、设置与 CLI；接上全部现有操作。这一批完成后，不会再有未经选择的请求。
2. `mangaAudio` 读写、字幕稿读写。
3. `srsTemplate`、`musicVisualizerTheme` 读写，`game.textproc.set` 声明修正，`mangaOcr`（按拍板）。
4. 服务端接入；`docs/ai/` 改用这个机制并重新生成内置指南（依赖 PR 6019 先合入）。

每个能被操作触发的功能都要有四组测试：未选择时不发请求；选代理时不发请求；选 API 时正常；三种范围各自的记忆。
