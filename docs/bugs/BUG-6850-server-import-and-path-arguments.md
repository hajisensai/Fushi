## BUG-6850 · 导入和路径类命令处理不好相对路径、逗号和坏文件
- **报告**：https://github.com/hajisensai/Fushi/issues/5752
- **真实性**：✅ 三个都是真 bug。
  - `import auto <目录>` 遇坏书停下：引擎 `DiscoveryImportExecutor._execute` 的 `MultiPlan` 循环里一本抛错就中断整包，后面的永远轮不到，重试也停在同一本；代下载的种子包走同一段代码，一样。命令行又把整包报成一条。
  - 有些坏包抛的是 `RangeError`（zip 中央目录缺一段，archive 按乱掉的偏移切缓冲）：它是 Error，逐本的 `on Exception` 接不住，`import auto` / `import epub` 以未处理异常退出。
  - `ctl libraries add ./Videos`：命令行原样发出相对路径，服务端 `AdminApi._addLibraryLocked` 按自己的工作目录建目录并登记。Docker 里另有一层：包装脚本 `docker/fushi_server.sh` 先 `cd /config`，用户所在的目录丢了，按当前目录补全也只会得到 `/config/…`。
  - `audiobook align --audio` 按逗号拆路径：`addMultiOption` 默认 `splitCommas: true`。`fushi_cli audiobook attach --audio` 同样。
- **[x] ① 已修复** — `MultiPlan` 逐本导入，全部跑完再抛第一个失败（任务照旧算失败，重试时已入库的按重复跳过），并逐本回报给 `import auto`：目录 / 压缩包里有多本时每本一条结果，部分成功退出码 11。`ctl libraries add` 连本机（地址取自配置）时按当前目录补全，给了 `--url` 时要求绝对路径；服务端拒绝相对路径（WebUI / AI 助手 / 手机端同一个入口），yaml 里已登记的相对库根照旧可用，撤销「移除库根」时按绝对路径加回。两个 `--audio` 都不再按逗号拆。坏包的 `RangeError` 在解码入口转成「文件损坏」：EPUB 一律 `EpubArchiveCorruptException`，漫画图包 / 整包解压经 `decodeZip` 抛 `FormatException`；原生库缺失等别的 Error 照旧上抛。包装脚本不再改当前目录，改为在参数最前面给 `--config /config/fushi_server.yaml`，用户自己的 `-c` / `--config` 在后面、以它为准（定输出语言时也取最后一个）。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/import_commands_test.dart`、`ctl_commands_test.dart`、`admin_library_kinds_test.dart`、`audiobook_commands_test.dart`、`docker_cli_wrapper_test.dart`（跑仓库里那份脚本）、`server_language_test.dart`，`packages/fushi_engine/test/epub/epub_archive_corrupt_test.dart`，`packages/fushi_cli/test/commands/reader_commands_test.dart`，`fushi/test/media/discovery/import/discovery_import_executor_test.dart`。
- **备注**：`--url http://127.0.0.1:…` 也按远端算：可能是端口转发或容器端口映射，命令行看不出两边是不是同一个文件系统。容器入口 `entrypoint.sh`（`docker compose run … <命令>`）仍先进 `/config`：`serve` 靠它解析 yaml 里的相对路径。
