# 用语音合成制作有声书

先读[总入口](README.md)的规则。命令里的 `book:KEY` 换成 `library ls` 给出的键。

只支持 EPUB，PDF 不行。顺序是：看书的情况 → 选声音 → 分角色（可以跳过）→ 试做一章 → 做其余章节 → 验收。

## 必须遵守

1. **先试做一章，用户听过满意再做全书。**
2. **导入的真人朗读会被整本换掉。** `audiobook` 是 `imported` 时必须先问用户。
3. **在线声音会把正文逐句发给那家服务，可能计费。** 先报句数。
4. **失败或取消后用 `retry` 接着做**，不要重新 `render`。
5. **不要自己去网上找真人或角色的声音。** 录音来源由用户决定。

## 停下来问用户

| 什么时候 | 问什么 | 得到同意后 |
|---|---|---|
| 已经有有声书 | 要不要换掉 | 继续制作 |
| 没有可用的声音 | 用在线声音，还是装本机引擎（几 GB） | `voice add`、`models download irodori` |
| 要不要分角色 | 全书一个声音，还是分角色配音 | [标说话人](audiobook-cast.md) |
| 试做之前 | 句数、用哪个声音、会不会计费 | `render --sections ... --yes` |
| 做全书之前 | 试做的那章听过了吗，满意吗 | `render --yes` |

## 看书的情况

```bash
fushi_cli library ls --kind book --search "书名" --json
fushi_cli tts-studio book book:KEY --json
```

重点看这几项：

- `chapters`：各章的编号 `section`、句数，以及有没有音频 `hasAudio`。
- `audiobook`：`none` 没有；`generated` 以前合成的，这次只换所做的章；`imported` 导入的真人朗读，**制作会把它整本换掉**，必须先问用户。
- `defaults.voice`：不指定时用哪个声音。
- `onlineVoices`：会用到的在线声音。不是空的就会把正文逐句发给那家服务，可能计费。

## 选声音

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

## 分角色配音

默认全书一个声音，不需要分角色就跳过这一步。要分角色，先按[标说话人](audiobook-cast.md#标说话人)把要试做的那一章标好并复核，再回来分配声音。

给角色分配声音（声音编号来自[选声音](#选声音)）。没分配的角色用制作时的默认声音：

```bash
fushi_cli tts-studio cast-voice book:KEY "角色名" --voice VOICE_ID
fushi_cli tts-studio cast-voice book:KEY narrator --voice VOICE_ID
```

书属于某个系列时，默认同系列各卷都用这个声音；只改这一本加 `--scope book`。分好后，下面的制作会自动用上，`--voice` 只管没分配声音的部分。重复的角色用 `cast-lines-set` 文件里的 `merge` 合并。

## 试做一章

挑一个短的正文章节（编号来自[看书的情况](#看书的情况)），给用户听过再做全书。把句数、声音和会不会计费告诉用户，得到同意后才加 `--yes`：

```bash
fushi_cli tts-studio render book:KEY --sections 3 --voice VOICE_ID --yes
fushi_cli tts-studio status book:KEY --json
fushi_cli library open book:KEY
```

## 做其余章节

不给 `--sections` 时，只做还没有音频的章：

```bash
fushi_cli tts-studio render book:KEY --voice VOICE_ID --yes
```

在线声音容易被限流，可以加 `--online-concurrency 1 --sentence-gap-ms 500`。任务失败或被取消后，用 `retry` 从停下的地方接着做，不要重新 `render`：

```bash
fushi_cli tts-studio retry book:KEY
```

## 验收

```bash
fushi_cli tts-studio status book:KEY --json
fushi_cli tts-studio unvoiced book:KEY --json
fushi_cli tts-studio book book:KEY --json
```

- `job.status` 是 `done`。
- 该做的章 `hasAudio` 都是 `true`。
- `unvoiced` 的 `total` 是 0。不是 0 时，这些句子在成品里是静音，把句子和失败原因 `code` 告诉用户。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `tts-studio voices` / `book` / `status` / `unvoiced` | `tts.studio.voices` / `tts.studio.book` / `tts.studio.status` / `tts.studio.unvoiced` |
| `tts-studio cast-voice` / `cast-line` / `cast-lines-set` | `tts.studio.cast.voice.set` / `tts.studio.cast.line.set` / `tts.studio.cast.lines.set` |
| `tts-studio render` / `retry` / `cancel` | `tts.studio.render` / `tts.studio.retry` / `tts.studio.cancel` |
| `voice-pack ls` / `add` / `edit` / `rm` | `tts.voice-pack.list` / `tts.voice-pack.add` / `tts.voice-pack.update` / `tts.voice-pack.delete` |
| `models status` / `download` | `settings.model.get` / `settings.model.download` |
