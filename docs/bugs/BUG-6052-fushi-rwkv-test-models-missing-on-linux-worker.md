## BUG-6052 · fushi-rwkv-test-models-missing-on-linux-worker
- **报告**：2026-12-11（集成批次 2 合并任务，PR #5136 的 local_gate packages 项）
- **真实性**：✅ 真 bug（测试分派层）。`packages/fushi_rwkv/test/fushi_rwkv_test.dart` 是真库 + 真权重的硬依赖测试（文件头：权重没下载判红、不 skip，`fushi_rwkv_test.dart:25` `fail('$name missing: run native/fushi_rwkv/fetch_model.sh …')`），但它没有声明任何分派能力，dist_test 把它派到没下载权重的 self-linux 上，7 个用例（large / small model streaming snapshots、worker replays、close 时 worker 已死、undo journal …）在 head 与 merge base 上同样红（`sm113_weights.int8.bin missing` / `RWKV_trained_on_5000_10000.bin missing`）。根因：套件对「本机有 RWKV 权重」这一前提没有登记成节点能力（`fushi/tool/test_flow/dist_plan.dart:42` `kDistConfiguredCapabilities` 只有 golden / realdata / itest），调度器无从避开缺权重的节点。
- **[ ] ① 未修复** — 修法（合并优先：本集成 PR 只登记）：二选一，取前者——① 给套件声明能力（新增 `rwkv-weights` 能力或复用 `realdata` 标签，节点在 `workers.local.json` 里按是否跑过 `fetch_model` 声明），dist 只派给有权重的节点；② worker prepare 阶段按 `native/fushi_rwkv/fetch_model.sh` 补齐权重。不改成缺权重 skip（文件头明确要求硬依赖）。
- **[ ] ② 未加自动化测试** — 计划：`fushi/test/tools/dist_plan_test.dart` 加用例：带该能力标记的套件不派给未声明能力的节点。
- **备注**：local_gate 把这 7 条按「pre-existing」处理，需要本文件点名才不挡门。
