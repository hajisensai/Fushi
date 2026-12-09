## BUG-6011 · Windows 本机跑：视频本地文件 / 合集封面卡 / 合集 hero 三个测试按分隔符断言恒红（develop 既有）
- **报告**：2026-12-10（集成 PR #5075 的 local_gate 发现：代数 40 的私有调度器不给别的机器派活，全量测试只能在本机 Windows 跑）
- **真实性**：✅ develop 既有的测试缺陷，Windows 上必现。2026-12-10 在 origin/develop `3849946746` 的独立 worktree 里跑 `dart tool/heavy.dart --here -- flutter test test/media/video/video_local_files_test.dart test/pages/home_video_collection_cover_card_test.dart test/pages/collection_hero_scrape_meta_test.dart`，exit 1，`+40 -8`：
  - `test/media/video/video_local_files_test.dart`「Windows：分隔符写法不同的同一集只留一条」：期望 `'D:/v/e1.mkv'`，实际得到 `D:\v\e1.mkv`。`StoredPath.external(...)` 经 `rootRegistry.localPathsOrEmpty`（`packages/fushi_engine/lib/media/video/video_local_files.dart:82` `playlistEntryPaths`）解析出来的是 Windows 原生分隔符，断言却还是旧的「原样返回」口径。
  - `test/pages/home_video_collection_cover_card_test.dart`（`:260` 等，共 6 条）与 `test/pages/collection_hero_scrape_meta_test.dart`「BUG-3756 … hero build 零同步文件调用」：拿 `'${dir.path}/x.png'` 和 `FileImage.file.path` 比；封面路径经存储往返后成了 `dir\x.png`。部分用例还连带 `DatabaseWorkCancelledException(unregistered)`，因为前一条断言失败后没收尾。
  - 同类，同一 develop worktree 另跑：`test/media/music/asr/music_asr_subtitle_test.dart` 三条（期望 `…\music\cd/image.flac`，实际 `…\music\cd\image.flac`），`+26 -3`；`test/media/music/music_video_auto_match_test.dart`「同一下载发布里的特典…来源搬家后照样找得到」`Bad state: No element`，`+9 -1`。两份都在集成分支 gate 批 6 / 8 里同样红。
- **根因**：path-value-typed 改造（BUG-5812 ③）后，路径列一律经 `StoredPath` 往返，本机解析结果是平台原生写法；这几条测试仍按「写进去什么就读出什么」断言。CI 跑在 Linux 上，它们不红（video_local_files 那条在非 Windows 下直接 skip），所以一直没人发现。
- **[ ] ① 未修复** — 方向：断言改成 `p.equals` / `platformPathKey` 比较（按路径等价而不是按字符串），或期望值也经 `rootRegistry` 往返一次。只改测试，不改产品代码：原生分隔符才是对的。
- **[ ] ② 未加自动化测试** — 修好后就是这三个测试本身；在 Windows 节点上跑一遍确认。
- **备注**：不挡 #5075（集成分支与 develop 上表现相同，属伪红）。
