import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/video/seek_tracker.dart' show SeekKind;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import 'support/gated_just_audio_platform.dart';

/// BUG-903：有声书暂停态下点某句（skipToCue）后用户拖进度条 / 快进（seekMs），
/// 旧实现的抑制窗「位置到达旧目标才放行」不复位，cue/高亮卡在旧句直到到达旧目标。
///
/// 现在抑制窗就是 SeekTracker 的在途记录（BUG-5630）：只活到平台回报落地；新的
/// seek 登记新记录即顶替旧记录。没有「位置到目标」的放行判据，也就没有卡住的形状。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('manual seek supersedes an in-flight explicit seek (BUG-903)', () {
    late GatedJustAudioPlatform platform;
    setUp(() => platform = installGatedJustAudioPlatform());

    test('跳句在途时拖进度：新 seek 顶替旧 seek，落地后 tick 跟随新位置', () async {
      final (
        AudiobookPlayerController c,
        GatedAudioPlayer player,
      ) = await loadGatedController(platform, <AudioCue>[
        gatedTestCue(0),
        gatedTestCue(1000),
        gatedTestCue(2000),
      ]);
      player.holdSeeks = true;
      final Future<void> skip = c.skipToCue(c.chapterCuesSnapshot[2]);
      await Future<void>.delayed(Duration.zero);
      expect(c.pendingSeekKindForTesting, SeekKind.cue);

      final Future<void> drag = c.seekMs(1000);
      await Future<void>.delayed(Duration.zero);
      expect(c.pendingSeekKindForTesting, SeekKind.plain);

      // 旧的跳句先回执：已被顶替，不收场新的那条。
      player.landNextSeek();
      await skip;
      expect(c.pendingSeekKindForTesting, SeekKind.plain);

      player.landNextSeek();
      await drag;
      expect(c.pendingSeekKindForTesting, isNull);
      c.debugUpdateCueForPosition(1000);
      expect(c.currentCue?.startMs, 1000);
    });

    test('手动翻页不动音频，也不收掉在途 seek；平台落地后照常跟随', () async {
      final (
        AudiobookPlayerController c,
        GatedAudioPlayer player,
      ) = await loadGatedController(platform, <AudioCue>[
        gatedTestCue(0),
        gatedTestCue(1000),
        gatedTestCue(2000),
      ]);
      player.holdSeeks = true;
      final Future<void> skip = c.skipToCue(c.chapterCuesSnapshot[2]);
      await Future<void>.delayed(Duration.zero);

      c.noteManualReaderNavigation();
      expect(c.pendingSeekKindForTesting, SeekKind.cue);

      player.landNextSeek();
      await skip;
      expect(c.pendingSeekKindForTesting, isNull);
      c.debugUpdateCueForPosition(2100);
      expect(c.currentCue?.startMs, 2000);
    });
  });

  // 歌词模式「弹出停留」的连续播放判据只认控制器登记的跳转序号
  // （playbackJumpSerial），不再拿墙钟与音频进度的差值去猜。
  group('playbackJumpSerial registers every non-continuous position move', () {
    test(
      'seekMs / seekRelative / seekGlobalMs / skipToCue 各加一，自然 tick 不加',
      () async {
        final AudiobookPlayerController controller = await _loadController(
          <AudioCue>[_cue(0), _cue(1000), _cue(2000)],
        );
        int serial = controller.playbackJumpSerial;
        // 序号的契约是「两次观测之间变没变」（`isContinuousLyricsPlayback`），不是
        // 精确计数：手动 seek 在意图处（onManualSeek）与下发处（onSeekIssued）各登记
        // 一次。这里的播放器从没载入过平台，BUG-4966 之前这些手动 seek 被时长守卫丢掉、
        // 只剩意图那一次，旧断言的「恰好 +1」靠的正是那个 bug。
        void expectJumped(String reason) {
          expect(
            controller.playbackJumpSerial,
            greaterThan(serial),
            reason: reason,
          );
          serial = controller.playbackJumpSerial;
        }

        controller.debugUpdateCueForPosition(1000);
        controller.debugUpdateCueForPosition(1500);
        expect(controller.playbackJumpSerial, serial, reason: '顺着播的 tick 不是跳转');

        await controller.skipToCue(
          controller.chapterCuesSnapshot[2],
          revealReader: true,
        );
        expectJumped('显式跳句');

        await controller.seekMs(2500);
        expectJumped('拖进度条');

        await controller.seekRelative(-1);
        expectJumped('±10 秒步进');

        await controller.seekGlobalMs(500);
        expectJumped('整书进度条');

        controller.debugUpdateCueForPosition(600);
        expect(controller.playbackJumpSerial, serial, reason: '跳转后顺着播仍不是跳转');

        controller.dispose();
      },
    );
  });
}

Future<AudiobookPlayerController> _loadController(List<AudioCue> cues) async {
  _installFakeAudioPlatform();
  final AudiobookPlayerController controller = AudiobookPlayerController();
  final File audioFile = File(
    '${Directory.systemTemp.path}/fushi-manual-seek-${cues.length}.mp3',
  );
  if (!audioFile.existsSync()) {
    audioFile.writeAsBytesSync(const <int>[0]);
  }
  addTearDown(() {
    if (audioFile.existsSync()) audioFile.deleteSync();
  });
  await controller.load(audiobook: _audiobook(), audioFiles: <File>[audioFile]);
  controller.setChapterCues(cues);
  return controller;
}

AudioCue _cue(int startMs) {
  return AudioCue()
    ..id = null
    ..bookKey = 'book'
    ..chapterHref = 'chapter'
    ..sentenceIndex = startMs ~/ 1000
    ..textFragmentId = 'cue-$startMs'
    ..text = 'cue $startMs'
    ..startMs = startMs
    ..endMs = startMs + 1000
    ..audioFileIndex = 0;
}

Audiobook _audiobook() {
  return Audiobook()
    ..bookKey = 'book'
    ..audioPaths = const <String>[]
    ..audioRoot = null
    ..alignmentFormat = 'srt'
    ..alignmentPath = '';
}

void _installFakeAudioPlatform() {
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
  final _FakeJustAudioPlatform platform = _FakeJustAudioPlatform();
  JustAudioPlatform.instance = platform;
  addTearDown(() {
    JustAudioPlatform.instance = previousPlatform;
  });
}

/// seek/load 时吐出带 duration 的事件，让 `_player.duration` 就绪、seekMs 能通过
/// duration 守卫真正下发 seek（暂停态，playing 恒为 false）。
class _FakeJustAudioPlatform extends JustAudioPlatform {
  _FakeAudioPlayer? player;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    player = _FakeAudioPlayer(request.id);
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
  _FakeAudioPlayer(super.id);

  final StreamController<PlaybackEventMessage> _events =
      StreamController<PlaybackEventMessage>.broadcast();

  void _emit(int ms) {
    _events.add(
      PlaybackEventMessage(
        processingState: ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: Duration(milliseconds: ms),
        bufferedPosition: Duration(milliseconds: ms),
        duration: const Duration(seconds: 100),
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ),
    );
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _emit(request.initialPosition?.inMilliseconds ?? 0);
    return LoadResponse(duration: const Duration(seconds: 100));
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();

  @override
  Future<PlayResponse> play(PlayRequest request) async => PlayResponse();

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _emit(request.position?.inMilliseconds ?? 0);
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
