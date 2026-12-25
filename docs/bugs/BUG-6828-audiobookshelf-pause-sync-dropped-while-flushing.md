## BUG-6828 · Audiobookshelf 定时同步在途时暂停，暂停位置没有立即同步
- **报告**：2026-12-24（盘点 BUG-6824 同类写法时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/audiobook/remote/audiobookshelf_progress_sync.dart:358` 的 `flush()` 在途时直接返回，暂停触发的那次被丢；此时进程被杀，这一段进度就没报上去。正常关书由 `close()` 补发，不受影响。修前行号按 bda9dbd572d。
- **[x] ① 已修复** — `flush()` 经 `CoalescedAsyncRunner`，在途时补发一次最新位置；定时那次在途就跳过，不补；`close()` 开始后不再单独补发。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/audiobookshelf_progress_sync_test.dart`「定时同步还在路上时暂停……」。
- **备注**：无。
