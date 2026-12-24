## BUG-6467 · 重开同一本后，旧会话迟到的推送把远端进度退回旧位置
- **报告**：2026-12-25（审查 PR #5796 时提出）
- **真实性**：✅ 真 bug。关书只等有限时间就放手。Kavita（`fushi/lib/src/media/kavita/kavita_progress_sync.dart:141`）：旧推送挂住、重开同章继续读后，旧会话补跑把旧页推上去。Audiobookshelf（`fushi/lib/src/media/audiobook/remote/audiobookshelf_progress_sync.dart`）有三处同类：挂住的同步在会话关掉后收到 404，会改用旧位置直接写；开会话挂住时关书，会话迟到后用旧位置收尾；关书等在途同步期间已重开，仍用旧位置收尾。行号按 b974bc9ddc8。
- **[x] ① 已修复** — `fushi/lib/src/media/remote_progress_ownership.dart`：同一份进度只归最近打开的会话写，旧会话没发出去的位置作废。Kavita 的写入还按先后逐个发，新页不会先于旧会话挂住的那次落到服务器；Kavita 在拉取与决策之前就接手。
- **[x] ② 已加自动化测试** — `fushi/test/media/kavita/kavita_progress_test.dart`「旧会话推送挂住、放手后又重开同一章」、`fushi/test/media/audiobook/audiobookshelf_progress_sync_test.dart`「关书后才失败的旧同步」「开会话挂住就关书、又重开听了下去」。
- **备注**：Kavita 的补跑是 BUG-6460 的修复带进来的；Audiobookshelf 三处是原有的。Audiobookshelf 已发出去、还挂在路上的旧请求拦不住，若晚于新会话的同步落地，由新会话的下一次同步或关书覆盖。
