## BUG-6820 · 季号只写在目录上时，本机与远端的同一集出两张卡
- **报告**：2026-12-24（#5764 审查）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/collections/collection_episode_slot.dart` 的 `pairRemoteEpisodesWithLocal`：本机一侧按完整路径解析（认目录季号，264 行），远端一侧只看文件名、缺省第 1 季（279 行）。季号只写在目录上时两边的键不同，同一集出两张卡；本机第 1 季与远端第 2 季的同号集则会并成一张。
- **[x] ① 已修复** — 远端文件名没写季号时取 host 按完整路径算好下发的分栏 `RemoteVideoInfo.sectionKey`，不改协议；旧 host 不带分栏，仍按第 1 季。
- **[x] ② 已加自动化测试** — `fushi/test/media/collections/collection_episode_local_remote_merge_test.dart`。
- **备注**：
