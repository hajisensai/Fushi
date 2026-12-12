## BUG-6071 · 有声书单句试听跨轨或播完后没有回到原位
- **报告**：2026-12-12（反馈 Mbw-TPJgFB）
- **真实性**：✅ 真 bug（代码路径确认）。packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart:1039 原先只比较文件内毫秒，正偏移可使停止点超出轨尾，换轨后位置归零。
- **[x] ① 已修复** — 记录试听轨号，位置流、换轨事件和整本结束共用幂等收尾，撤销被取代或失败的试听。
- **[x] ② 已加自动化测试** — packages/fushi_audio/test/audiobook/playback_coordinator_test.dart 模拟轨尾 9900 ms 后新轨归零；fushi/test/media/audiobook/skip_to_cue_transient_seek_test.dart 模拟末轨完成。
- **复核**：控制器测试暴露 just_audio 同步广播重入，原先在 playbackEventStream 回调内直接发 pause 与 seek，两者都会向原流同步发事件。fushi/lib/src/media/audiobook/audiobook_controller.dart:1842 改为退出广播后按试听对象身份核对再收尾。除末轨 completed 外，audiobook_controller_seek_test.dart 也经实际控制器发送换轨事件并断言只回位一次。
- **备注**：真机复测待补。
