## BUG-5832 · fushi_engine 两条视频用例只在 Windows 上红（integration/batch3 基线即红）
- **报告**：2026-12-04（第 3 批 path-value-typed 定向测试时发现，非用户报告）
- **真实性**：✅ 真红，且与 path-value-typed 无关：在 `origin/integration/batch3` 的 `12562b7f9e` 上，用 `dart ../../fushi/tool/heavy.dart --here -- dart test …` 在本机 Windows 跑，同样是这两条红；同一批用例在 self-mac 上是绿的。根因还没查，`file:line` 待定位：
  - `packages/fushi_engine/test/media/video/organize/video_filename_organize_test.dart`「目录合集：成员全部跟着走 → 换目录键（撤销换回）；拆开合集 → 拒绝」：`plan.folderCollectionMoves.single` 报 `Bad state: No element`，即规划器没有产出目录合集的换键。疑点：合集 `source_folder_path` 存的是 `videoSourceFolderPath(video, root)` 经 `toStoredNullable` 的值，Windows 上是带反斜杠的 `fushi-ext:` 外部路径，规划侧比对目录键时可能用了另一种写法。
  - `packages/fushi_engine/test/media/video/video_library_prune_test.dart`「合集有一集在根外仍在、一集在嵌套来源下：成员表里的集全缺失也不回收整行」：本来源成员表里这条视频的条目期望 1 条 `missing`，实际 2 条。疑点：嵌套来源（`root/Nested`）下那一集在 Windows 上也被算进了外层来源的成员。
- **[ ] ① 未修复** — 先按上面两个疑点沿真实代码路径定位，再判断是规划 / 成员判定的平台路径口径问题，还是用例夹具问题。
- **[ ] ② 未加自动化测试** — 现有两条用例就是复现；修好后它们在 Windows 上转绿，即为回归测试。
- **备注**：PR #4867 没有改这两条用例覆盖的生产代码，也没有改这两段用例；PR 分支上的结果与基线相同（这两条红，其余 75 条绿）。
- **备注（2026-12-04 复审轮）**：PR #4867 复审修正后（`b449f2154b`）再跑，`video_library_prune_test` 那条在 **wight-mac（macOS）上也红**、本机 Windows 复跑同样红（dist 判 `redOnBoth`），同一断言（期望 1 条 `missing`、实际 2 条）；`video_filename_organize_test` 那条仍只在 Windows 红（wight-mac 复跑绿）。所以 prune 这条不是 Windows 专属：self-mac 绿、wight-mac 红，疑点转向临时目录 / 嵌套来源前缀判定对机器路径形态（符号链接、大小写）的依赖。复审这一轮只把 `playlistEntryPaths` 的元素类型换成 `StoredPathElement`（语义不变：读不出 / 解析不了都是空串），未改成员判定。
