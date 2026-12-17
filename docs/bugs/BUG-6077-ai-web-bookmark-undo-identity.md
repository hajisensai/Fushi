## BUG-6077 · AI 撤销书签删除误判原有同址书签，父目录重建后旧引用失效
- **报告**：2026-12-12，反馈 13Uk0_OC8A。
- **真实性**：✅ 真 bug。原 fushi/lib/src/ops/op_descriptions_web.dart:338-347 对全库同 URL 无条件判冲突，重建目录又分配新 id，先删子项再删父目录的倒序撤销找不到旧父级。
- **[x] ① 已修复** — 捕获原有同网址书签的本机 id，恢复时同一事务内判冲突、写回原本机 id 和位置。跨端继续按新建处理，原删除墓碑不动。
- **[x] ② 已加自动化测试** — fushi/test/ops/op_undo_web_test.dart 覆盖跨目录同址、逆序撤销、删除后主动重加。fushi/test/web_browser/drift_web_browser_store_test.dart 验证本机 id、顺序及同步墓碑。
