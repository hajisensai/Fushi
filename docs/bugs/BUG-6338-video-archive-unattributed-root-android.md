## BUG-6338 · 没有来源归属的视频在安卓上原件已删也不采用同步来的归档标记
- **报告**：2026-12-22（独立审查读码指出）
- **真实性**：✅ 真 bug（读码 + 「盘根列不出来」用例复现；未在安卓真机上实测）。根因（修前行号）：`packages/fushi_engine/lib/media/video/video_archive_sync.dart:238` 对没有 `sourceId` 的条目拿 `p.rootPrefix(path)` 当「所在存储的根」，POSIX 上恒为 `/`；安卓上 app 列不出 `/`，`_hasEntries` 恒 false，原件删了也一直判 unknown。反过来，在列得出 `/` 的系统上，没挂上的可插拔卷也不会被单独识别。
- **[x] ① 已修复** — 新增 `videoOriginalStorage`，依次认：条目的来源根 → 根注册表里的受管存储根 / 别的来源根 → `videoStorageVolumeRoot` 给的存储卷。卷根为 `/`（可插拔存储之外）时不要求列出它，只看最近的现存上级目录；app 受管区域里的文件不套「空目录疑似掉挂载」护栏。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/video_archive_sync_probe_test.dart`（盘根列不出来时，app 自己目录里的原件没了照样采用标记，旧代码上变红；安卓 SD 卡 / 主存储 / 受管根 / 来源根各认到哪块存储）。
- **备注**：
