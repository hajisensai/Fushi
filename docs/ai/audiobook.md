# 有声书：挂音频、转录、导入导出

先读[总入口](README.md)的规则。命令里的 `book:KEY` 换成 `library ls` 给出的键。

没有现成的朗读音频，想让 AI 读出来，看[用语音合成制作](audiobook-tts.md)。漫画看[有声漫画](manga-audio.md)。

## 必须遵守

1. **有真人朗读就用真人朗读**，不要重新合成。
2. **有对得上的字幕就直接挂，没有才转录。** 转录要下载模型，也更慢，还会有错字。
3. **书上已有有声书时，挂音频和转录都会换掉它，不能撤销。** 先问用户。
4. **音频按播放顺序写。** 顺序错了整本都对不上。
5. **匹配率一直很低就停下来**，多半不是同一个版本，不要反复调参数。

## 停下来问用户

| 什么时候 | 问什么 | 得到同意后 |
|---|---|---|
| 书上已有有声书 | 要不要换掉，换掉后恢复不了 | `attach`、`transcribe --into` |
| 没有语音识别模型 | 要不要下载，有几百 MB | `models download` |
| 要重新匹配 | 会改写现有的对齐 | `audiobook rematch` |
| 导入的成品会替换本机的 | 先用 `show` 列出会替换什么 | `--replace` |
| 导出时要重新编码 | 列出原因，说明更慢、有损 | `--reencode` |
| 导出时有同名文件 | 要不要覆盖。`audiobook-package export` 不会报错，直接覆盖 | `--overwrite` |

## 选做法

| 用户手上有 | 走哪条 |
|---|---|
| 书 + 音频 + 对得上的字幕 | [挂上音频和字幕](#挂上音频和字幕) |
| 书 + 音频，没有字幕 | [转录并对齐](#转录并对齐) |
| 只有音频，没有书 | [转录并对齐](#转录并对齐)，不给正文，得到一本字幕书 |
| 别人做好的 `.fushi-audiobook` | [导入和导出](#导入和导出) |
| 只有书 | [用语音合成制作](audiobook-tts.md) |
| 已经做好，要改说话人、头像、表情 | [标说话人和头像](audiobook-cast.md) |

## 挂上音频和字幕

字幕支持 srt、lrc、vtt、ass、ssa、smil、json。`--audio` 可以写多次，按顺序拼接。书上已有有声书时会被替换，不能撤销，先问用户。

```bash
fushi_cli audiobook attach book:KEY --audio "D:\audio\01.mp3" --audio "D:\audio\02.mp3" --subtitle "D:\audio\book.srt" --wait
```

字幕书（正文就是字幕的书）可以在现有音频后面再接一段，已有的内容、进度和收藏都保留。`--subtitle` 只要新增那段的字幕，时间从 0 开始；没有就先只转录新增的音频：

```bash
fushi_cli audiobook attach srt:UID --append --audio "D:\audio\part2.mp3" --subtitle "D:\audio\part2.srt" --wait
```

书还不在库里时，可以把正文、字幕、音频一起导入：

```bash
fushi_cli library import --kind audiobook "D:\books\novel.epub" "D:\audio\book.srt" "D:\audio\book.m4b" --json
```

## 转录并对齐

在本机识别音频，再和正文对齐，播放时逐句高亮。

**1. 确认语音识别模型**

```bash
fushi_cli models status asr ja --json
fushi_cli models download asr ja
```

`ja` 换成音频的语言。模型有几百 MB，下载前告诉用户。

**2. 开始转录**，按情况选一条。多个音频文件按播放顺序写：

```bash
fushi_cli audiobook transcribe "D:\audio\01.m4b" "D:\audio\02.m4b" --into book:KEY --json
fushi_cli audiobook transcribe "D:\audio\01.m4b" --text "D:\books\novel.epub" --json
fushi_cli audiobook transcribe "D:\audio\01.m4b" --title "书名" --json
```

- `--into`：书已经在库里。
- `--text`：书还不在库里，连同正文一起导入。
- 两个都不给：得到一本只有字幕的字幕书。

书上已有有声书时，`--into` 会换掉它，先问用户。

**3. 等它结束**。`status` 变成 `done` 后，`resultKey` 是成品的键：

```bash
fushi_cli audiobook job JOB_ID --json
```

失败时看 `error`，处理后续跑，已识别的部分会保留：

```bash
fushi_cli audiobook retry JOB_ID
```

## 导入和导出

`.fushi-audiobook` 一个文件包含书、音频、时间轴、角色配音、头像和表情图，换设备能直接听。

```bash
fushi_cli audiobook-package export book:KEY --out "D:\export\novel.fushi-audiobook"
fushi_cli audiobook-package show "D:\export\novel.fushi-audiobook"
fushi_cli audiobook-package import "D:\export\novel.fushi-audiobook"
```

- 上面的 `audiobook-package export` 遇到同名文件会直接覆盖。
- 导入前先 `show`，看会对应到哪本书、替换什么。需要替换时，用户同意后加 `--replace`。

只要音频、字幕或一小段视频时：

```bash
fushi_cli audiobook export-m4b book:KEY --out "D:\export\novel.m4b"
fushi_cli audiobook export-srt book:KEY --out "D:\export\novel.srt"
fushi_cli audiobook export-transcript "D:\audio\01.m4a" "D:\audio\02.m4a" --out "D:\export\novel.srt"
fushi_cli audiobook cues book:KEY --query "雨"
fushi_cli audiobook clip book:KEY --from 12 --to 14 --out "D:\export\clip.mp4"
```

- `export-m4b` 报「要重新编码」时，把列出的原因告诉用户，同意后加 `--reencode`（更慢、有损，不动原文件）。
- `export-srt` 导已挂到书上的字幕。只转录过、还没挂到书上的用 `export-transcript`，给原来那几个音频文件（顺序一致），或 `--job` 加转录任务 id。
- `clip` 的 `--from` / `--to` 是 `cues` 列出的序号，最长 5 分钟；不给 `--from` 就是正在放的那句。
- 这几条遇到同名文件会报错，用户同意替换后加 `--overwrite`。书库里登记着的文件不能覆盖。

## 验收

打开成品，请用户在开头、中间、结尾各听一处，确认文字和声音对得上。

```bash
fushi_cli library open book:KEY
```

对不上时可以重新匹配。它会改写现有对齐，先问用户：

```bash
fushi_cli audiobook rematch book:KEY --wait
```

匹配率一直很低，多半是音频和书不是同一个版本（删节版、不同译本），告诉用户，不要反复调参数。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `audiobook attach` / `rematch` / `task` | `library.audiobook.attach` / `library.audiobook.rematch` / `library.audiobook.task` |
| `audiobook transcribe` / `job` / `retry` | `library.audiobook.transcribe` / `library.audiobook.job` / `library.audiobook.job-retry` |
| `audiobook export-m4b` / `export-srt` / `export-transcript` | `audiobook.export.m4b` / `audiobook.export.srt` / `audiobook.export.transcript` |
| `audiobook cues` / `clip` | `audiobook.cues` / `audiobook.export.clip` |
| `audiobook-package export` / `show` / `import` | `audiobook.package.export` / `audiobook.package.plan` / `audiobook.package.import` |
| `models status` / `download` | `settings.model.get` / `settings.model.download` |
