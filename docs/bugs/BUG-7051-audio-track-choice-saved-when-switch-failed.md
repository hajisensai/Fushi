## BUG-7051 · 切音轨失败时，没生效的选择已经存下来
- **报告**：2027-01-01（开发者复核登记，反馈 r3pE92uBQm）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/pages/implementations/video_fushi/audio_track.part.dart` 的 `_selectAudioTrack`：落库与原生切轨同时开始，切轨抛错没有退回，库、选中态、互联同步都留着没生效的那条）
- **[x] ① 已修复** — 新增 `AudioTrackChoiceCommit`：切上了才落库；失败退回还在放的那条、提示一次、遥控端收到失败；没等到结果就退出时按最后一次选择记下；连选两条、换集、播放器被换掉都有明确归属
- **[x] ② 已加自动化测试** — `fushi/test/media/video/audio_track_choice_commit_test.dart`、`fushi/test/pages/video_playback_choice_persist_test.dart`
- **备注**：同类核对过主 / 副字幕选轨：图形轨本来就是切上了才记，文字轨的选择在 cue 换上那一刻就已生效，没有这个问题
