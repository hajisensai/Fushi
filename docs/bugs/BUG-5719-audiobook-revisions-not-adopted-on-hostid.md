## BUG-5719 · 老 host 学到 hostId 后有声书版本记录成孤儿
- **报告**：2026-12-01（批 3 B5 HostIdentity 收口时盘点出的残留，不是用户报的）
- **真实性**：✅ 真 bug。从代码路径推出，没有在真机上复现。
  - 互联有声书下载记录的来源是「来源种类 + 对端身份」（`fushi/lib/src/sync/remote_audiobook_revision_store.dart:62`），对端身份就是 `HostIdentity.key`。
  - 这些记录存在设备本地偏好 `interconnect_audiobook_revisions` 里（`fushi/lib/src/sync/remote_audiobook_revision.dart:16`）。
  - 老 host 学到 hostId 后，来源字符串变了。领养事务（`fushi/lib/src/sync/host_identity_adoption.dart` 的 `_adopters`）不改写这条偏好的 `source` 字段，所以旧记录对不上当前来源。
  - 结果：「host 上换过内容」的提示失效。
- **[ ] ① 未修复**：按 `source` 里的身份段，把这条偏好加进 `_adopters`。动手前先确认它的读写口没有内存缓存；如果有，按 BUG-5718 的办法处理。
- **[ ] ② 未加自动化测试**：修的时候在 `fushi/test/sync/host_identity_adoption_test.dart` 加一类用例。
- **备注**：与 BUG-5718、BUG-5720 是同一个机制。
