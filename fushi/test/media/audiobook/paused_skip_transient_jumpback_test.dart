import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi_audio/fushi_audio.dart';

import 'support/gated_just_audio_platform.dart';

/// BUG: 有声书暂停后点「前进/后退」(按句模式) 会跳转两次——下一句会跳回这一句、
/// 上一句乱跳。
///
/// 旧根因：落定判据是 `posMs >= targetMs - 容差`。暂停在本句末尾点下一句时，旧位置
/// 已落进窗内；点上一句时旧位置本就高于目标——两种都被误判成落定，按旧位置重解析
/// 回旧句。
///
/// 现在落地只认平台回报（BUG-5630）：落地前的旧位置一律不算，落地后写入目标句。
/// 下面在「平台还没回 seek」的窗口里喂旧位置，断言高亮不被拉回。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late GatedJustAudioPlatform platform;
  setUp(() => platform = installGatedJustAudioPlatform());

  test('暂停态点下一句：落地前的旧位置（接近本句末尾）不把高亮拉回', () async {
    final (
      AudiobookPlayerController c,
      GatedAudioPlayer player,
    ) = await loadGatedController(platform, <AudioCue>[
      gatedTestCue(0),
      gatedTestCue(1000),
    ]);
    player.holdSeeks = true;

    final Future<void> skip = c.skipToCue(c.chapterCuesSnapshot[1]);
    await Future<void>.delayed(Duration.zero);
    // seek 之前的位置 800：在 cue0 内、离 cue1.start 只有 200ms。
    c.debugUpdateCueForPosition(800);
    player.landNextSeek();
    await skip;
    expect(c.currentCue?.startMs, 1000);
    // 落地后的第一帧真实位置。
    c.debugUpdateCueForPosition(1000);
    expect(c.currentCue?.startMs, 1000);
  });

  test('暂停态点上一句：落地前的旧高位置不把高亮拉回', () async {
    final (
      AudiobookPlayerController c,
      GatedAudioPlayer player,
    ) = await loadGatedController(platform, <AudioCue>[
      gatedTestCue(0),
      gatedTestCue(1000),
      gatedTestCue(2000),
    ]);
    await c.skipToCue(c.chapterCuesSnapshot[2]);
    player.holdSeeks = true;

    final Future<void> skip = c.skipToCue(c.chapterCuesSnapshot[1]);
    await Future<void>.delayed(Duration.zero);
    c.debugUpdateCueForPosition(2100);
    expect(c.currentCue?.startMs, 2000, reason: 'nothing moves before landing');
    player.landNextSeek();
    await skip;
    expect(c.currentCue?.startMs, 1000);
    c.debugUpdateCueForPosition(1000);
    expect(c.currentCue?.startMs, 1000);
  });
}
