## BUG-6407 · Windows 并发读写同一个文件时，原子写的改名偶发「拒绝访问」
- **报告**：2026-12-23（性能普查跑测试时发现，当时另登记了一条，2026-12-24 并入本条）；2026-12-24 合并门在 develop `29b8feae916` 的代码上也红。尚无用户报告。
- **真实性**：✅ 有失败记录，根因未定。写者在 `packages/fushi_engine/lib/platform/windows_posix_rename.dart:198`（`renameReplacingWithPosixSemantics`）拿到 errno 5，这一次写入失败；临时文件原样留着，目标内容没坏。间歇红的用例：
  - `packages/fushi_engine/test/utils/atomic_text_file_lock_contention_windows_test.dart`「多个进程读写同一个目标，同时有进程不停地删锁文件」（本机单跑 3 次红 1 次）；
  - `packages/fushi_engine/test/utils/atomic_text_file_concurrent_test.dart`「四个 isolate 并发写同一个目标：都成功，目标是完整内容」（跑 9 次红 1 次）；
  - `packages/fushi_engine/test/utils/windows_posix_rename_test.dart`「别的 isolate 循环 existsSync / statSync 目标时，替换全部成功」。这条只有一个写者、完全不经过锁文件，所以「锁文件被删后重建、两个写者互斥失效」解释不了它。
- BUG-5651 已把替换换成 POSIX 语义，之后仍会出现，说明还有它没覆盖的来源。待证的猜测：目标或临时文件正被别的程序（杀软、索引器）以不带 `FILE_SHARE_DELETE` 的方式开着（本机装有杀软）。
- **[ ] ① 未修复** — 先记下失败时的 NTSTATUS 与占着文件的进程，再决定怎么改。不要用重试掩盖。
- **[ ] ② 未加自动化测试** — 上面几条能偶发撞上，根因定下来后补一条必现的。
- **备注**：与 BUG-5620（打不开锁文件）不是同一处失败。
