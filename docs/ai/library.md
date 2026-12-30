# 整理媒体库

导入文件、认准作品、补封面和资料、归合集。归类用 API 还是你自己做，先按[API 还是你自己做](README.md#api-还是你自己做)问用户。

## 1. 导入

```bash
fushi_cli library import "D:\books" --kind book --json
fushi_cli library source-add "D:\video" --kind video
fushi_cli library sources --json
fushi_cli library scan
```

长期存放视频或书的文件夹用 `source-add`，以后新文件能扫描进来。同名条目默认跳过，要留副本才加 `--duplicate suffix`。

## 2. 归合集

用户选 API 时，运行 `library organize` 或 `library curate`，再看结果。下面是你自己做的方法。

**先看整库**，再按类看细节。结果分页，用返回的 `nextOffset` 继续：

```bash
fushi_cli library map --json
fushi_cli library map --view video --json
fushi_cli library map --view books --offset 400 --json
```

**写变更集**：一个 JSON 文件，条目和合集的引用都从地图里抄，每条写明理由：

```json
{
  "changes": [
    {"op": "move", "items": ["<条目引用>"], "to": "new:作品名", "why": "同一部的第 1、2 季"},
    {"op": "merge", "into": "C12", "from": ["C30"], "why": "同一系列重复的合集"},
    {"op": "rename", "collection": "C12", "name": "作品名", "why": "原名是文件夹名"}
  ]
}
```

还有 `dissolve`（拆散合集）、`link` / `unlink` / `relink`（作品关系）。

**先预演，再提交**：

```bash
fushi_cli library apply-changes "D:\work\changes.json" --dry-run --json
fushi_cli library apply-changes "D:\work\changes.json" --json
fushi_cli library organize-history --json
```

- 把预演结果给用户看，同意后再提交。被拒的改动在 `skipped` 里，写着原因。
- 用户钉住的成员不会被移走，不要想办法绕过。
- 整份可以一次撤销：`library organize-undo RECORD_ID`。

**合集内排序**：`--by ai` 会调用 AI 提供商，你自己做时，规则排不对就手动定顺序：

```bash
fushi_cli collection sort 12 --by title --dry-run
fushi_cli collection order 12 book:KEY1 book:KEY2
```

## 3. 认准视频作品

```bash
fushi_cli video works --json
fushi_cli video scrape 3 --wait --json
fushi_cli video confirm --json
```

`3` 是 `library sources` 里的来源 id。作品 id 从 `video works` 取，形如 `collection:12` 或 `book:<uid>`。

认错或没认出来时，搜候选，核对标题、年份、集数，再指定：

```bash
fushi_cli video candidates collection:12 --query "原文标题" --json
fushi_cli video identify collection:12 --provider anidb --id 12345
```

季集对错了，先看对应关系，再改单个文件：

```bash
fushi_cli video detail collection:12 --all --json
fushi_cli video pin BOOK_UID --season 1 --episode 3
fushi_cli video section BOOK_UID --extras
fushi_cli video regroup BOOK_UID1 BOOK_UID2 --to new --name "作品名"
```

要改磁盘上的文件名时，先预览，用户同意后再执行。做种中的文件改名会断种，不要加 `--allow-unverified-torrents`：

```bash
fushi_cli video organize collection:12 --plan --json
fushi_cli video organize collection:12
```

## 4. 补封面和资料

书和漫画（`--source` 换资料源，如 `mangabaka`、`openbd`）：

```bash
fushi_cli book search "书名" --json
fushi_cli book apply book:KEY CANDIDATE_ID --source bangumi
fushi_cli book art 12 --dry-run --json
```

音乐和游戏：

```bash
fushi_cli music scrape-all
fushi_cli music scrape-status --json
fushi_cli game scrape GAME_ID --json
fushi_cli game scrape-apply GAME_ID vndb:v17
```

用户自己有图时用 `library cover KEY "D:\covers\a.jpg"`。

## 5. 验收

- 重新读一次地图，确认散落的条目数变少、没有重复的合集。
- 报告改了多少、跳过多少、哪些拿不准留给用户。
- `library rm`、`library archive`、`library reset` 会删除记录、视频文件或进度，整理时不要用，除非用户点名。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `library import` / `source-add` / `sources` / `scan` | `library.item.import` / `library.source.add` / `library.source.list` / `library.scan` |
| `library map` / `apply-changes` | `library.map` / `library.changes.apply` |
| `library organize-history` / `organize-undo` | `library.organize.history` / `library.organize.undo` |
| `collection sort` / `order` | `library.collection.sort` / `library.collection.order` |
| `video works` / `scrape` / `confirm` | `video.work.list` / `video.scrape.start` / `video.scrape.confirm` |
| `video candidates` / `identify` / `detail` / `regroup` | `video.work.candidates` / `video.work.identify` / `video.work.get` / `video.work.regroup` |
| `video organize --plan` / `organize` | `video.files.organize.plan` / `video.files.organize` |
| `book search` / `apply` / `art` | `book.scrape.search` / `book.scrape.apply` / `book.art.scrape` |
| `music scrape-all` / `game scrape` / `scrape-apply` | `music.scrape.start` / `game.scrape.search` / `game.scrape.apply` |
