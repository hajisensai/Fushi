## BUG-6429 · 开着服务器查词时，导入词典停在 0%，词典排序 / 开关也一直不返回
- **报告**：2026-12-24（所有者：批量替换本机词典时，导入一直停在 0%）
- **真实性**：✅ 真 bug。配对了一台开着「用它查词典」的服务器时，启动后目录刷新成功一次，本机所有词典元数据写入（导入落库、排序、开关、删除）从此不再返回；查词不受影响。关掉那台服务器的查词开关再重启即恢复，重新打开又复现。
  - **根因**：`RemoteDictionaryCatalogService.reconcileHost`（`fushi/lib/src/sync/remote_dictionary_catalog_service.dart:426`）在自己的事务之后直接 `catalogRevision.value++`，但调用方 `SyncRepository.updateHostKeyedState` 外面还开着一层事务。监听回调里的 `DictionaryRepository.reloadRemoteDictionaries` 继承了这个事务的 Zone，经 `_enqueueMetadata`（`fushi/lib/src/models/dictionary_repository.dart:983`）排进唯一的元数据写队列；轮到它执行时外层事务已经结束，查询发进已结束的事务（后台连接上永不返回，内存库上直接失败），后面的写全部排在它后面。
- **[x] ① 已修复** — `FushiDatabase` 新增 `afterCommit`（挂在既有的事务帧上：内层并给外层，最外层提交、表更新送达之后，在事务外的 Zone 里执行；回滚丢弃）与 `runOutsideTransaction`。目录广播和配对列表广播改经 `afterCommit`；词典元数据写队列一律在事务外执行，在还开着的事务里排写当场以 `DatabaseTransactionOpenException` 失败，不再可能把队列堵死。
- **[x] ② 已加自动化测试** — `packages/fushi_core/test/transaction_after_commit_test.dart`（提交 / 嵌套 / 回滚 / 事务结束后的残留 Zone）、`fushi/test/sync/remote_dictionary_catalog_service_test.dart`（真目录服务 + 真词典仓库，修复前红）、`fushi/test/models/dictionary_repository_test.dart`（队列与事务隔离）、守卫 `fushi/test/database/broadcast_after_commit_guard_test.dart`（事务体里不许直接发广播）。
- **备注**：同类盘点：`fushi/lib` 与 `packages/*/lib` 的事务体里直接发进程内广播的只有这一处。
