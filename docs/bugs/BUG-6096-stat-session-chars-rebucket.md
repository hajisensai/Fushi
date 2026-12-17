## BUG-6096 · 会话只改字数会按当前日界重算历史统计日
- **报告**：2026-12-12（反馈 hqirRtNie_，HBK-AUDIT-243）
- **真实性**：✅ 真 bug。修前 `packages/fushi_engine/lib/stats/study_sessions.dart:116-149,176-183` 在日期未改时仍重写段的日期和小时，并将游戏起止传给 `packages/fushi_core/lib/src/database/database_content_misc.part.dart:1067-1093` 重算游戏日键。换过日界或同步自异地的历史时长会挪到其他日期。
- **[x] ① 已修复** — 日期不动时只写已有段的字数和更新戳，保留写入时的日期、小时与起止时间。只有日期平移才更新游戏骨架，新增段按写入历法派生日键。
- **[x] ② 已加自动化测试** — `fushi/test/stats/study_session_edit_test.dart` 检查凌晨记录从零点改到四点日界、异地同步段的小时和日键、纯时长游戏补字数时的骨架日键。
