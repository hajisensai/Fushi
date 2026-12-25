## BUG-6866 · Windows 上插图表缓存的替换会被不经锁打开缓存文件的探测 / 扫描挡住
- **报告**：2026-12-25（用户：`fushi/test/epub/epub_image_index_cache_test.dart` 在 Windows 上 221 个文件并行时 4 次红 1 次）
- **真实性**：✅ 真 bug，产品侧缺陷，不是测试写法。
- **根因**：`packages/fushi_engine/lib/epub/epub_image_index_cache.dart` 的 `_writeCache` 用 `File.renameSync` 替换缓存。它在 Windows 上走 `MoveFileEx`，目标还有任何打开着的句柄就「拒绝访问」（errno 5），共享删除的句柄也算。BUG-3519 加的目录锁只管按协议来的读者，锁外打开缓存文件的管不到：
  - 本文件自己：`_readCache` 在取锁之前先 `file.existsSync()`，内核里会短暂打开文件，另一个 isolate 正在替换就被拒；
  - 存储页量占用的 `stat`、杀软与索引器扫刚落盘的文件。
  - 用户同时打开插图册、歌词模式、书架插图库时同样会撞上，后果是这次的插图表没落盘、日志里多一条 write 失败，下次整本重扫。
- **[x] ① 已修复** — 替换改走仓库已有的 `replaceFileAtomicallySync`（POSIX 语义改名，BUG-5651 / BUG-6407 的同一实现）；读缓存与删书不再在锁外先探测，在不在也在锁里判定；临时文件名改用公用的 `temporaryFileForAtomicWrite`，删掉手写的一份。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/epub/epub_image_index_cache_windows_test.dart`：句柄开着时替换（确定性复现）、别的 isolate 不停探测时连续替换 200 次。修前两条在两台 Windows 机器上都红。
- **备注**：没有共享删除地打开缓存文件的外部程序仍会让替换失败，照常作为 write 失败上报。
