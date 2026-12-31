import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:fushi/src/media/playback/starts_playback.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:just_audio/just_audio.dart';

/// 用户点一下就出声的短音频（制卡试听、录音回放、配音试听、边听边读的试听）共用的
/// 播放器：这些界面只调这里的 [play] / [toggle]，不直接调 just_audio 的 `play`。
///
/// 三件每个调用点都要做对的事收在这一处：
/// - 平台播放请求失败时 just_audio 的 `playing` 仍停在 true，不退回来的话按钮一直显示
///   「暂停」、再点也不会重新请求播放——[play] 失败先退回暂停再抛出；
/// - 播完再点要从头放（[toggle]）；
/// - [duckOthers] 时按系统音频会话压低别的 app，停下即归还；拔耳机就暂停。
///
/// 有声书 / 音乐 / 视频这类要「替用户续播」的媒体不用它，走各自的控制器与
/// `PlaybackHoldSet`。
class ClipAudioPlayer extends AudioPlayer {
  ClipAudioPlayer({this.duckOthers = false});

  final bool duckOthers;

  StreamSubscription<void>? _noisySub;
  bool _disposed = false;

  bool get _ended => processingState == ProcessingState.completed;

  /// 真的在出声：just_audio 播完后 `playing` 仍为 true，不能直接拿来当按钮状态。
  bool get isSounding => playing && !_ended;

  /// 从当前位置播放。
  @override
  @startsPlayback
  Future<void> play() async {
    final AudioSession? session = await _openSession();
    if (_disposed) return;
    unawaited(session?.setActive(true));
    try {
      await super.play();
    } catch (_) {
      if (!_disposed) await pause();
      rethrow;
    } finally {
      unawaited(session?.setActive(false));
    }
  }

  /// 播放键：在出声就暂停，停着就接着放，播完了从头放。
  @startsPlayback
  Future<void> toggle() async {
    if (isSounding) return pause();
    if (_ended) await seek(Duration.zero, index: 0);
    if (_disposed) return;
    await play();
  }

  Future<AudioSession?> _openSession() async {
    if (!duckOthers || !supportsNativeAudio) return null;
    final AudioSession session = await AudioSession.instance;
    await session.configure(
      const AudioSessionConfiguration(
        avAudioSessionCategory: AVAudioSessionCategory.playback,
        avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.duckOthers,
        avAudioSessionMode: AVAudioSessionMode.defaultMode,
        avAudioSessionRouteSharingPolicy:
            AVAudioSessionRouteSharingPolicy.defaultPolicy,
        avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.none,
        androidAudioAttributes: AndroidAudioAttributes(
          contentType: AndroidAudioContentType.music,
          usage: AndroidAudioUsage.media,
        ),
        androidAudioFocusGainType:
            AndroidAudioFocusGainType.gainTransientMayDuck,
        androidWillPauseWhenDucked: true,
      ),
    );
    if (!_disposed) {
      _noisySub ??= session.becomingNoisyEventStream.listen(
        (void _) => unawaited(pause()),
      );
    }
    return session;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    await _noisySub?.cancel();
    _noisySub = null;
    await super.dispose();
  }
}
