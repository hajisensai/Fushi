# 整理媒体库

先读[总入口](README.md)的规则。

## 必须遵守

1. **先预演，再提交。** 有 `--dry-run`、`--plan`、`--estimate` 的都先跑一遍，把结果给用户看。
2. **用户钉住的成员不移走**，不要想办法绕过。
3. **不删东西。** `library rm`、`library archive`、`library reset` 会删除记录、视频文件或进度，用户点名才用。
4. **认作品要核对标题、年份、集数**，三项对得上才指定。
5. **不要加 `--allow-unverified-torrents`。** 做种中的文件改名会断种。

## 停下来问用户

| 什么时候 | 问什么 | 得到同意后 |
|---|---|---|
| 退出码 12 | [用 API 还是自己做](ai-route.md) | 带上 `--ai-route` |
| 第一次用 API 整理 | 同不同意把标题、作者、年份和视频文件夹名发给提供商 | `--yes` |
| 提交变更集 | 预演结果对不对 | `library apply-changes` |
| 改磁盘上的文件名 | `--plan` 的预览对不对 | `video organize` |
| 认不出是哪部作品 | 列出候选 | `video identify` |

## 选做法

| 用户想要 | 走哪条 |
|---|---|
| 把文件或文件夹加进来 | [导入](#导入) |
| 同一部作品归到一起 | [归合集](#归合集) |
| 视频认错了作品或季集 | [认准视频作品](#认准视频作品) |
| 缺封面、作者、简介 | [补封面和资料](#补封面和资料) |
| 把动画、小说、漫画、游戏连起来 | [找相关作品](#找相关作品) |

## 导入

```bash
fushi_cli library import "D:\books" --kind book --json
fushi_cli library source-add "D:\video" --kind video
fushi_cli library sources --json
fushi_cli library scan
```

长期存放视频或书的文件夹用 `source-add`，以后新文件能扫描进来。同名条目默认跳过，要留副本才加 `--duplicate suffix`。

## 归合集

可以让 Fushi 来归，规则判断不了的才用 AI。`library organize` 只归合集；`library curate` 是库管家，还会认作品、找相关作品。两个都会直接改库，可以整趟撤销；`--estimate` 只估算要处理多少条、大约发多少次请求：

```bash
fushi_cli library organize --domain video --json
fushi_cli library curate --estimate --json
fushi_cli library curate --no-wait --json
fushi_cli library curate-status --json
```

用户选了 API 时，第一次还要单独同意把标题、作者、年份和视频文件夹名发给提供商，同意后再加 `--yes`。

用户选了外部 AI 自己做时，规则能归的照样归好，剩下的在 `aiPending` 里（库管家的从 `curate-status` 取），逐项判断后写回。

也可以不用上面的命令，整库都由你来归：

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

**合集内排序**：先用规则排。规则排不对再用 `--by ai`，它主要靠 AI，会先问怎么做；用户选外部 AI 自己做，就由你定好顺序用 `collection order` 写回：

```bash
fushi_cli collection sort 12 --by title --dry-run
fushi_cli collection order 12 book:KEY1 book:KEY2
```

## 认准视频作品

```bash
fushi_cli video works --json
fushi_cli video scrape 3 --wait --json
fushi_cli video confirm --json
```

规则分不清是哪部作品时，`video scrape` 会顺带用 AI。用户选了外部 AI 自己做时，分不清的留在 `aiPending` 里，用下面的 `candidates`、`identify` 逐个认。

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

## 补封面和资料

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

## 找相关作品

把同一部作品的动画、小说、漫画、游戏、音乐连起来。规则定不下来的才用 AI；用户选了外部 AI 自己做时，由你判断结果里 `aiPending` 的每一对，再写回：

```bash
fushi_cli links infer book:KEY --json
fushi_cli links ls book:KEY --state suggested --json
fushi_cli links find video_collection "作品名" --json
fushi_cli links add book:KEY video_collection:ID --relation same_work
fushi_cli links accept book:KEY video_collection:ID
fushi_cli links reject book:KEY video_collection:ID
```

另一个条目写成 `种类:键`，从 `links ls` 或 `links find` 取；`find` 的第一个词是种类，小说和漫画都是 `book`。`accept` 接受 Fushi 的建议，`reject` 标成不相关。

## 验收

- 重新读一次地图，确认散落的条目数变少、没有重复的合集。
- 报告改了多少、跳过多少、哪些拿不准留给用户。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `library import` / `source-add` / `sources` / `scan` | `library.item.import` / `library.source.add` / `library.source.list` / `library.scan` |
| `library map` / `apply-changes` | `library.map` / `library.changes.apply` |
| `library organize` / `curate` / `curate-status` | `library.organize.run` / `library.curate.run` / `library.curate.status` |
| `library organize-history` / `organize-undo` | `library.organize.history` / `library.organize.undo` |
| `collection sort` / `order` | `library.collection.sort` / `library.collection.order` |
| `video works` / `scrape` / `confirm` | `video.work.list` / `video.scrape.start` / `video.scrape.confirm` |
| `links infer` / `find` / `ls` / `add` / `accept` / `reject` | `links.infer` / `links.candidates` / `links.list` / `links.add` / `links.accept` / `links.reject` |
| `video candidates` / `identify` / `detail` / `regroup` | `video.work.candidates` / `video.work.identify` / `video.work.get` / `video.work.regroup` |
| `video organize --plan` / `organize` | `video.files.organize.plan` / `video.files.organize` |
| `book search` / `apply` / `art` | `book.scrape.search` / `book.scrape.apply` / `book.art.scrape` |
| `music scrape-all` / `game scrape` / `scrape-apply` | `music.scrape.start` / `game.scrape.search` / `game.scrape.apply` |
