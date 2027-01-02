# 玩 galgame：取台词、配语音、制卡

先读[总入口](README.md)的规则。

只支持 Windows。目标是：游戏里每出一句台词，Fushi 都能拿到文字和这句的语音。

## 必须遵守

1. **按顺序做**：启动 → 选文本线程 → 核对语音 → 制卡。前一步没确认，不做后一步。
2. **先试文本线程，所有线程都不对才改用画面识别。**
3. **选完线程请用户再点两句**，确认读到的和画面一致。
4. **你听不到声音。** 语音对不对由用户听过判断。

## 停下来问用户

| 什么时候 | 问什么 | 得到同意后 |
|---|---|---|
| 已有别的游戏在捕获 | 要不要结束那一局 | `--replace` |
| 要看台词线程 | 请用户在游戏里往下点几句 | `game threads` |
| 要核对语音 | 请用户听 `line-preview` 放的声音 | 换音轨，或继续 |
| 第一张卡做好了 | 画面和声音对不对 | 做其余的 |

## 启动

```bash
fushi_cli game ls --json
fushi_cli game launch GAME_ID --json
```

游戏不在库里时先导入：`library import "D:\games\title\game.exe" --kind game`。游戏已经开着时改用附着：

```bash
fushi_cli game windows --json
fushi_cli game attach --pid 1234 --json
```

已有别的游戏在捕获时，加 `--replace` 会结束那一局，先问用户。

## 选文本线程

请用户在游戏里往下点几句，然后：

```bash
fushi_cli game status --json
fushi_cli game threads --json
fushi_cli game select THREAD_KEY
fushi_cli game text --limit 5 --json
```

选内容是完整台词的那条，不要选菜单、人名、重复字或乱码。选完再请用户点两句，确认读到的和画面一致。

- 启动失败或乱码：试 `game config GAME_ID --locale on`，下次启动生效。
- 所有线程都不对：改用画面识别。`--area` 是对话框在窗口里的位置（左、上、宽、高，取 0～1）：

  ```bash
  fushi_cli game screenshot --json
  fushi_cli game ocr-start --pid 1234 --area 0.05,0.7,0.9,0.25
  fushi_cli game ocr-region --binarize
  ```

## 核对语音

```bash
fushi_cli game line-preview LINE_ID --play
fushi_cli game line-tracks LINE_ID --json
fushi_cli game line-track LINE_ID 140234
```

- 台词 id 来自 `game text`，最后那个数字是 `line-tracks` 列出的音轨 `ptr`。你听不到声音，请用户听过再判断对不对。
- 混进背景音乐时，用 `game tracks` 找到那条音轨，再用 `game track-exclude <ptr>` 排除。
- 某一句没录到：`game recapture LINE_ID start`，请用户在游戏里重播，再 `game recapture LINE_ID finish`。

## 制卡

```bash
fushi_cli game mine "単語" --line LINE_ID --json
```

先做一张请用户检查画面和声音，规则同 [cards.md](cards.md)。

## 结束

`game stop` 停止捕获并记下这次的游玩时长。游戏资料和封面见 [library.md](library.md)。

## 验收

- 连着两三句，读到的文字和画面一致。
- 用户听过，语音是这一句的，没有混进背景音乐。
- 做的卡片画面和声音都对。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `game ls` / `launch` / `windows` / `attach` / `stop` | `game.list` / `game.launch` / `game.window.list` / `game.attach` / `game.stop` |
| `game status` / `threads` / `select` / `text` | `game.status` / `game.thread.list` / `game.thread.select` / `game.text` |
| `game config` / `screenshot` / `ocr-start` / `ocr-region` | `game.config.set` / `game.screenshot` / `game.ocr.start` / `game.ocr.region.set` |
| `game line-preview` / `line-tracks` / `line-track` / `recapture` | `game.line.preview` / `game.line.tracks` / `game.line.track.set` / `game.line.recapture` |
| `game tracks` / `track-exclude` / `mine` | `game.track.list` / `game.track.exclude` / `game.mine` |
