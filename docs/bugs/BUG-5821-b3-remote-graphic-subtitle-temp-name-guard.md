## BUG-5821 · integration/batch3 守卫红：video_fushi/subtitle.part.dart 的远端图形字幕临时文件名在 tempDirectory 下手拼
- **报告**：2026-12-03（d2-backup 流定向测试时发现；与 d2-backup 改动无关，基线 integration/batch3 上即红）
- **真实性**：✅ 真 bug（守卫红）。`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:6359` 在 `tempDirectory()` 下用 `p.join(temp.path, 'fushi_remote_graphic_…_${microsecondsSinceEpoch}')` 手拼在途文件名，`fushi/test/storage/storage_area_derivation_guard_test.dart:948`「没有不经登记表从数据根手拼的目录 / 状态文件」判红（比清单多 1 处）。
- **[ ] ① 未修复** — 在途文件应走 `createScratchTemp(prefix)` / `AppPaths.sessionTempDirectory()`（守卫提示的正路），不在根下手拼名字。
- **[ ] ② 未加自动化测试** — 守卫本身即自动化测试，修复后转绿即可。
- **备注**：d2-backup 流（PR #4838）未改该文件，只登记。
