## BUG-6331 · AI 自动整理书库：回复没动手就被截断，这一段仍算做完
- **报告**：2026-12-22（审查 #5482 时读码发现）
- **真实性**：✅ 读码确认，未实跑复现。`fushi/lib/src/media/library_curate/library_agent_review.dart` 的 `libraryAgentReviewCompleted` 只把 `llmError` / `cancelled` / `interrupted` 算失败；模型只写了计划、还没调用工具就撞到单次输出上限时，停止码是 `replyTruncated`（#5482 之前没有停止码），调用方照样 `advanceCursor`，这一段没整理就被跳过。带工具调用的截断在 #5481 之后走 `output_limit` → `llmError`，会退避重试，两条路径口径不一。
- **[ ] ① 未修复** — 方向：判据看这一段有没有真正做过事，不只看停止码；没做过事的截断应续写或缩小分段，不能原样重试（同样的提示会再撞一次上限）。
- **[ ] ② 未加自动化测试** —
- **备注**：既有行为，不是 #5482 引入。
