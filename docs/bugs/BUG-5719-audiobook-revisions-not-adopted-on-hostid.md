## BUG-5719 · 老 host 学到 hostId 后有声书版本记录成孤儿
- **报告**：2026-12-01（批 3 B5 HostIdentity 收口时盘点出的残留，不是用户报的）
- **真实性**：✅ 真 bug。从代码路径推出，没有在真机上复现。
  - 互联有声书下载记录的来源是「来源种类 + 对端身份」（`fushi/lib/src/sync/remote_audiobook_revision_store.dart:62`），对端身份就是 `HostIdentity.key`。
  - 这些记录存在设备本地偏好 `interconnect_audiobook_revisions` 里（`fushi/lib/src/sync/remote_audiobook_revision.dart:16`）。
  - 老 host 学到 hostId 后（以及升级当下多条老地址归一个规范键时），来源字符串变了。领养事务（原 `host_identity_adoption.dart` 的 `_adopters`）不改写这条偏好的 `source` 字段，所以旧记录对不上当前来源。
  - 结果：「host 上换过内容」的提示失效。
- **[x] ① 已修复**（批 3 B5 复审）：登记为 `kHostKeyedStates` 的 `audiobookRevisions`，`_mergeAudiobookRevisions` 在配对列表的归并事务里把 `interconnect|<旧键>` 改成规范键。读写口 `RemoteAudiobookRevisionStore` 直读库、无内存缓存。
- **[x] ② 已加自动化测试**：`fushi/test/sync/host_keyed_state_test.dart`（六类状态同一组用例）。
- **备注**：与 BUG-5718、BUG-5720 是同一个机制。
