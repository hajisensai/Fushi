# AI 功能改由外部代理完成：选择机制

状态：2026-12-30 已拍板（拍板台 `design-ai-route` 做；`design-ai-route-assist`、`design-ai-route-ocr` 你定，按留言执行），实现中。

**用词**：本文的「代理」指正在经命令行或 MCP 操作 Fushi 的 AI（Codex、Claude Code 等）。维护者留言说「代理」这个词看不懂，所以界面、命令行帮助、错误文案一律写「外部 AI」（与已有的「外部 AI 访问（MCP）」一致），选项写「用 API」和「外部 AI 自己做」。线上取值仍是 `api` / `agent`。

## 要解决的问题

用户用 Claude Code 这类代理经 `fushi_cli` 或 MCP 操作 Fushi 时，代理自己就能看图、改字、归类，不必再让 Fushi 调一次 AI 提供商、多付一次钱。想用 API 的人仍要能用。所以第一次用到某个 AI 功能时问一次，答案可以记住。

用户原话：「各种api都可以不经，并且第一次调用的时候让用户选择。 全、这个、本次 这种，这样想用api的用api不想用的不用」。

现在的缺口：

- PR 6019 的 `docs/ai/` 只用文字要求代理先问，程序不拦，也没有地方保存决定。
- 请求从 `AiChatClient` 发出，但它不知道自己在为哪个功能工作（`packages/fushi_engine/lib/ai/ai_chat_client.dart:399`）。功能到提供商的解析散在约 25 处，没有一个能统一拦的点。
- 操作声明里没有「会不会用 AI」这一项，新操作漏接时没有东西会报错。

## 用户看到的行为

1. 代理第一次触发某个 AI 功能时，操作不发请求，返回「需要用户选择」。代理去问用户两件事：用 API 还是代理自己做；这个决定管全部功能、只管这个功能、还是只管这一次。
2. 代理带着答案重试。「全部」和「这个功能」记下来，以后不再问；「这一次」不记。以后没再说的时候，记住的功能级决定优先于记住的全部；这一次明说「全部」，就整次按刚说的来。
   - 要记住的是「用 API」时，app 里弹一次确认，用户点了才记（2026-12-31 拍板 `pr6039a`，见「长期用 API 要用户点头」）。
3. 设置里能看到、能改、能清掉。
4. 选 API 不等于同意上传或计费，`consentUpload` / `consentAi` 照旧单独确认。
5. 在 app 里点按钮，以及 app 自己的后台自动任务（自动整理、下载后识别作品等），行为不变。
6. app 内置的 AI 助手也不变：用户在那里说话就是在用 API。

人在终端里手敲 `fushi_cli` 时，程序分不出是人还是代理，所以同样会问：交互式终端直接在命令行里列选项；非交互时返回机器可读结果。

## 存储

- 偏好键 `ai_agent_routes`，值为 JSON：`{"_default":"agent","mangaAudio":"api"}`。键用 `AiFeature.storageKey`，值只有 `api` / `agent`，没有键就是没决定。
- 只存本机，与 `ai_feature_providers` 同列进不备份、不同步、不进 Profile 的名单（`fushi/lib/src/sync/sync_repository.dart:2985`）。
- 解析顺序：本次参数 > 功能级 > 全部 > 未决定（2026-12-31 拍板 `pr6039b`：这次明说「全部」，以前单独定过的功能这次也按刚说的来；存下的单独决定不改，下次照旧）。只写一处，放在 `packages/fushi_engine/lib/ai/ai_agent_route.dart`，由 `AiFeature` 派生。
- 服务端（`fushi_server`）用同一个解析器，决定存在服务端数据目录。

## 操作怎么声明

`OpSpec` 与旧的 `OpDescription` 都加一项 `aiUses`，每条写功能键和角色：

- `primary`：没有 AI 这个操作就没有意义，例如 `tts.manga.annotate`。
- `assist`：规则先判，判不出来才问 AI，例如 `video.scrape.start`。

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

已选「代理做」而操作的主要工作就是 AI 时，返回 `ai_route_agent`，同样带 `agentPath`，不发请求。一个操作有几项主要工作、其中一项已经定了由外部 AI 做的，也直接返回它，不再问其余几项。

本次参数管哪几项：

- `aiRouteScope=all`：这次用到的每一项，包括单独定过的；同时把「全部」那一项存成它，单独定过的存档不动。
- `once` / `feature`：还有没决定的，只管没决定的那几项（返回里问的就是它们，用户没被问到别的）；全都决定过，才是整次覆盖。

「代理不能替用户选」这一条，程序能做到的：没有答案就不执行、每次选择都记进操作记录（时间、来源、范围）、设置里可见可改、长期用 API 要用户在 app 里点头。单次选择时代理谎称用户选过，程序识别不了，CLI 和 MCP 都一样。MCP 下不可逆或标了强制确认的操作，原有的 app 内确认弹窗仍在。

## 长期用 API 要用户点头

2026-12-31 拍板 `pr6039a`。记住「用 API」之后不再询问、会一直产生费用，所以只认用户在 app 弹窗里点的：

- 判据只看结果，不看是哪条命令：一次改动会让存下的决定多出 `api`，或让某个功能改为跟着「全部」用 `api`，就要确认。随操作带 `feature` / `all`、`settings.ai.route.set`、`settings.ai.route.clear`（清掉单独定的「外部 AI 自己做」）、撤销都走同一个写入口 `AiAgentRouteHost.save`，宿主的写口不对外。本来就是 `api` 的不再问；记住「外部 AI 自己做」、只这一次都不问。
- 谁发起的都要问，只有 app 界面里亲手点的（设置页、操作记录页的撤销）不问；应用内 AI 助手替用户改也要问。
- 弹窗与 MCP 的执行确认同一套：把窗口带到前台、一个接一个、2 秒内不能点同意、2 分钟没人回答自己关掉。拒绝、超时、没有窗口、调用被取消都按没同意：返回 `ai_route_not_confirmed`（422，`details.reason`），什么都不写，带着这个选择来的操作也不执行。
- 等用户点的时候别处可能改过：点头之后按那时的现状重算再写，撤销凭据也只记这次真改到的。
- 同意过的那次，操作记录写「经你确认」。
- 无头服务端没有用户能点的界面，照命令行给的记，登记在 `docs/agent/server-parity-gaps.md`。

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
| `mangaOcr` | `library.ocr.start`、`video.player.subtitle.ocr`（开了大模型重读时） | 读文字块与页图；按块提交文字 | **要补** 读、写两条 |
| `subtitleProofread` | `video.subtitle.generate` | `--no-ai` 出稿，再读写字幕稿和专名表 | 专名表已有 `glossary.get` / `glossary.set`；字幕稿现在只能直接改文件，绕过校验且不能撤销，**要补** 读、写两条 |
| `audiobookCast` | 另一个会话在做 | 由该会话的读写命令提供 | 这里只接选择机制 |
| `libraryOrganize` | `library.organize.run`、`library.curate.run` | `library.map` + `library.changes.apply` | 已有 |
| `collectionOrder` | `library.collection.sort`（`by=ai`） | `library.collection.get` + `library.collection.order` | 已有 |
| `mediaLinks` | `links.infer`、`library.curate.links.infer`、`library.curate.run` | `links.candidates` + `links.add` / `links.accept` / `links.reject` | 已有 |
| `videoIdentify` | `video.scrape.start`、`library.curate.run`、`library.curate.scrape.retry` | `video.work.candidates` + `video.work.identify` | 已有 |
| `videoSearch` | `video.subtitle.fetch`、`video.subtitle.fill`（给在线候选排序） | `video.subtitle.search` + `video.subtitle.download` | 已有 |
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

## 顺带用 AI 的操作

维护者留言：「视频刮削、库管家整理、查找相关作品。这个也可以代理做啊」。所以选「外部 AI 自己做」时，这类操作既不拒绝，也不是跳过 AI 就算完：

1. 照常跑规则部分，不发 AI 请求。
2. 规则判不出来、原本要问 AI 的每一项，放进结果的 `aiPending`：功能键、要判断什么、判断所需的输入（候选、标题等，与原本发给提供商的内容同源）、用哪个操作写回。
3. 外部 AI 逐项判断后用写回操作提交。真正写进去了的项自动移除：批量写回逐条被拒时照样返回成功，所以看结果里生效的条目（本来就是那样的也算），被钉住、被否决、排队未生效的不算；判断完不用改的（保持原样、规则结果就是对的、候选里没有）用 `ai.pending.done` 说一声。

`aiPending` 只带第一页（50 项、64 KB 以内），并列的 `aiPendingInfo` 给出总数、续读位置与提示词（同一段提示词只给一份，各项用编号引用），其余用 `ai.pending.list` 续读。一次调用最多留 1000 项、8 MB 正文，超出的只计数（`notKept`，同一问只计一次，写回答掉的减掉），编排器照样按没做完处理，下一趟会重新交出来。只在内存里，重启即清空；最多留最近 32 份，任务的状态操作还拿着的不淘汰。

写回操作在交出去的那一处按宿主的操作目录过滤：引擎共用的流程按 app 的操作写，服务端没有的去掉；一条都不剩时换成服务端给这项功能登记的那套，或写明做不了的理由。

**交出去不等于做完**：编排器（库管家）对交出去的条目不推进水位、不写建议。写回之后下一趟自然不再是待办；`ai.pending.done` 等同「问过 AI，它没认出来 / 保持原样」，由提问的流程落成与自己问 AI 时同样的结论：作品身份、书、游戏留待确认、自动路径不再问，关联记「不相关」裁决，合集归属进进度，摆放记「没问题」。这些结论不挂在哪家提供商名下，换成用 API 之后也不再付费重问。落账失败就不算答完；撤销把结论一并收回，已经收不回的（整理已经据此推进）如实报失败。

后台任务型操作（`video.scrape.start`、`library.curate.run`）的 `aiPending` 从各自的状态操作里取，任务结束后仍能读到。`primary` 操作没有规则部分，直接返回 `ai_route_agent` 并指向读写操作。

## 漫画 OCR

维护者留言：把「漫画 OCR 文本手动校订」从永远不做里去掉。已从 `feature-blacklist.md` 删除。

- 读：列出一卷或若干页的文字块、当前文字、置信度，页图可取。
- 写：按块提交新文字，任何块都可以改，不限低置信；走 `parseMangaAiOcrReply` 同一套校验，支持 `dryRun`，可撤销。
- 重新识别整卷（`force`）照旧覆盖全部结果。这次不做编辑界面，也不做重识别时的保护：都不在这个任务里，需要时另提。

## 设置里的位置

设置 › AI，「各功能单独指定」下面加一节「外部 AI 操作时」：

- 第一行「全部功能」：每次询问 / 用 API / 外部 AI 自己做。
- 下面每个做过单独决定的功能一行，可改，可恢复成跟随全部。
- 「全部清除」。

默认折叠，摘要写当前状态。CLI 与 MCP 对应 `settings.ai.route.list` / `set` / `clear`。

## 守卫

- 每个 `AiFeature` 必须登记代理路径或「做不了」的理由，路径里的操作 id 必须真实存在。用不带默认分支的 `switch` 写，漏了编译不过。
- `aiUses` 里的键必须是 `AiFeature` 的键。
- 提供商只经 `resolveAiFeatureProvider` / `configuredAiFeatureProvider` 取，除解析器外不得直接调用 `aiFeatureAssignments.resolve(...)` / `configured(...)`。
- 运行时比对：测试以外部来源把每个声明了 AI 的操作真跑一遍，在 `AiChatClient` 出口记下（操作，功能），与声明逐一核对，多了少了都红。每个建 `AiChatClient` 的地方另外登记外部 AI 从哪些操作走得到（或为什么走不到）。
- 从代理来源触发、没有声明却走到 `AiChatClient` 的，运行时抛错；中途被「问不到 AI 就退回规则」的 catch 吞掉也不算数，每个替外部 AI 起执行的入口（路由、服务端代调、AI 下载会话的后续动作）返回前都会报 `ai_route_undeclared`：说明规则那部分可能已经生效、不要重试，带上结果与撤销记录。一次漏声明只算在它自己和外层头上，不连累同一趟里的其他内层调用。后台任务里的记进错误日志；测试把每个声明了 `aiUses` 的操作都跑一遍，断言未选择时请求数为 0。

## 分批

1. 选择机制、返回结构、来源标记、出口兜底、守卫、设置与 CLI；接上全部现有操作。这一批完成后，不会再有未经选择的请求。
2. `mangaAudio` 读写、字幕稿读写。
3. `srsTemplate`、`musicVisualizerTheme` 读写，`game.textproc.set` 声明修正，`mangaOcr` 读写。
4. 服务端接入；`docs/ai/` 改用这个机制并重新生成内置指南（依赖 PR 6019 先合入）。

每个能被操作触发的功能都要有四组测试：未选择时不发请求；选代理时不发请求；选 API 时正常；三种范围各自的记忆。
