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

只支持 EPUB，PDF 不行。整个过程是：准备声音 → 标说话人 → 给角色配声音 → 试做一章 → 做全书 → 验收。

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

想要某个角色的声音，可以用现成的录音做一个声音包（只在桌面版，合成要先下载本机的 Irodori v4 Large 模型：`fushi_cli models download irodori --model large`）：

```bash
fushi_cli voice-pack add "角色名" --group "平常=D:/voice/1.wav" --group "平常=D:/voice/2.wav" --json
fushi_cli voice-pack ls --json
```

- 参考音频用几段干净的短句，合计约 30 秒。不同语气可以分成几组，每组是一个可选的声音。录音来源由用户决定，不要自己去网上找真人或角色的声音。
- 有训练好的 LoRA 时加 `--adapter <目录>`，目录里要有 `adapter_model.safetensors`。先听只用参考音频的效果，不像时再考虑训练：需要显卡和干净台词（7 分钟以上且 75 条以上才适合正常训练，1050 步约 45 分钟），步骤见 [LoRA 训练流程](../agent/voice-lora-training.md)。
- Fushi 只记路径、不复制文件，添加后不要移动或改名。`missingFiles` 不是空的就是文件找不到了。
- 返回的 `voices` 就是声音 id，也会出现在 `tts-studio voices` 里。改用 `voice-pack edit`，移除用 `voice-pack rm`（只移出清单，不删音频）。经 MCP 或 `op call` 做的这些改动可以撤销。

**3. 要不要分角色配音**

默认全书一个声音，不需要分角色就跳过这一步。要分角色，先看角色表：

```bash
fushi_cli tts-studio cast book:KEY --json
```

`pendingSections` 是还没标过的章，`characters` 是已知的角色（`fromSeries` 的是同系列别的卷里的人），`narrators` 是各章的第一人称叙述者。

标说话人用下面的命令。它主要靠 AI，第一次会退出码 12：按[API 还是外部 AI 自己做](README.md#api-还是外部-ai-自己做)问用户，带上回答再执行。建议先只标要试做的那一章：

```bash
fushi_cli tts-studio annotate book:KEY --sections 3 --json
```

**用户选了外部 AI 自己做**（`--ai-route agent`）时，Fushi 不标，由你一章一章做：

1. 导出整章的句子，按原文顺序排列。`nextOffset` 不是空的就加 `--offset` 接着取：

   ```bash
   fushi_cli tts-studio cast-lines book:KEY --section 3 --all --limit 500 --json
   ```

   每句有 `lineId`、`rev`（写回时原样带上）、`text`；`dialogue` 是 `true` 的在引号里，每一句都要给出答案。`[[SETTING_...]]` 是用户遮住的词，照抄，不要改。

2. 连着前后文读完整章，判断每句对白是谁说的。不要只看引号和「某某说」：留意轮流对话、称呼、口癖和上一章的场景。拿不准的写 `unknown`，不要猜；引号里其实没人念的（书名、招牌）写 `narrator`。
3. 写成 JSON 文件，角色和句子放在一起：

   ```json
   {
     "characters": [
       {"op": "add", "name": "角色名", "aliases": ["别名"], "gender": "female", "age": "teen", "desc": "一句话说明性格和说话方式"},
       {"op": "update", "name": "主角", "pov": true, "self": ["我"], "section": 3},
       {"op": "merge", "name": "多出来的名字", "into": "角色名"}
     ],
     "lines": [
       {"line": "3:120", "rev": "读到的 rev", "speaker": "角色名", "kind": "shout", "emotion": "anger", "intensity": 70, "tone": "压低声音", "confidence": 0.9, "evidence": "explicit"}
     ]
   }
   ```

   - `characters` 只写有变化的人。`gender`、`age` 不知道就不写；只补空的，不会盖掉已有内容。「我」「僕」这类自称不是名字：这一章是第一人称时，给叙述者写 `pov`、`self`、`section`。
   - `lines` 里 `line`、`rev`、`speaker` 必填。`speaker` 用角色表里的名字；旁白 `narrator`，不明 `unknown`。
   - 其余可以不写：`kind` 是 `spoken`、`shout`、`mutter`、`thought`、`monologue`；`emotion` 见 [E](#e-精修说话人头像表情未对齐的句子)，`intensity` 是它的强度 0～100；`beat` 是句后多停几毫秒；`tone` 是一句语气说明，用书的语言；`confidence` 是把握 0～1；`evidence` 是依据：`explicit` 写明了是谁，`anaphoric` 用代词或称呼指到，`implicit` 靠推断。

4. 先检查，再写回。整章读完就用 `--finished-sections` 标成已标注，漏标的对白会记成不明，等人复核：

   ```bash
   fushi_cli tts-studio cast-lines-set book:KEY "D:\cast\ch3.json" --annotation --finished-sections 3 --dry-run --json
   fushi_cli tts-studio cast-lines-set book:KEY "D:\cast\ch3.json" --annotation --finished-sections 3 --json
   ```

   - 有一句的行 id、说话人、类型或情绪认不出，整批不写；改对再提交。
   - `rejected` 是退回的句子，附现在的样子 `current`。`changed_since_read` 要重新看那句再提交，那一章也还没标成已标注；`edited_by_user` 是用户手改过的，保持原样。
   - `rejectedCharacters` 是没收的角色和原因。
   - 一定要加 `--annotation`：不加就会当成用户手改，以后不再参与复核和重新标注。

5. 整卷做完后，再查一遍同一个人有没有写成两个名字，以及 `cast` 里的 `review` 还剩多少。

**用户选了 API** 时，还要单独同意发送正文才加 `--consent-upload`。没有指派提供商（`aiAssigned` 是 `false`）时，请用户在「设置 › AI」里给「有声书选角」指派：

```bash
fushi_cli tts-studio annotate book:KEY --sections 3 --ai-route api --consent-upload
fushi_cli tts-studio cast book:KEY --json
```

标注在后台跑，反复查 `cast`，等 `annotate.status` 变成 `completed`。`failed` 时看 `annotate.error`；标完的章会保留，再执行一次 `annotate` 只做剩下的。标注期间不能制作，也不能改声音和说话人；要停下用 `tts-studio annotate-cancel`。

两种做法都会标错，标完要复核。先看拿不准的句子，单句可以直接改；角色表里没有的新角色要加 `--new-character`：

```bash
fushi_cli tts-studio cast-lines book:KEY --review --json
fushi_cli tts-studio cast-line book:KEY LINE_ID --speaker "角色名"
```

最后给角色分配声音（声音编号来自第 2 步）。没分配的角色用制作时的默认声音：

```bash
fushi_cli tts-studio cast-voice book:KEY "角色名" --voice VOICE_ID
fushi_cli tts-studio cast-voice book:KEY narrator --voice VOICE_ID
```

书属于某个系列时，默认同系列各卷都用这个声音；只改这一本加 `--scope book`。分好后，下面的制作会自动用上，`--voice` 只管没分配声音的部分。重复的角色用 `cast-lines-set` 文件里的 `merge` 合并。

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

字幕书（正文就是字幕的书）可以在现有音频后面再接一段，已有的内容、进度和收藏都保留。`--subtitle` 只要新增那段的字幕，时间从 0 开始；没有就先只转录新增的音频：

```bash
fushi_cli audiobook attach srt:UID --append --audio "D:\audio\part2.mp3" --subtitle "D:\audio\part2.srt" --wait
```

书还不在库里时，可以把正文、字幕、音频一起导入：

```bash
fushi_cli library import --kind audiobook "D:\books\novel.epub" "D:\audio\book.srt" "D:\audio\book.m4b" --json
```

验收方法同 B。

## D. 导入和导出成品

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

## E. 精修：说话人、头像、表情、未对齐的句子

下面这些 Fushi 不会请求 AI 提供商，都由你读内容、用命令写回。说话人用 `tts-studio cast-lines` 导出、`tts-studio cast-lines-set` 写回，步骤见 [A 的第 3 步](#a-用语音合成制作)。用户要你改定的句子不加 `--annotation`，这样以后自动标注不会再动它们。没对齐的句子用 `tts-studio cue-lines` 列出、`tts-studio cue-lines-set` 写回，见下面。

- **复核说话人**：按卷通读，不要只看单句或「」规则。先列出全书角色、别名、口癖和自称，再逐章核对。重点看：连续对话中途换人、没有提示语的对白、引用别人的话、心里话、多人合声。分给几个 AI 同时做时，角色表给同一份，并附上前一章结尾。拿不准的标出来，不要硬猜。
- **补头像**：先补台词多、书里有明确形象的角色，从本书插画里框脸。没有形象的配角保留文字图标，不要拿别的角色或别的作品的图顶替。做法见下面。
- **表情**：微笑、大笑、难过、生气各一张，必须是同一个角色的图。没有合适的图就不加，会一直显示普通头像。
- **逐句情绪**：决定播放时用哪张表情。`cast-lines` 里的 `emotion` 就是它；要改就在 `cast-lines-set` 的文件里给那句加上，`speaker` 照写：

  ```json
  [{"line": "3:120", "rev": "读到的 rev", "speaker": "角色名", "emotion": "joy"}]
  ```

  - `joy` 显示微笑（念的就是笑声时显示大笑），`sadness` 难过，`anger` 生气。`neutral`、`surprise`、`fear`、`disgust`、`embarrassment`、`tenderness`、`tension` 没有对应的表情，显示普通头像。没标的句子只有「ありがとう」「あはは」这类固定短句会出表情。
  - **情绪也会改变合成的语气**：下次制作时这句会按它来念。所以按台词真实的情绪标，不要只为了出表情而标；已经做好的音频不变，要重新制作那一章才会听出来。`tone` 是另外的语气说明，只有加 `--annotation` 才能改，和新情绪矛盾时告诉用户。
  - 不写 `emotion` 就不改，写 `none` 清掉。这样写回的句子都算用户改过，以后自动标注不会再动。表情不会每句都出，两次之间至少隔 10 秒。
- **没对齐的句子**：先分成三类：报幕（书名、章名、制作人员、出版信息）、正文里有但没匹配上的句子、正文里没有的加词。第二类先用 `audiobook rematch` 重新匹配。剩下的列出来，按前后文判断说话人，报幕归旁白 `narrator`：

  ```bash
  fushi_cli tts-studio cue-lines book:KEY --limit 500 --json
  fushi_cli tts-studio cue-lines book:KEY --section 3 --all --json
  fushi_cli tts-studio cue-lines-set book:KEY "D:\cast\cues.json" --dry-run --json
  fushi_cli tts-studio cue-lines-set book:KEY "D:\cast\cues.json" --json
  ```

  ```json
  [{"cue": "0:12340:57", "rev": "读到的 rev", "speaker": "narrator"}]
  ```

  - `--all` 连对上正文的也列（`aligned` 是 `true`），看前后文用；写回时会跳过它们，它们的说话人用 `cast-lines-set` 改。
  - `speaker` 用角色表里的名字；还没有的角色加 `--new-character`；写 `null` 清掉。`emotion` 的写法同上。
  - `rejected` 是退回的：`changed_since_read` 重新读再提交，`aligned` 是重新匹配后已经对上正文了。
  - 只影响播放时显示的名字、气泡和头像，不影响合成。用户换了一份字幕之后，文字或时间不一样的要重新写。

**补头像和表情图**

1. 看谁还没有头像。`characters` 里每个角色都有 `lines`（台词数）和 `avatars`（已有的头像，空的就是没有）。按台词数从多到少做：

   ```bash
   fushi_cli tts-studio cast book:KEY --json
   ```

2. 列出书内插画，逐张打开 `path` 指的图片看是谁。`volumes` 列出同系列各卷，看别的卷加 `--volume book:另一卷`：

   ```bash
   fushi_cli tts-studio cast-images book:KEY --json
   ```

   靠图里的文字、前后正文和角色说明（发色、服装、年龄）确认身份。认不准就不设，记下来问用户。

3. 设头像。`--crop` 是正方形裁剪框 `左,上,边长`，按原图像素（`width`、`height` 是原图尺寸），框住整张脸并留一点边；不给就取正中的方块：

   ```bash
   fushi_cli tts-studio cast-avatar book:KEY "角色名" --illustration 3 --crop 420,180,360
   fushi_cli tts-studio cast-avatar book:KEY "角色名" --image "D:\cast\alice.png"
   ```

   - 设完打开返回的 `path` 看一眼裁得对不对，不对就换个框再设一次，会换掉同一起点的那张。
   - 书属于某个系列时默认全系列都用；只用在这一本加 `--scope book`。
   - 插画从它所在的卷和章起用，本机图片从本书开头起用。角色后来换了造型，就再设一张，用 `--start-volume`、`--start-section` 指定从哪里起用。只有一张时，前后都用它。

4. 设表情图。表情是 `smile`（微笑）、`laugh`（大笑）、`sad`（难过）、`angry`（生气），播放时自动换上。取图的参数和头像一样；角色有几张头像时，用 `--avatar` 指明是哪一张（`cast` 里的 `avatar`）：

   ```bash
   fushi_cli tts-studio cast-mood book:KEY "角色名" smile --illustration 5 --crop 300,90,340
   ```

   表情图属于那一张头像，换头像后要重新设，所以先把头像定下来。

5. 移除用 `cast-avatar-rm`（连同它的表情图）和 `cast-mood-rm`。经 MCP 或 `op call` 做的这些改动都可以撤销，换下来的图片保留 30 天。

做完再看一遍 `cast`：`missing` 是 `true` 的头像图片文件丢了，要重新设。请用户打开书播放一段，确认头像和表情都对。导出的 `.fushi-audiobook` 会带上头像和表情图。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `tts-studio voices` / `book` / `status` / `unvoiced` | `tts.studio.voices` / `tts.studio.book` / `tts.studio.status` / `tts.studio.unvoiced` |
| `tts-studio cast` / `cast-lines` | `tts.studio.cast` / `tts.studio.cast.lines` |
| `tts-studio annotate` / `annotate-cancel` | `tts.studio.cast.annotate` / `tts.studio.cast.annotate-cancel` |
| `tts-studio cast-voice` / `cast-line` / `cast-lines-set` | `tts.studio.cast.voice.set` / `tts.studio.cast.line.set` / `tts.studio.cast.lines.set` |
| `tts-studio cue-lines` / `cue-lines-set` | `tts.studio.cast.cues` / `tts.studio.cast.cues.set` |
| `tts-studio cast-images` | `tts.studio.cast.illustrations` |
| `tts-studio cast-avatar` / `cast-avatar-rm` | `tts.studio.cast.avatar.set` / `tts.studio.cast.avatar.remove` |
| `tts-studio cast-mood` / `cast-mood-rm` | `tts.studio.cast.avatar.mood.set` / `tts.studio.cast.avatar.mood.remove` |
| `tts-studio render` / `retry` / `cancel` | `tts.studio.render` / `tts.studio.retry` / `tts.studio.cancel` |
| `voice-pack ls` / `add` / `edit` / `rm` | `tts.voice-pack.list` / `tts.voice-pack.add` / `tts.voice-pack.update` / `tts.voice-pack.delete` |
| `audiobook transcribe` / `job` / `retry` | `library.audiobook.transcribe` / `library.audiobook.job` / `library.audiobook.job-retry` |
| `audiobook attach` / `rematch` / `task` | `library.audiobook.attach` / `library.audiobook.rematch` / `library.audiobook.task` |
| `audiobook export-m4b` / `export-srt` / `export-transcript` | `audiobook.export.m4b` / `audiobook.export.srt` / `audiobook.export.transcript` |
| `audiobook cues` / `clip` | `audiobook.cues` / `audiobook.export.clip` |
| `audiobook-package export` / `show` / `import` | `audiobook.package.export` / `audiobook.package.plan` / `audiobook.package.import` |
| `models status` / `download` | `settings.model.get` / `settings.model.download` |
