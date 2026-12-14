## BUG-5834 · srs-empty-legacy-main-tables-block-open
- **报告**：2026-12-04（用户：应用内反馈 6Hgyqg-wwm，Windows 3.4.2-debug.33340）——从没用过复习，「从 Anki 迁移」报 `SrsLegacyMainDatabasePending`，「导入 .apkg」点了没反应。
- **真实性**：✅ 真 bug。① 主库迁移阶梯在 `from < 117` 时给每个老库建出空的协议 1 `srs_*` 表（`packages/fushi_core/lib/src/database/database.dart:2962`）；新代守卫只看 `srs_entities` 表在不在（`packages/fushi_engine/lib/srs/srs_storage.dart` `srsLegacyMainDatabasePending`），而能删掉这些表的旧版一次性搬迁已随 86078b46d4 删除——v117 前装、搬迁入口删除前没开过复习的用户被永远挡在复习外面。日志里 11-28 首次开复习起 readStore / AnkiMigration.openStore / DeckList.import 全部抛这个错。② 按钮回调统一走 `srsRunLogged`（`fushi/lib/src/srs/srs_providers.dart`），失败只记错误日志、不提示用户，所以导入「点了没反应」；全仓 208 处调用同类。
- **[x] ① 已修复** — 守卫改成只在旧表里有用户数据（`note` / `card` 实体或任一复习记录）时才拦；没有用户数据（空表 / 只有引擎派生的 profile、牌组、笔记类型行）就一个事务删掉 9 张旧表、新代照常建库。`srsRunLogged` 失败时除记日志外经 `FushiToast` 提示（换代状态说状态本身，其余「没成功」+ 原因首行），一次覆盖全部调用点。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/srs/srs_legacy_main_database_test.dart`（空表照常打开且旧表已删、只有内置行照常打开、有笔记 / 只有复习记录仍拒绝）；`fushi/test/srs/srs_run_logged_feedback_test.dart`（失败必提示、换代状态文案、成功不提示）。
- **备注**：旧表里**真有**用户卡片的库仍会被拒，且当前版本没有任何搬迁入口，「先用旧版本打开一次」的提示对普通用户不可行——是否恢复协议 1 → 新代导入通道另上拍板台。
