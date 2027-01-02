# 制作有声漫画

先读[总入口](README.md)的规则。命令里的 `book:KEY` 换成这一卷的键。

顺序是：识别文字 → 标注演出稿（谁在说什么）→ 检查 → 给角色配声音 → 合成 → 验收。

## 必须遵守

1. **只支持本地漫画卷，一次做一卷。** 在线阅读的作品不行。
2. **重做会换掉旧成品，不能恢复。** `rendered` 是 `true` 时先问用户。
3. **标注要看图。** 你看不了图就告诉用户，不要只凭文字标。
4. **标完一定要复核**，整卷通读后再配声音和合成。
5. **不要随手加 `--force` 重新识别。** 演出稿要重标，改正过的文字也会被盖掉。
6. **`--say` 只用来改正识别错误**，不要改写台词。

## 停下来问用户

| 什么时候 | 问什么 | 得到同意后 |
|---|---|---|
| 已有有声成品 | 要不要换掉 | 继续制作 |
| 用 Google Lens 识别，或用 API 标注 | 同不同意上传页图 | `--consent-upload` |
| 没有识别模型 | 要不要下载模型 | 下载 |
| 退出码 12 | [用 API 还是自己做](ai-route.md)；用 API 至少每页一次请求 | 带上 `--ai-route` |
| 声音分配好了 | 把角色和声音的对应列给用户 | 合成 |
| 合成之前 | 多少句、是不是在线声音。这条命令没有 `--yes`，执行就开始 | `tts render` |

## 选做法

| 用户的情况 | 走哪条 |
|---|---|
| 有本地漫画，要做配音 | 从[找到这一卷](#找到这一卷)开始，按顺序做 |
| 拿到别人做好的 `.fushi-manga-audio` | [导入和导出成品](#导入和导出成品) |
| 已经做好，要改台词、说话人或声音 | [检查演出稿](#检查演出稿) → [合成整卷](#合成整卷) |

## 找到这一卷

```bash
fushi_cli library ls --kind manga --search "书名" --json
fushi_cli tts script book:KEY --json
```

`rendered` 是 `true` 说明这一卷已有有声成品，重做会换掉它且不能恢复，先问用户。

## 识别文字

```bash
fushi_cli ocr status book:KEY --json
```

`state` 是 `idle` 且 `pending` 是 0，说明已经识别过，跳到下一步。否则先识别：

```bash
fushi_cli ocr start book:KEY
fushi_cli ocr status book:KEY --json
```

- 提示没有模型时，用 `fushi_cli models ls` 查看，问过用户再下载。
- 提示要上传同意，说明当前引擎是 Google Lens，会把页图传给 Google。用户同意才加 `--consent-upload`，或用 `--engine local_onnx` 在本机识别。
- 不要随手加 `--force`：重新识别后，演出稿要重新标注，改正过的文字也会被盖掉。
- 用户开了「大模型重读」时，识别会顺带用 AI，第一次会退出码 12：按[用 API 还是自己做](ai-route.md)问用户，带上回答再执行。

识别错的字可以改，看 `ocr blocks` 给出的页图和文字，只写要改的块。带 `textOnly` 的页有用户遮住的词，不给页图，只能看文字判断，拿不准就不改。用户选了外部 AI 自己做时，重读也是这样做：

```bash
fushi_cli ocr blocks book:KEY --pages 1-20 --json
fushi_cli ocr set-blocks book:KEY --file "D:\work\blocks.json" --dry-run --json
fushi_cli ocr set-blocks book:KEY --file "D:\work\blocks.json" --json
```

文件写成 `{"pages": [{"page": 3, "revision": "读到的 revision", "blocks": [{"index": 0, "text": "改正后的文字"}]}]}`。`index` 从 0 数起。已经做好音频、文字对不上的句子列在 `outdatedAudio` 里。

## 标注演出稿

看页图，标出角色表、每句的说话人、类型和阅读顺序。这一步主要靠 AI，第一次会退出码 12：按[用 API 还是自己做](ai-route.md)问用户。用 API 至少每页一次请求，**页图会发给提供商**。

```bash
fushi_cli tts annotate book:KEY --json
```

**用户选了外部 AI 自己做**（`--ai-route agent`）时，你要能看图。看不了图就告诉用户，请用户重新选。

1. 取材料。第一次会连角色表那一步的材料一起给；一次最多 50 页，`remaining` 是还没给的页：

   ```bash
   fushi_cli tts annotation-input book:KEY --limit 10 --json
   ```

2. 按返回的 `instructions` 做。它写明了规则和输出格式，和发给提供商的要求相同。逐页打开图片文件，对照文字块判断。占位标记照抄，不要改。
3. 先做角色表，再做各页。写成 `{"roster": {...}, "pages": [{"page": 1, "revision": "读到的 revision", "lines": [...]}]}`，先检查再提交：

   ```bash
   fushi_cli tts annotation-submit book:KEY --file "D:\work\pages.json" --dry-run --json
   fushi_cli tts annotation-submit book:KEY --file "D:\work\pages.json" --json
   ```

   每页的 `landed` 说明有没有写进去，`dropped` 列出丢弃的行和原因。改对后只重交那几页。`revision` 对不上会整批拒绝（409），重新取材料再标。
4. 再取一次材料，直到没有剩下的页。

**用户选了 API** 时，先看「漫画角色与台词标注」（`mangaAudio`）用的是哪家，没有就让用户在设置里添加一家能看图的：

```bash
fushi_cli ai features
fushi_cli ai assign mangaAudio PROVIDER_ID
```

上传页图还要单独同意，`--consent-upload` 每台设备只需一次。可以先标几页试效果：

```bash
fushi_cli tts annotate book:KEY --pages 1,2,3 --ai-route api --consent-upload
fushi_cli tts annotate book:KEY --ai-route api
fushi_cli tts status book:KEY --json
```

等 `annotate.status` 变成 `completed`。`summary.failedPages` 里的页用 `--pages` 单独重标。

## 检查演出稿

不管谁标的都要复核：整卷通读，对照前后页判断是谁在说话。改错用下面的 `tts line` 和 `tts character`，不经 AI 提供商。

```bash
fushi_cli tts script book:KEY --json
fushi_cli tts page book:KEY 12 --json
```

| 字段 | 含义 | 怎么处理 |
|---|---|---|
| `needsReannotation` | 文字重新识别过，演出稿过期 | 回[标注演出稿](#标注演出稿)重新标注 |
| `unscriptedPages` | 有字但没标注的页，会静音 | 按[标注演出稿](#标注演出稿)补标这几页 |
| `unknownSpeakerLines` | 不知道谁说的句数 | 看那一页，改说话人 |
| `uncovered.speechPages` | 有像台词的文字没被读到的页 | 用 `tts page` 看 `uncovered`，再决定要不要补标 |
| `needsReviewLines` | 建议复核的句数 | 抽查 |
| `roster` | 角色表 | 同一个人出现两个名字就合并 |

常用修改，行 id 来自 `tts page`：

```bash
fushi_cli tts line book:KEY LINE_ID --speaker "角色名"
fushi_cli tts line book:KEY LINE_ID --say "正しい台詞"
fushi_cli tts line book:KEY LINE_ID --emotion anger --intensity 70
fushi_cli tts line book:KEY LINE_ID --kind skip
fushi_cli tts character book:KEY "误认的名字" --rename "正确的名字"
```

- 拿不准谁在说话时，你能看图就看原页，不能就问用户，不要猜。
- `--say` 只用来改正识别错误，不要改写台词。
- `--kind skip` 让这一句不朗读，适合招牌、拟声词。

## 给角色配声音

```bash
fushi_cli tts voices --json
fushi_cli tts character book:KEY "角色名" --voice VOICE_ID --scope series
fushi_cli tts character book:KEY narrator --voice VOICE_ID --scope series
```

- 按 `roster` 里的性别、年龄和句数 `lines`，先给台词多的角色配。把分配方案列给用户确认。
- `--scope series` 对整个系列生效，后面几卷不用再配；不加就只管这一卷。
- 没有合适的声音时，按[选声音](audiobook-tts.md#选声音)添加。

## 合成整卷

再确认一次：旧成品会不会被替换、有多少句（`audibleLines`）、用的是不是在线声音。这条命令没有 `--yes`，执行就会开始：

```bash
fushi_cli tts render book:KEY --voice VOICE_ID
fushi_cli tts status book:KEY --json
```

`--voice` 是没有单独配声音的句子用的声音。要停下来用 `fushi_cli tts render-cancel book:KEY`。

## 导入和导出成品

`.fushi-manga-audio` 包含页图、文字、演出稿、音频和角色配音，换设备能直接播放。

```bash
fushi_cli tts export book:KEY --out "D:\export\vol1.fushi-manga-audio"
fushi_cli tts export --series book:KEY --out "D:\export\series.fushi-manga-audio"
fushi_cli tts import-package "D:\export\vol1.fushi-manga-audio" --dry-run
fushi_cli tts import-package "D:\export\vol1.fushi-manga-audio"
```

导入前先 `--dry-run` 看计划。会替换已有成品时，用户同意后加 `--yes`。

把一句台词导出成片段视频（那一页的画面加那句的声音），`--line` 是 `tts page` 里的行 id：

```bash
fushi_cli tts clip book:KEY --line LINE_ID --out "D:\export\line.mp4"
```

同名文件会报错，用户同意替换后加 `--overwrite`。

## 没有命令行入口的部分

用广播剧或动画音轨给漫画配音，目前只能在 app 的「有声漫画工作台」里操作，请用户自己来。

## 验收

```bash
fushi_cli tts script book:KEY --json
fushi_cli library open book:KEY
```

- `render.status` 是 `done`，`rendered` 是 `true`。
- `silentLines` 是 0。不是 0 时，原因在 `silentBy`；修好声音后再运行一次 `tts render`：没变的句子沿用旧音频，只重做静音和改过的句子。
- 改过演出稿或换过声音后，也用 `tts render` 更新成品。
- `unscriptedPages` 是空的，或者剩下的页用户认可不读。
- 请用户听几页。某一句念得不好就换个种子重来，整个角色不好就按角色重来：

```bash
fushi_cli tts regenerate book:KEY LINE_ID
fushi_cli tts regenerate-character book:KEY "角色名" --dry-run
fushi_cli tts regenerate-character book:KEY "角色名"
```

换句子的声音文件（用户自己录的，或别的工具合成的），先预检再换：

```bash
fushi_cli tts replace book:KEY LINE_ID="D:\voice\line.wav" --dry-run
fushi_cli tts replace book:KEY LINE_ID="D:\voice\line.wav"
```

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `ocr status` / `start` | `library.ocr.status` / `library.ocr.start` |
| `tts script` / `page` / `status` / `voices` | `tts.manga.script` / `tts.manga.page` / `tts.manga.status` / `tts.voices` |
| `ocr blocks` / `set-blocks` | `library.ocr.blocks.get` / `library.ocr.blocks.set` |
| `tts annotate` | `tts.manga.annotate` |
| `tts annotation-input` / `annotation-submit` | `tts.manga.annotation.input` / `tts.manga.annotation.submit` |
| `tts line` / `character` | `tts.manga.line.edit` / `tts.manga.character.edit` |
| `tts render` / `render-cancel` | `tts.manga.render` / `tts.manga.render-cancel` |
| `tts regenerate` / `regenerate-character` / `replace` | `tts.manga.line.regenerate` / `tts.manga.character.regenerate` / `tts.manga.lines.replace` |
| `tts export` / `import-package` | `tts.manga.export` / `tts.manga.import-package` |
| `tts clip` | `tts.manga.export.clip` |
