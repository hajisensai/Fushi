## BUG-4778 · 文本导入某一批落库抛异常时这一批刚建的牌组留成空牌组
- **报告**：2026-11-17（PR #3653 审查：BUG-4780 修复后剩下的窄窗口，原只写在 BUG-4780 备注里）
- **真实性**：✅ 已复现。修前 `packages/fushi_engine/lib/srs/text/srs_text_import.dart:487` 的 `flush` 先经 `ensureDeckPath` 逐层独立建组，再调 `importDrafts` 写笔记。注入笔记缓存写失败，笔记事务回滚后牌组实体仍多于导入前。
- **[x] ① 已修复** — `packages/fushi_engine/lib/srs/srs_db_store.dart:4785` 在同一独占区解析路径并复用建组与复活草稿，`srs_text_import.dart:483` 将其和本批新笔记一起交给一次 `import_drafts`。嵌套牌组按完整路径派生，保留改名碰撞与复活设置规则；之前已提交的批次不受影响。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/srs/text/srs_text_import_test.dart:280` 在原生库的 `notes` 表上注入中止触发器，断言笔记、新牌组、已删牌组复活一并回滚，移除触发器重试后验证父子身份与大小写变体复用。
- **备注**：影响面窄（只在落库本身出错时出现，结果是多一个空牌组，不丢数据）。
