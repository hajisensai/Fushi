## BUG-5829 · server-book-prune-test-keeper
- **报告**：2026-12-03（集成分支 `integration/batch3` 定向测试发现，第 3 批 D2-core 遗留修复流顺带跑出）
- **真实性**：✅ 真红，在 `integration/batch3@12d3769121` 原样复现（与 D2-core 遗留修复无关：换回 base 的 `database.dart` / `root_registry.dart` / 用例 / 绑定 helper 后同样红）。`packages/fushi_server/test/library_scanner_book_prune_test.dart:148`「删掉源 EPUB 后重扫：回收该书与正文副本」断言正文副本目录已删，实际还在。根因：D3（`41693528ed`）把正文副本的回收从对账（`packages/fushi_engine/lib/media/source_library/book_library_prune.dart:354` `reclaimBookAssets`）移交给唯一回收器 `ManagedFileKeeper`（受管文件账本：删行触发器释放引用、回收器删文件）。这条服务端用例仍按旧语义断言，而且既没按生产装配登记服务端受管根（`registerRoots(serverStorageRoots)`，于是 `extract_dir` 落成 `fushi-ext:`、不在任何受管区里），也没跑回收器，所以副本永远不会被删。
- **[ ] ① 未修复** — 根本修法：用例按服务端生产装配登记受管根，删行后跑一次 `ManagedFileKeeper` 回收（或改断言为「账本已释放该副本的引用」），与 D3 的唯一回收器语义对齐；同时盘点服务端 / app 其它仍断言「对账直接删正文副本 / 封面」的用例（按类解决）。
- **[ ] ② 未加自动化测试** — 修复即改这条用例本身。
- **备注**：由 D3 流（arch/b3-d3-managed-files）或收口任务接手。
