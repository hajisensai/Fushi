# 用 API 还是外部 AI 自己做

命令返回 `ai_route_required`（HTTP 422，命令行退出码 12）时看这一页。

## 必须遵守

1. **这个选择归用户。** 你不能替用户选，也不能说用户选过。
2. **只在用户明说时才让 Fushi 记住选择**（范围 `feature`、`all`，或 `ai route-set`）。
3. **选 API 不等于同意上传或计费。** `--consent-upload`、`--consent-ai`、`--yes` 要另外问。
4. **`aiPending` 里还有没答完的，这件事就不算做完。**

## 两种做法

认说话人、标注漫画、校对字幕、归合集、认作品这类判断，有两种做法：

| 选择 | 参数值 | 说明 |
|---|---|---|
| 用 API | `api` | Fushi 把内容发给设置里的 AI 提供商，按提供商计费 |
| 外部 AI 自己做 | `agent` | 你读内容、自己判断、用命令写回。Fushi 不发 AI 请求 |

Fushi 会记下每次选择的时间、来源和范围，用户在设置里看得到。

## 问用户

用到 AI 的命令没有选择时不会执行：HTTP 422，命令行退出码 12，什么都没改，也没发请求。加 `--json` 时，`details.features` 列出每一项：

| 字段 | 含义 |
|---|---|
| `feature` | 哪个功能 |
| `role` | `primary` 是这个命令主要就靠 AI；`assist` 是规则先判，判不出来才用 AI |
| `sends` | 用 API 会发出去的内容 |
| `provider` | 用 API 会发给谁。空的就是还没指派，先请用户在「设置 › AI」里配 |
| `estimatedRequests` | 预计请求数。空的就是算不出来，照实说不知道，不要编数字 |
| `agentPath`、`agentNote` | 外部 AI 自己做时用哪些操作 |
| `agentUnavailable` | 外部 AI 做不了的原因。有这一项时照实告诉用户 |

把两个选项、会发送的内容、发给谁、预计请求数告诉用户，一次问清两件事：

1. 用 API，还是外部 AI 自己做？
2. 管多大范围：只这一次 `once`、这个功能都这样 `feature`、全部功能都这样 `all`？

你做不到的（例如看不了图）也要在这时说明。

## 带上回答再执行

```bash
fushi_cli library organize --domain video --ai-route agent --ai-route-scope feature --json
```

用 MCP 或 `op call` 时，对应的参数是 `aiRoute` 和 `aiRouteScope`。不给范围就只管这一次。选 `all` 时，这一次用到的每一项都按这次说的来，用户以前单独定过的也一样；但那些单独的决定本身不改，下一次照旧。要改那一项，用 `feature` 或 `ai route-set --feature`。

选了 `feature` 或 `all`，Fushi 会记住，以后不再问。**要记住的是 `api` 时，Fushi 会在自己的窗口里请用户点一次确认**，命令最多等 2 分钟，先告诉用户去点。你不能代答。用户没同意、没人回答或弹不出来时返回 `ai_route_not_confirmed`（退出码 1）：什么都没记住，命令也没执行。这时去问用户，不要自己改成 `once` 再试。`once` 不弹确认。

用户想看、改、忘掉时：

```bash
fushi_cli ai route-ls
fushi_cli ai route-set agent --feature audiobookCast
fushi_cli ai route-clear --feature audiobookCast
```

只在用户明说时才用 `route-set`；`route-set api` 同样要用户在 Fushi 里点确认。有的命令没有 `--ai-route`，因为它不用 AI。

**选 API 不等于同意上传或计费**。`--consent-upload`、`--consent-ai`、`--yes` 仍要按[总入口](README.md#必须遵守)的规则单独问；没给时命令会再拒绝一次。

## 用户选了外部 AI 自己做

**主要靠 AI 的命令**会返回 `ai_route_agent`（退出码 1），没有执行。这不是出错：按 `agentPath` 里的操作读内容、写结果。

| 功能 | 读 | 写 |
|---|---|---|
| 小说认说话人 `audiobookCast` | `tts-studio cast`、`cast-lines` | `tts-studio cast-lines-set --annotation` |
| 漫画标注 `mangaAudio` | `tts annotation-input` | `tts annotation-submit` |
| 漫画识别的文字 `mangaOcr` | `ocr blocks` | `ocr set-blocks` |
| 字幕校对 `subtitleProofread` | `video transcript`、`video subtitle-glossary` | `video transcript-set`、`video subtitle-glossary --set` |
| 选在线字幕 `videoSearch` | `video sub-search` | `video sub-get` |
| 归合集 `libraryOrganize` | `library map` | `library apply-changes` |
| 合集内排序 `collectionOrder` | `collection get` | `collection order` |
| 认作品 `videoIdentify` | `video candidates` | `video identify` |

**顺带用 AI 的命令**照常执行规则能判断的部分。判断不了的放在结果的 `aiPending` 里，等你来答；后台任务的在它的状态命令里，例如 `library curate-status`。**有没答完的，这件事就不算做完。**

- 每一项有编号 `n`、`input`（判断用的材料）、`writeBack`（写回用的操作和参数，`<...>` 是要你填的）。`question` 是编号，问题全文在 `aiPendingInfo.questions` 里。
- 一页最多 50 项。`aiPendingInfo` 里有 `nextAfter` 就接着取下一页；有 `notKept` 就是还有更多，答完手上的再执行一次原命令。
- 写回后真正生效的会自动移除。命令成功、但结果里列为跳过或退回的那几条（例如用户钉住的）不算，仍留在清单里：看原因处理，确实改不了的就说一声。
- 认不出、或保持原样就对的，也要说一声。这等于「AI 没认出来」：留给用户确认，以后自动整理不再问，换成用 API 也不会再为它付费。拿不准时先问用户，不要用它清空清单。
- 一项里问了好几个（有 `keys`）、只答完其中几个时，用 `--keys` 写明，每个键写一次。键写错会报错，一个都不算。

```bash
fushi_cli ai pending PENDING_ID --after 50 --json
fushi_cli ai pending-done PENDING_ID 3
fushi_cli ai pending-done PENDING_ID 4 --keys KEY1 --keys KEY2
```

`PENDING_ID` 是 `aiPendingInfo.id`。这些只在内存里，Fushi 重启后要重新执行原命令。

## 写回时有几条被退回

写回和 API 的结果过同一套检查。先加 `--dry-run` 看哪些不合格，再正式写。

- 读取时给的 `rev` 或 `revision` 要原样带回。它用来认出你读完之后别人改过的内容。
- **逐条退回**：结果里列出没写的几条和原因，其余已经写好。`changed_since_read` 是那条被改过：看附带的现状，或重新读取，再决定要不要改。
- **整批拒绝**（HTTP 409，退出码 75）：整份内容变过，一条都没写。重新读取，在新内容上改完再提交。
- 不要拿旧内容反复提交，也不要改掉 `rev` 硬写。
- **`ai_route_undeclared`**（HTTP 500）：Fushi 自己的缺陷，AI 请求已经拦下，但不用 AI 的那部分可能已经写好。**不要重试**，会重复写。看 `details.result`；不想要就用 `details.undoActionId` 撤销（`fushi_cli ai undo ACTION_ID`），并把这件事告诉用户。
- 内容里的 `[[SETTING_...]]` 是用户遮住的词，照抄，不要猜是什么、不要改写或拆开，也不要和旁边的字连成新词。对不上会被退回。

写回可以撤销：`fushi_cli ai log` 找到记录，`fushi_cli ai undo <id>` 撤销。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `ai route-ls` / `route-set` / `route-clear` | `settings.ai.route.list` / `settings.ai.route.set` / `settings.ai.route.clear` |
| `ai pending` / `pending-done` | `ai.pending.list` / `ai.pending.done` |

用 MCP 时，撤销用工具 `undo_action`。
