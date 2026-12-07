import 'dart:io';

import 'package:fushi_engine/mining/sentence_audio_format.dart'
    show SentenceAudioEncoderSupport;

/// 套件级默认：进程内共享的 [SentenceAudioEncoderSupport.instance] 不真起 ffmpeg，
/// 探测立即按「这个进程没有 ffmpeg」失败——只认 AAC，与生产在无 ffmpeg 进程里的降级
/// 一致，且各宿主（装没装 ffmpeg）行为相同。
///
/// 根因（BUG-5916）：制卡「媒体参数」子页的句子音频分组一挂上就经
/// `sentenceAudioEncoderProbeListenable` 调 `ensureProbed`，后者起
/// `ffmpeg -hide_banner -encoders` 子进程并挂 20s 超时计时器；FakeAsync 里子进程永远
/// 不会回来，测试结束时计时器还挂着就报 pending timer（与
/// `installFakeVideoSpecsProbe` 治的是同一类问题）。
///
/// 由 `test/flutter_test_config.dart` 调用。测探测本身的用例显式构造带 `backend:` 的
/// 实例（见 `test/mining/sentence_audio_format_test.dart`）；需要「MP3 可用」的用例在
/// 自己的 `setUp` 里换掉 [SentenceAudioEncoderSupport.instance]、`tearDown` 再调本函数。
void installNoSentenceAudioEncoderProbe() {
  SentenceAudioEncoderSupport.instance = SentenceAudioEncoderSupport(
    backend: () => throw const ProcessException('ffmpeg', <String>[
      '-hide_banner',
      '-encoders',
    ], 'host tests never spawn ffmpeg (installNoSentenceAudioEncoderProbe)'),
  );
}
