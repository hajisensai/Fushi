## BUG-6020 · 重新定位音频按文件名重排，顺序不是名字序的书整本错位
- **报告**：2026-12-04（维护者：提案 6 第 2 步「加固」沿代码发现）
- **真实性**：✅ 真 bug（读码 + 测试）。书架「重新定位文件」把选择器给的文件按名字排（`fushi/lib/src/pages/implementations/reader_history/books.part.dart:2044` `orderAudiobookFiles`），仓储原样写下（`packages/fushi_audio/lib/src/audiobook/srt_book_repository.dart:587` `jsonEncode(newPaths)`）。重新定位的语义是「同一批文件挪了位置、进度不动」，但已存的顺序是权威顺序（cue 的 `audioFileIndex` 按它算）：只要原顺序不是名字序（下载配对、旧入口、以后的自定义顺序），重新定位后每个下标都换成了别的文件。
- **[x] ① 已修复** — 纯函数 `alignRelocatedAudioPaths`（`packages/fushi_audio/lib/src/audiobook/audio_file_sort.dart`）：同名文件（不分大小写）回到原来的下标，同名多个时按路径自然序配对，对不上名字的槽位才用剩下的文件按名字序补；数量不同或原来没登记时按名字序（数量不同原本就拒绝 / 先确认）。结果只取决于选中的文件集合，对自己的输出再跑一遍不变。唯一写入口 `relocateAudioPaths` 内部按它写，返回实际写下的顺序（`SrtBookRelocated.audioPaths`）；界面先用新的 `relocationOrder` 拿同一个顺序给用户确认，书架内存模型用实际写下的顺序。
- **[x] ② 已加自动化测试** — `packages/fushi_audio/test/audiobook/audiobook_relocate_order_test.dart`（纯函数）；`fushi/test/media/audiobook/srt_book_relocate_audio_test.dart`（非名字序的书重新定位后顺序不变、预览与写入一致）。
- **备注**：
