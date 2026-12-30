# 给视频配字幕

先读[总入口](README.md)的规则。

这里的 `UID` 是 `library ls` 给出的视频键去掉 `video:` 之后的部分；`12` 这样的数字是合集 id，从 `collection ls` 取。

## 先选路线

| 用户想要 | 走哪条 |
|---|---|
| 一整季或整个库缺字幕，哪种来源都行 | [A. 自动补齐](#a-自动补齐)（首选） |
| 指定要网上现成的字幕 | [B. 在线下载](#b-在线下载) |
| 网上没有，要从声音识别，并让 AI 校对 | [C. 语音识别生成](#c-语音识别生成) |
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

每一集依次尝试：视频自带的文字字幕 → 识别自带的图形字幕 → 在线下载 → 本机语音识别。已有目标语言字幕的集会跳过。**不会调用 AI 提供商**，可以撤销。

**1. 先看计划**，什么都不会改：

```bash
fushi_cli video sub-fill --lang ja --collection 12 --dry-run --json
```

**2. 用户认可后执行**。不给 `--collection` 或 `--books` 就是整个视频库，范围大时先问用户：

```bash
fushi_cli video sub-fill --lang ja --collection 12 --json
fushi_cli video sub-fill --status --json
```

不想本机识别就加 `--no-generate`，不想联网下载就加 `--no-download`。

**3. 验收**：读 `--status` 的逐集报告，告诉用户每集用了哪种来源、哪几集没补上以及原因。不满意可以整次撤销，会删掉这次写的字幕：

```bash
fushi_cli video sub-fill-undo FILL_JOB_ID
```

## B. 在线下载

视频要先识别出是哪部作品，否则搜不准。

自动挑一条可靠的并下载：

```bash
fushi_cli video sub-fetch UID --lang ja --json
```

自动没装上时，手动搜索再选：

```bash
fushi_cli video sub-search UID --lang ja --json
fushi_cli video sub-get CANDIDATE_ID
```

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

**2. 选要不要 AI 校对**

| | 发出去的内容 | 费用 | 质量 |
|---|---|---|---|
| 只识别（`--no-ai`） | 无，全在本机 | 无 | 人名和同音字容易错 |
| AI 校对（默认） | 识别文本、已有字幕的台词、专名表，可能还有视频画面 | 按提供商计费 | 更好 |

把上表告诉用户，让用户选。AI 校对要先指派提供商：

```bash
fushi_cli ai features
fushi_cli ai assign subtitleProofread PROVIDER_ID
```

**3. 先做一集，满意了再做整季**

```bash
fushi_cli video subtitle-gen UID --language ja --no-ai --json
fushi_cli video subtitle-gen UID --language ja --consent-ai --json
fushi_cli video job JOB_ID --wait
fushi_cli video subtitle-gen --collection 12 --language ja --json
```

- `--consent-ai` 只在用户同意后加，每台设备一次。不想发视频画面就加 `--no-frames`。
- 提示已有任务在跑时，等那个任务结束，不要取消用户的任务。

**4. 人名总是错**：校对会用一张作品专名表。先导出，改好后整表写回，再重新生成：

```bash
fushi_cli video subtitle-glossary UID --json
fushi_cli video subtitle-glossary UID --set "D:\work\glossary.json"
```

写回的是**整张表**，没写进文件的条目会消失，所以要在导出的内容上改。

**5. 验收**：任务是 `succeeded`，视频旁边有新的 `.srt`。抽看开头、中间、结尾，检查有没有大段空白、重复句，时间是否对得上，再把文件位置告诉用户。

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

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `video sub-fill` / `--status` / `sub-fill-undo` | `video.subtitle.fill` / `video.subtitle.fill.status` / `video.subtitle.fill.undo` |
| `video sub-fetch` / `sub-search` / `sub-get` | `video.subtitle.fetch` / `video.subtitle.search` / `video.subtitle.download` |
| `video subtitle-gen` | `video.subtitle.generate` |
| `video subtitle-glossary` | `video.subtitle.glossary.get` / `video.subtitle.glossary.set` |
| `video job` | `video.job.get` |
| `video sub-ocr` / `sub-align` / `sub-asr` | `video.player.subtitle.ocr` / `video.player.subtitle.align` / `video.player.subtitle.transcribe` |
| `models status` / `download` | `settings.model.get` / `settings.model.download` |
