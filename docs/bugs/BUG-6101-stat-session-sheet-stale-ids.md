## BUG-6101 · 全部会话弹层连续编辑会重复新增游戏字数段
- **报告**：2026-12-12（反馈 Ff9DkueKwp，HBK-AUDIT-244）
- **真实性**：✅ 真 bug。修前 `fushi/lib/src/pages/implementations/stat_session_list.dart:385-397,463-490` 弹层只替换显示副本，批量删除还持有初始列表。`packages/fushi_engine/lib/stats/study_sessions.dart:156-174,243-261` 首次给纯时长游戏会话补字数时插入新段，副本仍持有空段集，第二次编辑再次插入，删除也遗漏新段。
- **[x] ① 已修复** — 区块和弹层共用页面重聚合后的会话来源，按媒体筛选也随之重算。弹层写入期间阻止重复操作，写完同步刷新表头、清空目标与行列表，保留按需构建。
- **[x] ② 已加自动化测试** — `fushi/test/pages/stat_session_list_test.dart` 用九条会话验证同一弹层连续编辑与删除采用新段标识及计数。`fushi/test/stats/study_session_edit_test.dart` 用内存库验证 100 改 200 不累加、首次或再次编辑后删除无残留。
