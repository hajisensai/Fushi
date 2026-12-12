## BUG-5697 · 同步种类描述表没有标注进度类种类的寄存器形态
- **报告**：2026-12-01（架构重构 B3 register-sync-kernel 复审 nit，PR #4739）
- **真实性**：✅ 真缺口（结构性，不是运行时错误）。`packages/fushi_engine/lib/sync/kinds/sync_kind.dart` 的 `SyncKind`（:298 起）
  只描述通道绑定（`liveHost` / `fileStore`）、依赖与是否进 sweep，没有「这一种类的数据形态」这一列。进度类种类
  （书阅读位置、视频 / 有声书播放位置、章级漫画进度、云文件箱进度）已经共用一份寄存器内核
  （`packages/fushi_engine/lib/sync/register/register_sync_kernel.dart` 的 `RegisterSyncKernel` / `RegisterBaselineStore`、
  `register_semantics.dart` 的 `RegisterSemantics` / `RegisterOrder`），但描述表里看不出哪些种类走寄存器、哪些走清单
  （并行的 arch/manifest-kind）。新加一个进度类种类时没有「描述表标了寄存器形态却没接内核就红」的对齐守卫。
- **[ ] ① 未修复** — 等 B1（arch/sync-kind-registry）与 B2（arch/manifest-kind）合入 develop 后，由集成方在 `SyncKind` 上加
  数据形态一列（寄存器 / 清单 / …），进度类种类标寄存器并指向各自的 `RegisterSemantics`；B3 为避开 B2 同改 `sync_kind.dart`
  没有动这个文件。
- **[ ] ② 未加自动化测试** — 随①加守卫：描述表标为寄存器形态的种类必须有对应的 `RegisterSemantics` 且经 `RegisterSyncKernel`
  （带前置条件远端）或 `RegisterBaselineStore`（云文件箱）落基线。
- **备注**：与 B2 清单内核的「种类形态」列同一处，集成时一起加。
