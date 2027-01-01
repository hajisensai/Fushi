## BUG-7042 · 互联 host 停机恰逢本机制卡查文件状态：制卡要的指纹计算被打断，停机还等它停下
- **报告**：2027-01-01（发包门 run 53117713217 分片 1，`interconnect_video_fingerprint_test.dart`「同一文件本机制卡也在等」超时）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/video_source_fingerprint.dart` `fingerprint()` 先异步查文件状态和缓存，
  到 `_join` 才把自己算作等待方。host 在这中间停机时看不到制卡在等，`_join` 的取消回调就把那次计算打断，
  `FushiSyncServer.stop` 等它真正停下，制卡随后从头再算一遍。机器忙时查文件状态变慢，这段空档变长。
- **[x] ① 已修复** — 调用一开始就同步登记「正在要这个文件」（`_asking`），取消时把它算作还有人要；登记了却没并进计算的
  （查到缓存、文件没了）自己负责打断并等停。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_source_fingerprint_test.dart`：查文件状态时取消，计算不打断、取消方不等、
  不重算；没并进来时打断并等停下。
- **备注**：测试的时限没动。
