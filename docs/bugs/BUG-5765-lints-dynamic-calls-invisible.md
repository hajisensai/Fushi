## BUG-5765 · lints-dynamic-calls-invisible
- **报告**：2026-12-02（PR #4761 复审 nit）
- **真实性**：✅ 真缺口。fushi_lints 里按解析出的元素判的 ratchet 规则（如 `packages/fushi_lints/lib/src/rules/reader_position_single_writer.dart` 的 `_isDatabaseWrite` / `_isStoreCommit`，都要求 `node.element is ExecutableElement`）看不见 `dynamic` 接收者上的成员访问：它没有元素，运行期按名字查找。复审实测：库外 `final dynamic store = ReaderProgressStore(db); await store.commit(w);` 与 `final dynamic d = db; await d.upsertReaderPosition(null);` 都不进账（规则零报）。全仓 analysis_options 没有启用 `avoid_dynamic_calls`。
- **[ ] ① 未修复** — 按类的解：全仓启用 `avoid_dynamic_calls`（或在 fushi_lints 里加一条 ratchet 版本，存量违规登记、新增一律报），让「转成 dynamic 绕开按元素判的规则」写不出来。存量 dynamic 调用（JSON 解析等）数量未盘点，需要单独一轮。已做的局部收口：进度仓文件 `packages/fushi_audio/lib/src/audiobook/reader_progress_store.dart` 里一律不许 dynamic 成员访问（`progressUnmarkedWriter`，额度 0），堵住 `(this as dynamic)._commit(w)`。
- **[ ] ② 未加自动化测试** — 启用后加一条「新增 dynamic 调用即报」的规则用例。
- **备注**：PR #4761（BUG-5655 第 10 轮复审）。
