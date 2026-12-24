## BUG-6458 · 牌组设置里一个类型不对的值让整个复习库打不开
- **报告**：2026-12-24（代码审查，https://github.com/hajisensai/Fushi/issues/5736）
- **真实性**：✅ 真 bug（测试复现）。`.apkg` 里 `fushi-ext` 的牌组设置原样写进操作日志；内核 `deck_view`（`native/fushi_fsrs/src/registers.rs`）取数字 / 字符串时遇到类型不符就报错，而牌组树是一次拼完的，于是牌组列表、出卡、写命令、删牌组全部失败。日志会同步到别的设备，删牌组也走同一处，救不回来。
- **[x] ① 已修复** — 内核：`deck_view` 里类型不符的值一律按没写过（与 `limitUnit`、参数组同口径），函数不再返回错误，单个牌组的设置拖垮整棵树这件事写不出来；已经中招的库升级后直接能打开。导入：`fushi-ext` 的每个牌组设置键登记收什么类型（与导出键是同一张表），不对的丢掉、保留 Anki 预设的值，并在导入报告里按牌组写明。
- **[x] ② 已加自动化测试** — `registers.rs` 的 `deck_settings_of_the_wrong_type_read_as_never_written`、`packages/fushi_engine/test/srs/apkg/srs_apkg_import_test.dart`（导入、库里已有坏值两条）、`fushi/test/srs/srs_import_entry_test.dart`。
- **备注**：类型正确的输入视图逐字节不变（冻结向量 `packages/fushi_srs/test/registers/register_vectors_test.dart`：旧实现能算出结果的全部照过；旧实现抛类型错误的 7 条牌组向量改按新语义判）。更新版本写的不认识的取值（类型对）照旧保留。
