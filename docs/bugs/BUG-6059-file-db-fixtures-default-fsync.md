## BUG-6059 · 仍有大批测试用默认 fsync 的文件库夹具，慢节点上超时
- **报告**：2026-12-12（post-merge 汇总，集成 PR #5136 合并后登记）
- **真实性**：✅ 真问题。#5136 集成期间 fushi_core/test/support/file_test_database.dart（PRAGMA synchronous = OFF）已建并被 app_model_dictionary_close_test、recommended_pack_database_test、stat_facts_service_test 采用；其余仍用裸 NativeDatabase(File…) / sqlite3.open(path)：本次粗扫 fushi/test 与 packages/*/test 约 117 个文件命中（大头是 fushi/test/database/migration_v*_test.dart，另有 anki_backup_word_reader_test、downgrade_protection_test、media_link_dangling_endpoint_test 等；原估约 15 个偏低）。新建文件库时整条迁移阶梯逐句 fsync，慢节点上本机几秒的用例会超 30 s。根本做法：夹具改走共享 fileTestNativeDatabase，加守卫「测试里不得直接 NativeDatabase(File…) 开文件库，除非测掉电持久性并登记」，存量按账本只减不增；生产开库路径的测试（backup_import_v182_chapter_states_test 等）不改，见 BUG-6054。
- **[ ] ① 未修复** — 根因修法见备注
- **[ ] ② 未加自动化测试** — 见备注
- **备注**：命中列表以实跑 grep 为准，改前重算。
