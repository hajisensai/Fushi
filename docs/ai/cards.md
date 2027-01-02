# 词典、制卡、复习

先读[总入口](README.md)的规则。

## 必须遵守

1. **例句必须是原文里真实出现的句子**，不要自己编。
2. **先做一张，用户在 Anki 里看过字段，再做其余的。**
3. **读音按句子判断，拿不准就问。**
4. **批量修改先 `--dry-run`**，把条数和样例给用户看。
5. **删卡撤不回来**，连同复习进度一起删。用户点名要删才删。
6. **不用影响整个复习库的命令。** `srs rebuild`、`srs retained-delete`、`srs conflict-keep` 要用户点名。

## 停下来问用户

| 什么时候 | 问什么 | 得到同意后 |
|---|---|---|
| 要换牌组或笔记类型 | 换成哪个 | `anki set` |
| 第一张卡做好了 | 字段对不对 | 做其余的 |
| 已有同词卡片 | 更新那张，还是另做一张 | `--update-existing` 或 `--allow-duplicate` |
| 同一个词有几张卡 | 列出牌组和例句，要改哪张 | `anki edit` |
| 批量修改 | 预演的条数和样例对不对 | 去掉 `--dry-run` |

## 选做法

| 用户想要 | 走哪条 |
|---|---|
| 装词典、查不到词 | [装词典](#装词典) |
| 把词做成卡片，改已有的卡 | [制卡](#制卡) |
| 整理 Fushi 自带复习库的笔记 | [整理复习笔记](#整理复习笔记) |
| 看学了多少 | [看学习情况](#看学习情况) |

## 装词典

```bash
fushi_cli dict ls --json
fushi_cli dict recommended --json
fushi_cli dict install --defaults --wait --json
fushi_cli dict import "D:\dicts\dict.zip"
fushi_cli dict search "食べる" --json
```

装完用一个常见词查一次，确认能出释义。用户觉得顺序不对时用 `dict order` 调整。

## 制卡

**1. 确认目标**：先看 Anki 是否可用、当前的牌组和笔记类型。换牌组前问用户：

```bash
fushi_cli anki status --json
fushi_cli anki decks --json
fushi_cli anki models --json
fushi_cli anki set --deck "日语" --model "Lapis"
```

**2. 先做一张**，让用户在 Anki 里看过字段，再做其余的：

```bash
fushi_cli anki duplicate "食べる" --json
fushi_cli anki mine --word "食べる" --sentence "ご飯を食べる。" --source "书名" --json
```

- 例句必须是原文里真实出现的句子，不要自己编。
- 同形词有几个读音时，按句子判断并用 `--reading` 指定。读音拿不准就问用户。
- 已有同词卡片时默认不重复做：用户要更新那张就加 `--update-existing`，要另做一张才加 `--allow-duplicate`。
- 正在播放的视频用 `video mine WORD`，游戏用 `game mine WORD`，会带上画面和声音。

**3. 检查没发出去的卡**：Anki 没开时，卡片会先排队：

```bash
fushi_cli anki pending --json
fushi_cli anki send
```

**4. 改、删已有的卡**：先查出是哪一张，再按编号和收藏操作：

```bash
fushi_cli anki find "食べる" --json
fushi_cli anki edit NOTE_ID --collection "COLLECTION" --field "Sentence=ご飯を食べる。" --json
fushi_cli anki delete NOTE_ID --collection "COLLECTION" --yes
```

- 同一个词有几张时，把牌组和例句列给用户选，不要自己挑。
- 字段内容是 HTML。结果里 `truncatedFields` 列出的字段没给全，改它们之前先加 `--full` 读全文。
- 删卡会连同复习进度一起删，撤不回来。用户点名要删才删。

## 整理复习笔记

这些命令改的是 Fushi 自带的复习库，不是 Anki。批量修改一律先 `--dry-run`，把条数和样例给用户看：

```bash
fushi_cli srs decks --json
fushi_cli srs notes "deck:日语 食べる" --json
fushi_cli srs find-replace "旧文字" "新文字" --q "deck:日语" --in-field Sentence --dry-run --json
fushi_cli srs set-field Hint --value "提示" --note NOTE_ID --dry-run --json
fushi_cli srs card-type sentence --q "deck:日语" --dry-run --json
```

- **重复笔记**：`srs conflicts` 列出疑似重复。逐组比较字段，确认是同一个词的同一个意思才合并，保留内容更全的那条。同形不同义的标成不重复：

  ```bash
  fushi_cli srs conflicts --json
  fushi_cli srs merge KEEP_NOTE_ID OTHER_NOTE_ID
  fushi_cli srs not-duplicate NOTE_ID1 NOTE_ID2
  ```

- `srs rebuild`、`srs retained-delete`、`srs conflict-keep` 影响整个复习库或不能撤销，用户没点名就不要用。

## 看学习情况

```bash
fushi_cli srs stats --json
fushi_cli stats show --json
```

只报告数据里有的内容，不要推测用户的水平。

## 验收

- 词典：用一个常见词查得到释义。
- 制卡：`anki pending` 是空的，卡片都进了用户选的牌组。
- 批量修改：实际改的条数和预演一致。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `dict ls` / `recommended` / `install` / `import` / `search` | `dict.list` / `dict.recommended.list` / `dict.install` / `dict.import` / `dict.search` |
| `anki status` / `decks` / `models` / `set` | `anki.status` / `anki.deck.list` / `anki.model.list` / `anki.settings.set` |
| `anki duplicate` / `mine` / `pending` / `send` | `anki.duplicate.check` / `anki.mine` / `anki.pending.list` / `anki.pending.send` |
| `anki find` / `edit` / `delete` | `anki.note.find` / `anki.note.update` / `anki.note.delete` |
| `srs decks` / `notes` / `stats` / `conflicts` | `srs.decks.list` / `srs.notes.search` / `srs.stats` / `srs.conflicts.list` |
| `srs find-replace` / `set-field` / `card-type` | `srs.notes.find-replace` / `srs.notes.set-field` / `srs.notes.card-type` |
