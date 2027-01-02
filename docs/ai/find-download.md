# 找资源、下载、追更

先读[总入口](README.md)的规则。

## 必须遵守

1. **先问清三件事再搜**：作品的准确名字、要哪几集或哪几卷、下到哪个库。
2. **只下载用户指明的内容**，不要顺手多下。
3. **入库种类不能漏。** `dl add` 的 `--kind` 决定下完按什么入库。
4. **一直没速度就换一个资源**，不要反复重试。
5. **扩展仓库地址由用户给。** 扩展会执行第三方代码，不要自己找仓库来装。

## 停下来问用户

| 什么时候 | 问什么 | 得到同意后 |
|---|---|---|
| 有几个资源都合适 | 列出字幕组、分辨率、体积 | `get` |
| 要装扩展 | 扩展的名字和来源 | `ext install` |
| 签名者未受信任 | 签名者是谁 | `--trust-signer` |
| 删任务时连文件一起删 | 要不要删文件 | `dl rm --delete-files` |

## 选做法

| 用户想要 | 走哪条 |
|---|---|
| 动画、电影、剧集的种子 | [视频](#视频) |
| 电子书、有声书、漫画、游戏 | [书籍漫画游戏](#书籍漫画游戏) |
| 从已装的在线源看或下 | [在线源](#在线源) |
| 手里已经有磁力链接、种子文件或网址 | [已有链接](#已有链接) |
| 以后出新集自动下 | [追更](#追更) |

## 视频

```bash
fushi_cli anime search "作品名" --json
fushi_cli anime torrents WORK_ID --pack batch --json
fushi_cli anime get TORRENT_ID --subtitles bestEffort --json
```

- 动画以外的电影、剧集用 `video discover`、`video resources`、`video get`，用法相同。
- 只要某一集就用 `--episode 5`；整季用 `--pack batch`，单集用 `--pack single`。
- 选种看四点：标题与季数对得上、包含要的集、有人做种、体积合理。有几个都合适时，把字幕组、分辨率、体积列给用户选。
- 搜不到就用 `--query` 换原文标题或罗马字。

## 书籍漫画游戏

```bash
fushi_cli discover sources --json
fushi_cli discover search "书名" --domain book --json
fushi_cli discover get RESULT_ID --json
```

`--domain` 可选 `book`、`audiobook`、`manga`、`game`。下完会自动入库。服务器上的 EPUB / PDF 默认进书架；结果里 `canImportAsManga` 为 true 且用户说它是漫画时，`discover get` 加 `--as-manga`。

结果里 `canStream` 为 true 的有声书可以不下载直接听：`fushi_cli discover stream RESULT_ID --json` 把它放上书架并返回 `key`，再用 `fushi_cli library open KEY` 打开。

## 在线源

```bash
fushi_cli source ls --kind manga --json
fushi_cli source search SOURCE_ID "作品名" --kind manga --json
fushi_cli source get SOURCE_ID URL --kind manga --json
fushi_cli source add SOURCE_ID URL --kind manga
fushi_cli source dl SOURCE_ID URL --kind manga --chapters 1-10
```

- `--kind` 可选 `manga`、`anime`、`novel`。`add` 只加入书架，`dl` 才下载到本机。
- 章节序号以 `source get` 列出的为准，不一定等于第几话。
- 一个源都没有时，要先装扩展。扩展会执行第三方代码，仓库地址由用户给，安装前说清名字和来源并等用户同意：

  ```bash
  fushi_cli ext ls --kind manga --available --json
  fushi_cli ext install EXTENSION_ID --kind manga
  ```

- 提示签名者未受信任时，把签名者告诉用户，用户同意后才加 `--trust-signer`。

## 已有链接

```bash
fushi_cli dl targets --json
fushi_cli dl add "magnet:?xt=urn:btih:HASH" --kind tv --subtitles bestEffort --json
fushi_cli dl add "D:\torrents\show.torrent" --kind movie --files 0,2 --json
```

`--kind` 决定下完按什么入库，不要漏：视频用 `movie` 或 `tv`，其他用 `novel`、`audiobook`、`game`、`manga`。

## 追更

```bash
fushi_cli sub ls --json
fushi_cli sub add --title "作品名" --query "搜索词" --kind tv --provider PROVIDER --season 1 --start-after 5
fushi_cli sub check SUBSCRIPTION_ID
fushi_cli sub items SUBSCRIPTION_ID --json
```

- `PROVIDER` 取自 `sub ls` 返回的 `providerOptions`。
- 已经有前几集时用 `--start-after`，否则会从头下。
- 建好后马上 `sub check`，再看 `sub items`，确认匹配到的是对的作品和版本。

## 验收

看进度：

```bash
fushi_cli dl get JOB_ID --json
fushi_cli dl detail JOB_ID --json
fushi_cli dl retry JOB_ID
```

- 一直没有速度，多半是没人做种，换一个资源。
- 下完后用 `library ls --search` 确认已经入库，集数齐全。名字或季集认错时，接着做 [library.md](library.md)。
- 视频没有字幕时，接着做 [subtitles.md](subtitles.md)。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `anime` / `video discover` / `resources` / `get` | `video.discovery.search` / `video.discovery.resources` / `video.discovery.acquire` |
| `discover sources` / `search` / `get` / `stream` | `online.discovery.sources` / `online.discovery.search` / `online.discovery.acquire` / `online.discovery.stream` |
| `source ls` / `search` / `get` / `add` / `dl` | `online.source.list` / `online.source.search` / `online.source.get` / `online.source.add` / `online.source.download` |
| `ext ls` / `install` | `online.extension.list` / `online.extension.install` |
| `dl targets` / `add` / `get` / `detail` / `retry` | `downloads.job.targets` / `downloads.job.add` / `downloads.job.get` / `downloads.job.detail` / `downloads.job.retry` |
| `sub ls` / `add` / `check` / `items` | `downloads.subscription.list` / `downloads.subscription.create` / `downloads.subscription.check` / `downloads.subscription.items` |
