## BUG-6331 · AI 自动整理书库：回复没动手就被截断，这一段仍算做完
- **报告**：2026-12-22（审查 #5482 时读码发现）
- **真实性**：✅ 读码确认，未实跑复现。`fushi/lib/src/media/library_curate/library_agent_review.dart` 的 `libraryAgentReviewCompleted` 只把 `llmError` / `cancelled` / `interrupted` 算失败；模型只写了计划、还没调用工具就撞到单次输出上限时，停止码是 `replyTruncated`（#5482 之前没有停止码），调用方照样 `advanceCursor`，这一段没整理就被跳过。带工具调用的截断在 #5481 之后走 `output_limit` → `llmError`，会退避重试，两条路径口径不一。
- **[x] ① 已修复** — `library_agent_review.dart` 的 `libraryAgentReviewCutShort` 按「做过没有」判：断在工具调用里（`output_limit`）、或断在正文里且一次改库操作都没执行，都算没做完。没做完的在同一场会话里发一句「直接调用工具」续写，最多 3 次；仍没做成就不推进游标、按失败退避。改过库之后断在汇报里的仍算做完。
- **[x] ② 自动化测试** — `fushi/test/media/library_curate/library_agent_review_test.dart` 的「回复被输出上限截断（BUG-6331）」组与「没动手就被截断的一段不推进游标」。
- **备注**：既有行为，不是 #5482 引入。
