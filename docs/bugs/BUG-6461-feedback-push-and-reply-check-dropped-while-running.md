## BUG-6461 · 反馈推送登记与回复检查正在跑时，新的变化被漏掉
- **报告**：2026-12-24（盘点 BUG-6454 同类写法时发现）
- **真实性**：✅ 真 bug。①`fushi/lib/src/feedback/feedback_push.dart:203` 的 `sync()` 复用在途那次：它读完工单列表后提交的反馈不登记，读完开关后关掉通知也不注销，要等下次启动 / 回前台。②`fushi/lib/src/feedback/feedback_reply_notifier.dart:80` 的 `check(force: true)`（前台收到推送）在跑时直接返回，在跑的那次可能早于新回复，红点要等下一次检查。修前行号按 bda9dbd572d。
- **[x] ① 已修复** — ①经 `CoalescedAsyncRunner` 按最新状态补一次。②在跑时的 force 请求记一笔，由在跑的调用方查完再查一次；普通检查照旧并入，新回复只由一个调用方提示。反馈中心的手动刷新在途时，force 检查用 `FeedbackService.refresh(fresh: true)`，等它完再另起一次晚于推送的刷新，不并入可能更早的答复。
- **[x] ② 已加自动化测试** — `fushi/test/feedback/feedback_push_test.dart`「对齐还在跑时提交了新反馈 / 关了开关」、`fushi/test/feedback/feedback_reply_notifier_test.dart`「检查进行中收到远程推送（force）」「反馈中心的刷新进行中收到远程推送（force）」。
- **备注**：无。
