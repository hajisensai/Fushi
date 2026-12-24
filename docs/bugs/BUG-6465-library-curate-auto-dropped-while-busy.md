## BUG-6465 · 库管家自动整理撞上正在跑的一趟时被丢掉
- **报告**：2026-12-25（审查 PR #5796 时提出）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/library_curate/library_curate_auto.dart:204` 在编排器正忙（手动整理、单条重试或上一趟自动整理）时直接返回，去抖定时器只到点一次；期间入库的要等下一次触发。`library_agent_review.dart:254` 的 `review()` 同样。开着库管家自动时它接管 BUG-6459 那条路径，这部分用户等于没修到。行号按 b974bc9ddc8。
- **[x] ① 已修复** — 自动路径经 `CoalescedAsyncRunner`，自动那趟在跑时到点的补一趟；被手动整理挡住时等 `LibraryCurator.whenIdle()` 再跑，期间开关关掉或宿主换了就不跑。`review()` 同样补一次。补的一趟只看期间的新内容：库变化戳没变就不跑，上一趟没做完的单元、没走完的全库复查分段都留给下一次触发，一次触发只花一份额度。手动那趟是用户取消的则不接着跑，连同已登记待补的一起放弃，留给下一次触发；正常结束或失败照常补跑。
- **[x] ② 已加自动化测试** — `fushi/test/ops/ctl_library_curate_routes_test.dart`「自动路径撞上正在跑的一趟」6 条（等手动结束、补新内容、不接着花额度、用户取消、等待期间关开关 / 换宿主）、`fushi/test/media/library_curate/library_agent_review_test.dart`「复查正在跑时又触发」「用满一份额度期间又触发」。
- **备注**：无。
