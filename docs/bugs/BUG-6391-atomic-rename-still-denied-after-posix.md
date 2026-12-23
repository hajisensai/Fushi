## BUG-6391 · Windows 并发读写同一目标时原子替换仍偶发拒绝访问
- **报告**：2026-12-23（性能普查跑测试时发现，非用户报告）
- **真实性**：现象属实，根因未定。`packages/fushi_engine/test/utils/atomic_text_file_concurrent_test.dart`
  「四个 isolate 并发写同一个目标：都成功，目标是完整内容」间歇红：
  `PathAccessException: Cannot rename file to '...\page.json' (OS Error: Windows error 5, errno = 5)`。
  当时的分支上整文件单独跑 3 次红 1 次，换回该分支改动前的实现跑 9 次红 1 次，所以不是那个分支带进来的。
  BUG-5651 已把替换换成 POSIX 语义，之后仍会出现，说明还有它没覆盖的来源。
- **[ ] ① 未修复** — 待查：失败时走的是 POSIX 替换还是退回的 `File.rename`
  （`packages/fushi_engine/lib/platform/windows_posix_rename.dart`、
  `packages/fushi_engine/lib/utils/misc/atomic_text_file.dart` 的 `_replaceTarget`），以及对应的 NTSTATUS；
  本机装有杀软，是否由外部进程打开目标引起也没有证实。不要用重试掩盖。
- **[ ] ② 未加自动化测试** — 现有并发用例能间歇复现。
- **备注**：产品影响是并发写同一缓存 / 页表时个别写入报错，旧内容不受损。
