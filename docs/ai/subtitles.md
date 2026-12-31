# 给视频配字幕

先读[总入口](README.md)的规则。

这里的 `UID` 是 `library ls` 给出的视频键去掉 `video:` 之后的部分；`12` 这样的数字是合集 id，从 `collection ls` 取。

## 先选路线

| 用户想要 | 走哪条 |
|---|---|
| 一整季或整个库缺字幕，哪种来源都行 | [A. 自动补齐](#a-自动补齐)（首选） |
| 指定要网上现成的字幕，或自动没找到 | [B. 搜索和下载](#b-搜索和下载) |
| 网上没有，要从声音识别 | [C. 语音识别生成](#c-语音识别生成)，再做 [E. 校对](#e-校对) |
| 要另一种语言的字幕，或双语 | [F. 其他语言](#f-其他语言) |
| 正在播放的视频，字幕是图片、时间不准 | [D. 处理正在播放的字幕](#d-处理正在播放的字幕) |

有现成字幕时不要先去生成，人工字幕通常更准。

## 找到视频

```bash
fushi_cli library ls --kind video --search "片名" --json
fushi_cli collection ls --json
```

不在库里就先导入。给文件夹会登记成视频来源：

```bash
fushi_cli library import "D:\video\Anime" --kind video --json
```

## A. 自动补齐

每一集依次尝试：视频自带的文字字幕 → 在线下载 → 识别自带的图形字幕 → 本机语音识别。已有目标语言字幕的集会跳过。可以撤销。

在线下载有几条候选、规则分不出来时，会顺带用 AI 挑（`videoSearch`）。提示要选择时，按[API 还是外部 AI 自己做](README.md#api-还是外部-ai-自己做)问用户。用户选外部 AI 自己做时，挑不出来的集放在 `aiPending` 里：看候选的名字、来源和集数，用 [B](#b-搜索和下载) 的 `sub-search`、`sub-get` 选一条。

**1. 先看计划**，什么都不会改：

```bash
fushi_cli video sub-fill --lang ja --collection 12 --dry-run --json
```

**2. 用户认可后执行**。不给 `--collection` 或 `--books` 就是整个视频库，范围大时先问用户：

```bash
fushi_cli video sub-fill --lang ja --collection 12 --json
fushi_cli video sub-fill --status --json
```

原盘（BD）下载到的字幕要先跟一遍本机语音识别核对是不是这个版本，比较慢；核对不了时改用盘里的图形字幕。用户想直接用图形字幕就加 `--no-download`。

不想本机语音识别就加 `--no-generate`，不想识别图形字幕就加 `--no-ocr`，不想联网下载就加 `--no-download`。

**3. 验收**：读 `--status` 的逐集报告，告诉用户每集用了哪种来源、哪几集没补上以及原因。来源是 `ocr` 或 `generated` 的集容易有错字，接着做 [E. 校对](#e-校对)。不满意可以整次撤销，会删掉这次写的字幕：

```bash
fushi_cli video sub-fill-undo FILL_JOB_ID
```

## B. 搜索和下载

视频要先识别出是哪部作品，否则搜不准。

自动挑一条可靠的并下载。它同样会顺带用 AI，第一次会退出码 12，照上面的办法问用户：

```bash
fushi_cli video sub-fetch UID --lang ja --json
```

自动没装上时，手动搜索再选：

```bash
fushi_cli video sub-search UID --lang ja --json
fushi_cli video sub-search UID --lang ja --query "原版标题" --episode 3 --json
fushi_cli video sub-get CANDIDATE_ID
```

- 搜不到时换检索词：原文标题、罗马字、去掉季数；集号不对就用 `--episode` 指定。某个来源报错要告诉用户，不要当成没有字幕。
- 候选带 `mismatch` 说明是别的作品，不要选。
- 拿不准时，把候选的名字和来源列给用户选。
- 下载的字幕放在视频旁边，不会覆盖已有的同名字幕。
- 候选 id 在 Fushi 重启后失效，要重新搜。

## C. 语音识别生成

在本机识别，支持**日语和普通话**，在视频旁边写出 `<视频名>.ja.srt` 或 `<视频名>.zh.srt`。同一时间只能跑一个生成任务。

**1. 确认语音识别模型**，没有就问过用户再下载：

```bash
fushi_cli models status asr ja --json
fushi_cli models download asr ja
```

**2. 只做识别**，先做一集，满意了再做整季：

```bash
fushi_cli video subtitle-gen UID --language ja --no-ai --json
fushi_cli video job JOB_ID --wait
fushi_cli video subtitle-gen --collection 12 --language ja --no-ai --json
```

- `--no-ai` 只识别，不校对，所以不会问怎么用 AI。要 Fushi 顺带校对就去掉它，见 [E. 校对](#e-校对)。
- 提示已有任务在跑时，等那个任务结束，不要取消用户的任务。

**3. 验收**：任务是 `succeeded`，视频旁边有新的 `.srt`。抽看开头、中间、结尾，检查有没有大段空白、重复句，时间是否对得上，再把文件位置告诉用户。

## D. 处理正在播放的字幕

下面的命令都作用于**当前打开的视频**，先打开它：

```bash
fushi_cli library open video:UID
fushi_cli video subs --json
```

| 问题 | 命令 |
|---|---|
| 手上有字幕文件 | `fushi_cli video sub-import "D:\sub\ep01.srt"` |
| 切换字幕 | `fushi_cli video sub 1` |
| 自带字幕是图片，查不了词 | `fushi_cli video sub-ocr 2 --yes` |
| 外挂字幕时间不准，视频有自带文字字幕 | `fushi_cli video sub-align --wait` |
| 外挂字幕时间不准，没有可参考的字幕 | `fushi_cli video sub-retime --language ja --wait` |
| 直接从声音识别，不限日语和普通话 | `fushi_cli video sub-asr --language en --wait` |

表里的序号来自 `video subs`。对时间轴会另存新文件，原字幕不变。

## E. 校对

识别出来的字幕（`subtitle-gen`、图形字幕识别）要校对。用 API 还是外部 AI 自己做由用户选：生成时不加 `--no-ai`，第一次会退出码 12，按[API 还是外部 AI 自己做](README.md#api-还是外部-ai-自己做)问用户。

图形字幕识别在用户开了「大模型重读」时也会这样问。

**外部 AI 自己做**：生成时用 `--ai-route agent`，或直接用 `--no-ai` 出稿，等任务结束再改。都用命令读写，不要直接改字幕文件：

1. **准备专名表**：导出作品的专名表；没有就从作品资料、已有的其他语言字幕里列出人名、地名和术语。

   ```bash
   fushi_cli video subtitle-glossary UID --json
   ```

2. **读稿**：每行有 `id`、`rev`、时间、文字，还有识别时的其他候选、已有字幕的参考行。`nextOffset` 不是空的就加 `--offset` 接着取：

   ```bash
   fushi_cli video transcript UID --json
   ```

   有声书的转录稿用 `--audiobook-job JOB_ID`。图形字幕的识别稿用 `--id`，编号是识别任务结果里的 `transcriptId`。
3. **分段校对**：先通读全集了解剧情，再按每段 100～200 句改，段与段重叠 10 句左右。多集可以分给几个 AI 同时做，专名表给同一份。
4. **只改认错的字**：人名、同音字、标点。行数和时间改不了；不润色、不补没听到的台词；拿不准的保留原文并记下来。
5. **写回**：把读到的 JSON 存成文件，只改 `text`，其余照留；没改的行可以删掉。先检查再写：

   ```bash
   fushi_cli video transcript-set UID --file "D:\work\ep01.json" --dry-run --json
   fushi_cli video transcript-set UID --file "D:\work\ep01.json" --json
   ```

   只能写 Fushi 生成、没被别的程序改过的字幕，原稿会留备份，可以撤销。`rejected` 里是退回的行；整批被拒（409）时重新读稿再改。
6. **核对显示**：重新打开视频，确认显示的是改过的内容。把改动列表和拿不准的句子告诉用户。

专名表有改进时可以写回，供以后使用。写回的是**整张表**，没写进文件的条目会消失，所以要在导出的内容上改：

```bash
fushi_cli video subtitle-glossary UID --set "D:\work\glossary.json"
```

**用户选了 API**：它会把识别文本、已有字幕、专名表，可能还有视频画面发给提供商，并按提供商计费。选了 API 也要另外征得同意，再加 `--consent-ai`：

```bash
fushi_cli ai assign subtitleProofread PROVIDER_ID
fushi_cli video subtitle-gen UID --language ja --ai-route api --consent-ai --json
```

## F. 其他语言

- **下载**：`--lang` 换成要的语言（`zh`、`en` 等），`sub-fill`、`sub-fetch`、`sub-search` 都支持。每种语言单独判断缺不缺，已有日语字幕不影响补中文。

  ```bash
  fushi_cli video sub-fill --lang zh --collection 12 --dry-run --json
  fushi_cli video sub-search UID --lang en --json
  ```

- **从声音识别**：只能得到音频本身的语言。`subtitle-gen` 支持日语和普通话，其他语言先打开视频，再用 `video sub-asr`。
- **不做翻译**：Fushi 不提供 AI 翻译字幕。网上没有那种语言时如实告诉用户，不要自己翻一份放进去。
- **双语显示**：打开视频后，主字幕用 `video sub`，副字幕用 `video sub2`，序号来自 `video subs`。

  ```bash
  fushi_cli video subs --json
  fushi_cli video sub 1
  fushi_cli video sub2 2
  ```

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `video sub-fill` / `--status` / `sub-fill-undo` | `video.subtitle.fill` / `video.subtitle.fill.status` / `video.subtitle.fill.undo` |
| `video sub-fetch` / `sub-search` / `sub-get` | `video.subtitle.fetch` / `video.subtitle.search` / `video.subtitle.download` |
| `video subs` / `sub` / `sub2` | `video.player.subtitle.list` / `video.player.subtitle.select`（副字幕也是它，看参数） |
| `video subtitle-gen` | `video.subtitle.generate` |
| `video subtitle-glossary` | `video.subtitle.glossary.get` / `video.subtitle.glossary.set` |
| `video transcript` / `transcript-set` | `video.subtitle.transcript.get` / `video.subtitle.transcript.set` |
| `video job` | `video.job.get` |
| `video sub-ocr` / `sub-align` / `sub-asr` | `video.player.subtitle.ocr` / `video.player.subtitle.align` / `video.player.subtitle.transcribe` |
| `models status` / `download` | `settings.model.get` / `settings.model.download` |
