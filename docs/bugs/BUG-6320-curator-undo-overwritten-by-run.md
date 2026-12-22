## BUG-6320 · 库管家跑的过程中撤销上一趟，撤销记录被整份状态覆盖
- **报告**：2026-12-22（#5376 审查报告第 6250 条；修复思路取自 #5421）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/library_curate/library_curator.dart` 开跑时把整份状态读进内存，每阶段与收尾整份写回；`undoRun` 自己另读一份、改完写回，只挡撤销当前这一趟。跑的过程中撤销上一趟，`undoneAt` 与 `suppressed` 随即被下一次阶段保存盖掉，同一趟后面的阶段还会把刚撤掉的作品重新认领。`resumeAuto` 在开跑读状态的那一刻有同样的窗口。
- **[x] ① 已修复** — 状态的「读 → 改 → 写」收进唯一入口 `_withState` 排队执行；有一趟在跑时改的就是它手上那份。同类的 AI 管库自动复查（`fushi/lib/src/media/library_curate/library_agent_review.dart`）也改成在落盘现值上推进，会话期间重新打开开关清掉的连败不再被写回。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/library_curate/library_curator_test.dart`、`fushi/test/media/library_curate/library_agent_review_test.dart`。
- **备注**：撤销逐条执行完才写抑制键，两者之间正在跑的那一趟仍可能重新认领，窗口没有消除。
