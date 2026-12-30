# 备份、恢复、换设备

恢复会改动整个资料库，并让 Fushi 重启。先备份，再动手。

## A. 备份

```bash
fushi_cli storage usage --json
fushi_cli backup create --output "E:\backup" --json
fushi_cli backup info "E:\backup\FILE.zip" --json
```

- 默认**不包含**视频文件和本地音频库。要全部带上用 `--all`，先按 `storage usage` 告诉用户大概多大。
- 只备份几本书：`--book KEY`，可以写多次。
- 做完用 `backup info` 看一遍，确认要的分类都在里面。
- 自动备份的状态：`backup auto`；立即做一份：`backup auto-run`。

## B. 恢复

先问用户要哪一种：

| 方式 | 结果 |
|---|---|
| `--merge` | 保留本机的，只补上缺的 |
| `--replace` | 用备份换掉本机的资料库 |

拿不准就选 `--merge`。用 `--replace` 之前，先给当前数据做一份备份。用户明确同意后才加 `--yes`：

```bash
fushi_cli backup restore "E:\backup\FILE.zip" --merge --yes
```

误操作或更新后出了问题，先看还原点。`--fill` 只补回缺的：

```bash
fushi_cli backup points --json
fushi_cli backup point-restore POINT_ID --fill --yes
```

## C. 换设备

1. 旧设备：`backup create --all`，把文件复制过去。
2. 新设备：装好 Fushi，`backup info` 确认能读，再 `backup restore`。
3. 视频和音乐文件夹在新设备上位置变了，要重新用 `library source-add` 添加。
4. 登录信息和 API key 让用户自己重新填。

只搬一本有声书或一卷有声漫画，不用整库备份，见 [audiobook.md](audiobook.md) 和 [manga-audio.md](manga-audio.md) 的导出导入。

## D. 多设备同步

```bash
fushi_cli sync ls --json
fushi_cli sync run --wait --json
fushi_cli sync compare --json
```

- 云盘账号、互联配对的首次设置请用户在 app 里完成。
- 有冲突时先用 `sync compare` 列出两边的差异，让用户决定保留哪边，再逐本应用：

  ```bash
  fushi_cli sync compare-apply --keep skip --item BOOK_ID=local --yes
  ```

- 不要用 `--conflicts keep-local` 或 `keep-remote` 整批裁决，除非用户明确这样要求。

## 验收

Fushi 重启后，用 `library ls` 对照条目数量，打开一本书和一个视频，确认进度还在。

## MCP 对照

| 命令 | 操作 id |
|---|---|
| `backup create` / `info` / `restore` | `backup.create` / `backup.info` / `backup.restore` |
| `backup points` / `point-restore` | `backup.restore-point.list` / `backup.restore-point.restore` |
| `backup auto` / `auto-run` | `backup.auto.status` / `backup.auto.run` |
| `sync ls` / `run` | `sync.status` / `sync.run` |
| `storage usage` | `storage.usage` |
