# 命令参考

各流程共用的说明，遇到时再查。

## 条目键

几乎每条命令都要一个键，从 `library ls` 取，不要自己拼：

```bash
fushi_cli library ls --search "书名" --json
fushi_cli library ls --kind manga --json
fushi_cli collection ls --json
```

| 键 | 是什么 |
|---|---|
| `book:<bookKey>` | EPUB、PDF、漫画 |
| `srt:<uid>` | 只有音频和字幕、没有正文的字幕书 |
| `video:<bookUid>` | 视频。命令写 `<bookUid>` 时，去掉前面的 `video:` |
| 合集 id（数字） | 一季动画、一个系列；从 `collection ls` 取 |

库里还没有这个文件时先导入，返回结果里带新条目的键：

```bash
fushi_cli library import "D:\books\novel.epub" --json
```

## 等长任务

转录、标注、制作都在后台跑，命令会立刻返回。**每类任务有自己的查询命令**，别混用：

| 任务 | 查进度 | 结束状态 |
|---|---|---|
| 有声书转录 | `fushi_cli audiobook job <id>` | `done` / `failed` / `cancelled` |
| 挂音频、重新匹配 | `fushi_cli audiobook task <id> --wait` | `done` / `failed` / `cancelled` |
| 小说有声书制作 | `fushi_cli tts-studio status <key>` | `done` / `failed` / `cancelled` |
| 漫画标注 | `fushi_cli tts status <key>` 的 `annotate` | `completed` / `cancelled` / `aborted` / `failed` |
| 漫画配音 | `fushi_cli tts status <key>` 的 `render` | `done` / `failed` / `cancelled` |
| 漫画 OCR | `fushi_cli ocr status <key>` | `done` / `failed` / `cancelled`；没有任务时是 `idle` |
| 字幕生成、补齐 | `fushi_cli video job <id> --wait` | `succeeded` / `failed` / `cancelled` |
| 模型下载 | `fushi_cli models status asr ja` | 看返回的状态和进度 |

- 一本书或一卷漫画可能要跑几十分钟到几小时。隔几分钟查一次，不要连续刷。
- 失败时先读返回里的 `error`，解决原因后再重试。同样的错误出现两次就停下来告诉用户。

## 看懂退出码

给程序读的输出加 `--json`。退出码：

| 退出码 | 含义 | 怎么办 |
|---|---|---|
| 0 | 成功 | 继续 |
| 1 | Fushi 拒绝或请求失败 | 读错误文字，通常写明了缺什么 |
| 11 | 批量操作只成了一部分 | 看输出里的失败明细 |
| 12 | 要用户先选用 API 还是外部 AI 自己做 | 按[用 API 还是自己做](ai-route.md)问用户，带上回答再执行 |
| 64 | 命令写错 | 加 `--help` 看用法 |
| 69 | Fushi 没运行或找不到 | 运行 `fushi_cli start` |
| 75 | 还没就绪，或内容在你读取之后变过 | 看错误文字：前者稍后再试，后者重新读取 |
| 77 | 鉴权失败 | 让用户检查 |

## 查操作目录

不要猜命令。先搜操作目录，再看参数，最后调用：

```bash
fushi_cli op ls 字幕
fushi_cli op describe video.subtitle.fill
fushi_cli op call library.ocr.status
```

- `op describe` 会写明参数、风险级、能不能撤销、会不会用到 AI。`op call --yes` 等于替用户同意所有确认项，规则见[总入口](README.md#必须遵守)。
- 任何命令加 `--help` 都能看用法，不需要 Fushi 在运行。
- 通过 `op call` 和 MCP 做的写操作有记录：`fushi_cli ai log` 查看，`fushi_cli ai undo <id>` 撤销可撤销的那些。

## MCP 对照

工具名是操作 id 把 `.` 换成 `__`，例如 `tts.manga.render` → `tts__manga__render`。

| 命令 | 操作 id |
|---|---|
| `library ls` / `import` | `library.item.list` / `library.item.import` |
| `collection ls` | `library.collection.list` |
