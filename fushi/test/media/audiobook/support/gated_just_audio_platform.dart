import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

/// 有声书控制器测试用的假 just_audio 平台：seek 的返回由测试控制。
///
/// just_audio 的契约是「seek Future 恰在落地时完成」（Android `completeSeek`、桌面
/// just_audio_media_kit 补丁等 libmpv 的收场事件）。[GatedAudioPlayer.holdSeeks]
/// 打开后每条 seek 挂起，直到测试 [GatedAudioPlayer.landNextSeek] /
/// [GatedAudioPlayer.failNextSeek]——中间就是「落地前」窗口，测试在这个窗口里喂
/// 落地前的瞬态位置。
class GatedJustAudioPlatform extends JustAudioPlatform {
  final Map<String, GatedAudioPlayer> _players = <String, GatedAudioPlayer>{};

  /// 第一个建起来的平台播放器（控制器的主播放器；单句试听另建的不算）。
  GatedAudioPlayer? get player =>
      _players.isEmpty ? null : _players.values.first;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    return _players.putIfAbsent(request.id, () => GatedAudioPlayer(request.id));
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async {
    await _players.remove(request.id)?.dispose(DisposeRequest());
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async {
    for (final GatedAudioPlayer p in _players.values.toList()) {
      await p.dispose(DisposeRequest());
    }
    _players.clear();
    return DisposeAllPlayersResponse();
  }
}

/// 见 [GatedJustAudioPlatform]。
class GatedAudioPlayer extends AudioPlayerPlatform {
  GatedAudioPlayer(super.id);

  final StreamController<PlaybackEventMessage> _events =
      StreamController<PlaybackEventMessage>.broadcast();

  /// 为真时每条 seek 挂起，等 [landNextSeek] / [failNextSeek]。
  bool holdSeeks = false;

  /// 收到的 seek 目标（毫秒），按到达顺序。
  final List<int> seeks = <int>[];

  final List<Completer<void>> _held = <Completer<void>>[];

  /// 挂起中的 seek 条数。
  int get heldSeeks => _held.length;

  ProcessingStateMessage state = ProcessingStateMessage.ready;
  int positionMs = 0;

  void emit({ProcessingStateMessage? state, int? positionMs}) {
    if (state != null) this.state = state;
    if (positionMs != null) this.positionMs = positionMs;
    if (_events.isClosed) return;
    _events.add(
      PlaybackEventMessage(
        processingState: this.state,
        updateTime: DateTime.now(),
        updatePosition: Duration(milliseconds: this.positionMs),
        bufferedPosition: Duration(milliseconds: this.positionMs),
        duration: const Duration(seconds: 100),
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ),
    );
  }

  /// 最早一条挂起的 seek 落地（它的 Future 正常完成）。
  void landNextSeek() => _held.removeAt(0).complete();

  /// 最早一条挂起的 seek 失败（它的 Future 抛错）。
  void failNextSeek() => _held
      .removeAt(0)
      .completeError(PlatformException(code: 'seek_failed', message: 'test'));

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    emit(positionMs: request.initialPosition?.inMilliseconds ?? 0);
    return LoadResponse(duration: const Duration(seconds: 100));
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    final int target = request.position?.inMilliseconds ?? 0;
    seeks.add(target);
    if (holdSeeks) {
      final Completer<void> gate = Completer<void>();
      _held.add(gate);
      await gate.future;
    }
    emit(positionMs: target);
    return SeekResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();

  @override
  Future<PlayResponse> play(PlayRequest request) async => PlayResponse();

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
    for (final Completer<void> gate in _held) {
      if (!gate.isCompleted) gate.complete();
    }
    _held.clear();
    if (!_events.isClosed) await _events.close();
    return DisposeResponse();
  }
}

/// 装上假平台（含 audio_session 的空 MethodChannel），测试结束还原。
GatedJustAudioPlatform installGatedJustAudioPlatform() {
  const MethodChannel audioSessionChannel = MethodChannel(
    'com.ryanheise.audio_session',
  );
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(audioSessionChannel, (_) async => null);
  final JustAudioPlatform previous = JustAudioPlatform.instance;
  final GatedJustAudioPlatform platform = GatedJustAudioPlatform();
  JustAudioPlatform.instance = platform;
  addTearDown(() {
    JustAudioPlatform.instance = previous;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, null);
  });
  return platform;
}

/// 每句 1 秒、首句从 0 开始的 cue。
AudioCue gatedTestCue(int startMs) => AudioCue()
  ..id = null
  ..bookKey = 'book'
  ..chapterHref = 'chapter'
  ..sentenceIndex = startMs ~/ 1000
  ..textFragmentId = 'cue-$startMs'
  ..text = 'cue $startMs'
  ..startMs = startMs
  ..endMs = startMs + 1000
  ..audioFileIndex = 0;

/// 载入一本单文件书并灌上 [cues]；平台经 [installGatedJustAudioPlatform] 装好。
/// 先起播再暂停把平台激活（just_audio 的空闲播放器在首次 play / load 前不建平台）。
Future<(AudiobookPlayerController, GatedAudioPlayer)> loadGatedController(
  GatedJustAudioPlatform platform,
  List<AudioCue> cues,
) async {
  final AudiobookPlayerController controller = AudiobookPlayerController();
  addTearDown(controller.dispose);
  final File audioFile = File(
    '${Directory.systemTemp.path}/fushi-gated-seek-${cues.length}.mp3',
  );
  if (!audioFile.existsSync()) audioFile.writeAsBytesSync(const <int>[0]);
  addTearDown(() {
    if (audioFile.existsSync()) audioFile.deleteSync();
  });
  await controller.load(
    audiobook: Audiobook()
      ..bookKey = 'book'
      ..audioPaths = const <String>[]
      ..audioRoot = null
      ..alignmentFormat = 'srt'
      ..alignmentPath = '',
    audioFiles: <File>[audioFile],
  );
  controller.setChapterCues(cues);
  // just_audio 的空闲播放器把 seek 交给占位平台，真平台在第一次 play / load 时才建：
  // 先起播再暂停，让平台建起来、`duration` 就绪（seekMs 的 duration 守卫）。
  await controller.play();
  await controller.pause();
  await Future<void>.delayed(const Duration(milliseconds: 10));
  final GatedAudioPlayer? player = platform.player;
  if (player == null) {
    throw StateError('just_audio did not create the platform player');
  }
  return (controller, player);
}
