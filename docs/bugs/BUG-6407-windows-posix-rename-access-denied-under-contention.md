## BUG-6407 · Windows 上多个进程同时改写同一个文件时，原子写的改名以「拒绝访问」失败
- **报告**：2026-12-24（合并门在 develop `29b8feae916` 的代码上也红：`packages/fushi_engine/test/utils/atomic_text_file_lock_contention_windows_test.dart`「多个进程读写同一个目标，同时有进程不停地删锁文件」；尚无用户报告）
- **真实性**：✅ 有失败记录，根因未定。写者在 `packages/fushi_engine/lib/platform/windows_posix_rename.dart:198`（`renameReplacingWithPosixSemantics`）拿到 errno 5，写入失败；临时文件原样留着，目标内容没坏。当时整机同时在跑多组测试。两个待证的猜测：目标正被别的程序（杀软、索引器）以不带 `FILE_SHARE_DELETE` 的方式开着；锁文件被删后重建，两个写者锁在不同的文件上，互斥失效（BUG-5620 当时实测认为不会发生）。
- **[ ] ① 未修复** — 先查明是谁挡住了改名（失败时列出占着目标的进程），再决定是补互斥还是有界重试。
- **[ ] ② 未加自动化测试** — 现有用例能偶发撞上，根因定下来后补一条必现的。
- **备注**：与 BUG-5620（打不开锁文件）不是同一处失败。
