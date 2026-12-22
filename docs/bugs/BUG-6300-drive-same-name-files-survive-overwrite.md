## BUG-6300 · Google Drive 同名文件只删一份：覆盖写 / 删除留下旧副本，之后按名读可能读到旧内容
- **报告**：2026-12-22（审查外部 PR #5399 时发现）
- **真实性**：✅ 真 bug。Google Drive 允许同一个文件夹里有多个同名文件（两台设备并发首写同一个名字就会各建一份）。
  - 复习同步位置 `packages/fushi_engine/lib/srs/sync2/srs_location_store.dart` 的 `_findAllIn` 在每个文件夹里只用 `findAsset` 取**第一份**，
    `list()` 也只记第一份的定位符，所以 `_deleteAll` 只删一份：普通删除之后同名副本还在，对象等于没删掉。
  - 覆盖写原来靠 `putAsset` 再按名查一次、原地更新剩下那份，碰巧收敛。PR #5399 把覆盖写改成不查重的 `createAsset` 后，旧副本留下、
    又多一份新的，按名读可能拿到旧内容（`meta.json`、清除重写的段、可疑媒体的覆盖修复都受影响）。
  - 同一写法还在 `srs_profile_link.dart`（说明文件、并入提示、撤说明文件）、`srs_profile_departure.dart`（离开通知、撤说明文件）、
    `anki_box_landing.dart`（撤认领）。
  - 同一处的另外两个洞：下载失败一次就把这个名字从列表里划掉、删除还没成功就先划掉，之后的写都会把它当成「列过、没有」而直接新建。
- **根因**：资产存储只有「按名找一个」，没有「按名找全部」，调用方无从满足 `createAsset`「调用方保证不重名」的前提。
- **[x] ① 已修复** —
  - `SyncAssetCreateStore`（能不查重直接建的后端）同时要求 `findAssets`（全部同名文件）；`SyncAssetSameName` 扩展给出 `findAssetsNamed` /
    `deleteAssetsNamed`，以上各处「找一个、删一个」全部改走它。Google Drive 实现翻完所有页、排除同名文件夹；混淆包装原样委托。
  - 位置存储的列表缓存记全部同名定位符；覆盖写总是按名重查后全删；下载失败时整份列表作废，删成功之后才划掉名字。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/srs/sync2/srs_location_duplicate_folders_test.dart`（假后端允许同名文件：覆盖写 /
  删除在列过与没列过目录时都只剩应有的份数、列表过期、下载 / 删除失败后再写、说明文件 / 并入提示 / 离开通知）；
  `fushi/test/sync/google_drive_same_name_files_test.dart`（真实 Drive 处理器 + 假 HTTP：跨页、不含文件夹、混淆包装不退化）。
- **备注**：未在真实 Google Drive 上验证。列目录与写之间别的设备抢先建出同名文件的窗口仍在（Drive 没有原子的「不存在才建」），
  留下的副本在下一次覆盖写或删除时一并清掉。
