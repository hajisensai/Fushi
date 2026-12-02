## BUG-5768 · fushi-database-not-final
- **报告**：2026-12-02（PR #4761 复审 nit：进度仓「库外拿不到落库函数」只在静态层成立）
- **真实性**：✅ 真缺口（本号收口三层；`final class` 余项拆到 BUG-5778）。`FushiDatabase`（`packages/fushi_core/lib/src/database/database.dart` 的类声明）原来既不是 `base` 也不是 `final`，`transaction`（`database_prefs_media.part.dart` 的覆写）可被库外子类再覆写：`reader_position_single_writer` 规则按静态 callee 信任 `FushiDatabase.transaction`，运行期却分派到子类覆写，进度仓交出去的落库 action（`reader_progress_store.dart` 的 `_commit` / `commitAll`）可被截留、事后在事务外重放。
- **[x] ① 已修复（运行期截获与重放）** — 三层：`FushiDatabase` 改 `base class`（库外 `implements` 编译不过；唯一一处 `implements` 的测试替身 `route_gate_replies_test.dart` 改成真库 + 一切 SQL 不可达的执行器）；`transaction` 标 `@nonVirtual`（库外覆写是分析错误）；进度仓交给事务的 action 带一次性票据 `_TransactionTicket`（只能跑一次、事务调用返回后作废，重放抛 `ReaderProgressActionReplayed`）。
- **余项（已拆出）**：`FushiDatabase` 改 `final class`（堵死库外继承、压掉 `@nonVirtual` 后在事务外只跑一次 action、覆写 drift 基础成员）另立 BUG-5778 跟踪，本号只记已完成的三层修复。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/reader_progress_store_test.dart` 的 `transaction action is single-use` 组：库外子类截留 `commit` / `commitAll` 的 action 后重放，断言抛 `ReaderProgressActionReplayed` 且库里位置不变（去掉 `ticket.spend()` 即红）。
- **备注**：PR #4761 复审；分支 fix/wave4-nits3。
