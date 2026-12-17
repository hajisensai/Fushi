## BUG-6243 · 漫画自动刷新与保留下载移出书架并发写坏侧车
- **报告**：2026-12-16（#5303 affected-tests 153167483552）
- **真实性**：✅ 真 bug。online_manga_library_service.dart:343 后台刷新与 reader_fushi_source.dart:1165 保留下载移出均写书架侧车。online_manga_shelf_sidecar.dart:132 共用固定临时名并先删旧文件，竞争时 rename 失败、移出被拒，或旧快照覆盖新描述符。Windows 本机另复现取消用例结束时侧车临时文件仍占用。
- **[x] ① 已修复** — 事务内重读书架行并原子替换，保留下载时把最终侧车、统计删除和删行放进同一事务。刷新晚于删行就不再写入。漫画占位文件同样走共用原子写。
- **[x] ② 已加自动化测试** — manga_series_page_remove_from_shelf_test.dart 用屏障在最终落盘和删行之间排入刷新，验证侧车和重新上架。控件测试逐帧等命中，取消后等待刷新完成才释放目录。

- **合流复核**：普通 WAL 事务先读后写，另一连接仍能在侧车写出后、删行前取得写锁。所有侧车写入与条件撤销改用核心的 writeLockedTransaction，先拿写锁再读。真实双连接回归验证：移出中第二连接 BEGIN IMMEDIATE 返回 SQLITE_BUSY，提交后立即可取得锁。
