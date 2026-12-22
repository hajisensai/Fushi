## BUG-6319 · 漫画广播剧重做中途取消或失败，把旧成品一起毁掉
- **报告**：2026-12-22（#5376 审查报告里的编号 6252；修复取自 #5421）
- **真实性**：✅ 真 bug（沿代码路径确认，新增用例在旧代码上变红）。`packages/fushi_engine/lib/tts/manga_audio/manga_drama_track.dart` `runMangaDramaTrack` 逐段剪完就直接换掉同名旧段，清单要到全部剪完才存：中途取消 / 剪辑失败后，旧清单配着一半新音频。`manga_drama_track_service.dart` 又在发布之后才检查取消、才登记进库；`manga_audio_library.dart` `registerMangaAudio` 分四步写库、不在事务里，中间失败留下对不上的登记。
- **[x] ① 已修复** — 剪辑只写暂存文件，与新清单一起由 `MangaAudioBatch.publishAndCommit` 整批换上并登记入库，任一步失败全部还原；停播放与最后一次取消检查都在发布之前。整卷生成 / 补回 / 单句重生成原来的私有批次并到同一个 `MangaAudioBatch`，不再各有一份。`registerMangaAudio` 收进一个事务。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/tts/manga_audio/manga_drama_track_test.dart`（第二段失败 / 取消 / 入库失败三种都保留旧成品）、`fushi/test/media/manga/audio/manga_audio_render_app_test.dart`（登记中途失败整体回滚）。
- **备注**：换名过程中进程被直接杀掉不会自动还原（旧文件此时以 `.prev` 名字留在目录里）；这个窗口只有连续改名的时间，原来的整卷生成也是如此。
