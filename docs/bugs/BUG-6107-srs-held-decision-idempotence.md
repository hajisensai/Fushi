## BUG-6107 · 冲突中心已处理的删除再次裁决报错并中断余项
- **报告**：2026-12-12（反馈 a1jCnYNNpB）
- **真实性**：✅ 真 bug。fushi/lib/src/pages/implementations/srs/srs_conflicts_page.dart:445 按显示时的 ID 裁决，packages/fushi_engine/lib/srs/srs_db_store.dart:2613 未在写锁内重验，另一端先裁决后，native/fushi_fsrs/src/store/gen4/cmd/writes.rs:1423 找不到目标而抛错，批量处理中途退出。
- **[x] ① 已修复** — 取写锁后查当前删除冲突并原地裁决。不存在的有效 ID 跳过，控制通道明确返回 alreadyResolved。真实写失败仍抛出。
- **[x] ② 已加自动化测试** — fushi/test/srs/srs_conflicts_held_delete_test.dart 与 fushi/test/ops/ctl_srs_routes_test.dart 覆盖过期页面、重复删除和反向重试。
