# 制作有声书

先读[总入口](README.md)的规则。命令里的 `book:KEY` 换成 `library ls` 给出的键。

## 先选路线

| 用户手上有 | 走哪条 |
|---|---|
| 只有书（EPUB），想让 AI 读出来 | [A. 用语音合成制作](#a-用语音合成制作) |
| 书 + 现成的朗读音频，没有字幕 | [B. 给音频转录并对齐](#b-给音频转录并对齐) |
| 书 + 音频 + 对得上的字幕 | [C. 直接挂音频和字幕](#c-直接挂音频和字幕) |
| 只有音频，没有书 | [B](#b-给音频转录并对齐)，不给正文，得到一本字幕书 |
| 别人做好的 `.fushi-audiobook` | [D. 导入和导出成品](#d-导入和导出成品) |

已经有真人朗读时优先 B 或 C，不要重新合成。漫画走[有声漫画](manga-audio.md)。

## A. 用语音合成制作

只支持 EPUB，PDF 不行。

**1. 找到书，看它的情况**

```bash
fushi_cli library ls --kind book --search "书名" --json
fushi_cli tts-studio book book:KEY --json
```

重点看这几项：

- `chapters`：各章的编号 `section`、句数，以及有没有音频 `hasAudio`。
- `audiobook`：`none` 没有；`generated` 以前合成的，这次只换所做的章；`imported` 导入的真人朗读，**制作会把它整本换掉**，必须先问用户。
- `defaults.voice`：不指定时用哪个声音。
- `onlineVoices`：会用到的在线声音。不是空的就会把正文逐句发给那家服务，可能计费。

**2. 选声音**

```bash
fushi_cli tts-studio voices --json
```

只能选 `usable` 是 `true` 的；不可用的看 `problem` 和 `missing`。一个可用的都没有时，和用户商量后添加：

```bash
fushi_cli voice engines
fushi_cli voice add edge --name "旁白" --param voice=ja-JP-NanamiNeural
```

`edge` 是在线服务，例子里是日语女声；添加后可用 `fushi_cli voice voices "旁白"` 列出其他音色。想完全在本机合成，可以装 Irodori-TTS（几 GB，先问用户）：

```bash
fushi_cli models download irodori
fushi_cli models status irodori --json
fushi_cli models start irodori
```

声音包只能由用户在 app 里用「添加声音包」加入，加好后会出现在 `tts-studio voices` 里。

**3. 要不要分角色配音**

默认全书一个声音，不需要分角色就跳过这一步。要分角色，先看角色表：

```bash
fushi_cli tts-studio cast book:KEY --json
```

标说话人有两种做法。**优先自己读、自己标**，不用 AI 提供商，也不花钱：

1. 逐章导出全部句子，按原文顺序排列。看返回的 `nextOffset`，不是空的就加 `--offset` 接着取：

   ```bash
   fushi_cli tts-studio cast-lines book:KEY --section 3 --all --limit 500 --json
   ```

2. 连着前后文读完整章，判断每句对白是谁说的。不要只看引号和「某某说」：留意轮流对话、称呼、口癖和上一章的场景。拿不准的写 `unknown`，不要猜。
3. 只把要改的句子写成 JSON 文件，如 `[{"line": "3:120", "speaker": "角色名"}]`，然后整批写回。旁白写 `narrator`；角色表里还没有的人用 `--new-character` 列出：

   ```bash
   fushi_cli tts-studio cast-lines-set book:KEY "D:\cast\ch3.json" --new-character "新角色"
   ```

   有一句认不出就整批不写。可以撤销。
4. 整卷做完后，再查一遍同一个人有没有写成两个名字，以及 `cast` 里的 `review` 还剩多少。

书很长、用户愿意用 AI 提供商时，才用自动标注。`aiAssigned` 是 `false` 时标注不了，请用户在「设置 › AI」里给「有声书选角」指派提供商。`pendingSections` 是还没标过的章。

标注会把这些章的正文发给 AI 提供商，可能计费。**先问用户**，同意后才加 `--consent-upload` 和 `--yes`；建议先标要试做的那一章：

```bash
fushi_cli tts-studio annotate book:KEY --sections 3 --consent-upload --yes
fushi_cli tts-studio cast book:KEY --json
```

标注在后台跑，反复查 `cast`，等 `annotate.status` 变成 `completed`。`failed` 时看 `annotate.error`；标完的章会保留，再执行一次 `annotate` 只做剩下的。标注期间不能制作，也不能改声音和说话人；要停下用 `tts-studio annotate-cancel`。

自动标注会标错，标完要按上面的办法复核。先看拿不准的句子，单句可以直接改。`narrator` 是旁白，`unknown` 是说话人不明；角色表里没有的新角色要加 `--new-character`：

```bash
fushi_cli tts-studio cast-lines book:KEY --review --json
fushi_cli tts-studio cast-line book:KEY LINE_ID --speaker "角色名"
```

最后给角色分配声音（声音编号来自第 2 步）。没分配的角色用制作时的默认声音：

```bash
fushi_cli tts-studio cast-voice book:KEY "角色名" --voice VOICE_ID
fushi_cli tts-studio cast-voice book:KEY narrator --voice VOICE_ID
```

书属于某个系列时，默认同系列各卷都用这个声音；只改这一本加 `--scope book`。分好后，下面的制作会自动用上，`--voice` 只管没分配声音的部分。合并重复的角色目前只能请用户在 app 的「制作有声书」里做。

**4. 先试做一章**

挑一个短的正文章节（编号来自第 1 步），给用户听过再做全书。把句数、声音和会不会计费告诉用户，得到同意后才加 `--yes`：

```bash
fushi_cli tts-studio render book:KEY --sections 3 --voice VOICE_ID --yes
fushi_cli tts-studio status book:KEY --json
fushi_cli library open book:KEY
```

**5. 做其余章节**

不给 `--sections` 时，只做还没有音频的章：

```bash
fushi_cli tts-studio render book:KEY --voice VOICE_ID --yes
```

在线声音容易被限流，可以加 `--online-concurrency 1 --sentence-gap-ms 500`。任务失败或被取消后，用 `retry` 从停下的地方接着做，不要重新 `render`：

```bash
fushi_cli tts-studio retry book:KEY
```

**6. 验收**

```bash
fushi_cli tts-studio status book:KEY --json
fushi_cli tts-studio unvoiced book:KEY --json
fushi_cli tts-studio book book:KEY --json
```

- `job.status` 是 `done`。
- 该做的章 `hasAudio` 都是 `true`。
- `unvoiced` 的 `total` 是 0。不是 0 时，这些句子在成品里是静音，把句子和失败原因 `code` 告诉用户。

## B. 给音频转录并对齐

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

**4. 验收**：打开成品，请用户在开头、中间、结尾各听一处，确认文字和声音对得上。

```bash
fushi_cli library open book:KEY
```

对不上时可以重新匹配。它会改写现有对齐，先问用户：

```bash
fushi_cli audiobook rematch book:KEY --wait
```

匹配率一直很低，多半是音频和书不是同一个版本（删节版、不同译本），告诉用户，不要反复调参数。

## C. 直接挂音频和字幕

字幕支持 srt、lrc、vtt、ass、ssa、smil、json。`--audio` 可以写多次，按顺序拼接。书上已有有声书时会被替换，不能撤销，先问用户。

```bash
fushi_cli audiobook attach book:KEY --audio "D:\audio\01.mp3" --audio "D:\audio\02.mp3" --subtitle "D:\audio\book.srt" --wait
```

书还不在库里时，可以把正文、字幕、音频一起导入：

```bash
fushi_cli library import --kind audiobook "D:\books\novel.epub" "D:\audio\book.srt" "D:\audio\book.m4b" --json
```

验收方法同 B。

## D. 导入和导出成品

`.fushi-audiobook` 一个文件包含书、音频、时间轴和角色配音，换设备能直接听。

```bash
fushi_cli audiobook-package export book:KEY --out "D:\export\novel.fushi-audiobook"
fushi_cli audiobook-package show "D:\export\novel.fushi-audiobook"
fushi_cli audiobook-package import "D:\export\novel.fushi-audiobook"
```

- 导出时，同名文件会被覆盖。
- 导入前先 `show`，看会对应到哪本书、替换什么。需要替换时，用户同意后加 `--replace`。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `tts-studio voices` / `book` / `status` / `unvoiced` | `tts.studio.voices` / `tts.studio.book` / `tts.studio.status` / `tts.studio.unvoiced` |
| `tts-studio cast` / `cast-lines` | `tts.studio.cast` / `tts.studio.cast.lines` |
| `tts-studio annotate` / `annotate-cancel` | `tts.studio.cast.annotate` / `tts.studio.cast.annotate-cancel` |
| `tts-studio cast-voice` / `cast-line` / `cast-lines-set` | `tts.studio.cast.voice.set` / `tts.studio.cast.line.set` / `tts.studio.cast.lines.set` |
| `tts-studio render` / `retry` / `cancel` | `tts.studio.render` / `tts.studio.retry` / `tts.studio.cancel` |
| `audiobook transcribe` / `job` / `retry` | `library.audiobook.transcribe` / `library.audiobook.job` / `library.audiobook.job-retry` |
| `audiobook attach` / `rematch` / `task` | `library.audiobook.attach` / `library.audiobook.rematch` / `library.audiobook.task` |
| `audiobook-package export` / `show` / `import` | `audiobook.package.export` / `audiobook.package.plan` / `audiobook.package.import` |
| `models status` / `download` | `settings.model.get` / `settings.model.download` |
