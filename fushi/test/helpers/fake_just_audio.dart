import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

/// 有声书控制器测试用的假音频后端：just_audio 平台层 + audio_session 通道都换成
/// 内存实现，seek 立即把目标位置当播放事件回报（单文件，时长 [duration]，默认 100 秒）。
///
/// 只在 [testWidgets] / 已 `TestWidgetsFlutterBinding.ensureInitialized()` 的测试里
/// 调用；teardown 自动还原原平台与通道。
void installFakeJustAudio({Duration duration = const Duration(seconds: 100)}) {
  const MethodChannel audioSessionChannel = MethodChannel(
    'com.ryanheise.audio_session',
  );
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(audioSessionChannel, (_) async => null);
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, null);
  });

  final JustAudioPlatform previousPlatform = JustAudioPlatform.instance;
  JustAudioPlatform.instance = _FakeJustAudioPlatform(duration);
  addTearDown(() {
    JustAudioPlatform.instance = previousPlatform;
  });
}

/// 装好假后端、载入一本单文件有声书（时长 [duration]）的控制器。调用方负责 dispose。
Future<AudiobookPlayerController> loadFakeAudiobookController({
  int initialPositionMs = 0,
  Duration duration = const Duration(seconds: 100),
}) async {
  installFakeJustAudio(duration: duration);
  final AudiobookPlayerController c = AudiobookPlayerController();
  final File audioFile = File(
    '${Directory.systemTemp.path}/fushi-fake-audio-${DateTime.now().microsecondsSinceEpoch}.mp3',
  );
  audioFile.writeAsBytesSync(const <int>[0]);
  addTearDown(() {
    if (audioFile.existsSync()) audioFile.deleteSync();
  });
  await c.load(
    audiobook: Audiobook()
      ..bookKey = 'book'
      ..audioPaths = const <String>[]
      ..audioRoot = null
      ..alignmentFormat = 'srt'
      ..alignmentPath = '',
    audioFiles: <File>[audioFile],
    initialPositionMs: initialPositionMs,
  );
  c.onPositionWrite = (String uid, int ms) async {};
  return c;
}

/// 播放器自己播到 [ms]（不是谁发的 seek）：假后端自己不发事件，由测试推。
/// 但在播时 just_audio 的 `position` 会从这里按真实时钟接着往前走，要用足够长的句子隔开。
void playFakeAudioTo(int ms) =>
    (JustAudioPlatform.instance as _FakeJustAudioPlatform).player!._emit(ms);

/// 播放器从最后报的位置（载入 / 最近一次 seek / 上次推到的地方）再往前播 [ms]。
void playFakeAudioBy(int ms) {
  final _FakeAudioPlayer player =
      (JustAudioPlatform.instance as _FakeJustAudioPlatform).player!;
  player._emit(player._lastMs + ms);
}

/// 之后的平台播放请求都以 [error] 失败；传 null 恢复正常。播放器载入后才能调。
void failFakeAudioPlay(Exception? error) =>
    (JustAudioPlatform.instance as _FakeJustAudioPlatform).player!._playError =
        error;

/// 播放器自己播到第 [index] 个音频文件的 [ms]（朗读会话每句一个文件）。
void playFakeAudioToFile(int index, {int ms = 0}) =>
    (JustAudioPlatform.instance as _FakeJustAudioPlatform).player!._emit(
      ms,
      index: index,
    );

class _FakeJustAudioPlatform extends JustAudioPlatform {
  _FakeJustAudioPlatform(this.duration);

  final Duration duration;
  _FakeAudioPlayer? player;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    player = _FakeAudioPlayer(request.id, duration);
    return player!;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    await player?.dispose(DisposeRequest());
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async {
    await player?.dispose(DisposeRequest());
    return DisposeAllPlayersResponse();
  }
}

class _FakeAudioPlayer extends AudioPlayerPlatform {
  _FakeAudioPlayer(super.id, this.duration);

  final Duration duration;

  final StreamController<PlaybackEventMessage> _events =
      StreamController<PlaybackEventMessage>.broadcast();

  int _lastMs = 0;
  Exception? _playError;
  int _index = 0;

  void _emit(int ms, {int? index}) {
    _lastMs = ms;
    _index = index ?? _index;
    _events.add(
      PlaybackEventMessage(
        processingState: ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: Duration(milliseconds: ms),
        bufferedPosition: Duration(milliseconds: ms),
        duration: duration,
        icyMetadata: null,
        currentIndex: _index,
        androidAudioSessionId: null,
      ),
    );
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _emit(
      request.initialPosition?.inMilliseconds ?? 0,
      index: request.initialIndex,
    );
    return LoadResponse(duration: duration);
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    final Exception? error = _playError;
    if (error != null) throw error;
    return PlayResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _emit(request.position?.inMilliseconds ?? 0, index: request.index);
    return SeekResponse();
  }

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest request,
  ) async => SetAndroidAudioAttributesResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
  setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async => SetAutomaticallyWaitsToMinimizeStallingResponse();

  @override
  Future<SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse>
  setCanUseNetworkResourcesForLiveStreamingWhilePaused(
    SetCanUseNetworkResourcesForLiveStreamingWhilePausedRequest request,
  ) async => SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();

  @override
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(
    SetPreferredPeakBitRateRequest request,
  ) async => SetPreferredPeakBitRateResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async => SetShuffleModeResponse();

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async => SetShuffleOrderResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async => SetSkipSilenceResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();

  @override
  Future<SetWebCrossOriginResponse> setWebCrossOrigin(
    SetWebCrossOriginRequest request,
  ) async => SetWebCrossOriginResponse();

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    if (!_events.isClosed) await _events.close();
    return DisposeResponse();
  }
}
