import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import '../../helpers/best_known_position.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AudiobookPlayerController cue seek mapping', () {
    test(
      'returns null for an invalid audio file index instead of falling back to the start',
      () {
        final ms = AudiobookCueIndex.positionMsForCue(
          audioFileIndex: 3,
          startMs: 1250,
          audioFileCount: 1,
        );

        expect(ms, isNull);
      },
    );

    test('uses per-file cue positions for valid multi-file cues', () {
      final ms = AudiobookCueIndex.positionMsForCue(
        audioFileIndex: 1,
        startMs: 1250,
        audioFileCount: 2,
      );

      expect(ms, 1250);
    });

    test(
      'next cue prefers the tracked cue index over a stale player position',
      () {
        final List<AudioCue> cues = [
          _cue(0),
          _cue(1000),
          _cue(2000),
          _cue(3000),
        ];

        final int? nextIndex = AudiobookCueIndex.nextCueIndex(
          cues: cues,
          currentCueIndex: 2,
          positionMs: 0,
        );

        expect(nextIndex, 3);
      },
    );

    test(
      'prev cue: with a current cue jumps to the immediately previous one',
      () {
        final List<AudioCue> cues = [
          _cue(0),
          _cue(1000),
          _cue(2000),
          _cue(3000),
        ];

        final int? prev = AudiobookCueIndex.prevCueIndex(
          cues: cues,
          currentCueIndex: 2,
          currentCue: cues[2],
          positionMs: 2100,
        );

        expect(prev, 1);
      },
    );

    test('prev cue: at the first cue returns null (chapter boundary)', () {
      final List<AudioCue> cues = [_cue(0), _cue(1000)];

      final int? prev = AudiobookCueIndex.prevCueIndex(
        cues: cues,
        currentCueIndex: 0,
        currentCue: cues[0],
        positionMs: 100,
      );

      expect(prev, isNull);
    });

    test('prev cue: in a gap (no current cue) jumps to the last cue started '
        'before now', () {
      // _cue(n) spans [n, n+500]; position 1700 falls in the gap after cue 1
      // ([1000,1500]) and before cue 2 starts (2000), so "previous" is index 1.
      final List<AudioCue> cues = [_cue(0), _cue(1000), _cue(2000)];

      final int? prev = AudiobookCueIndex.prevCueIndex(
        cues: cues,
        currentCueIndex: -1,
        currentCue: null,
        positionMs: 1700,
      );

      expect(prev, 1);
    });

    test('prev cue: before the first cue starts jumps to the first cue', () {
      final List<AudioCue> cues = [_cue(1000), _cue(2000)];

      final int? prev = AudiobookCueIndex.prevCueIndex(
        cues: cues,
        currentCueIndex: -1,
        currentCue: null,
        positionMs: 200,
      );

      expect(prev, 0);
    });

    test('prev cue: empty cue list returns null', () {
      final int? prev = AudiobookCueIndex.prevCueIndex(
        cues: const <AudioCue>[],
        currentCueIndex: -1,
        currentCue: null,
        positionMs: 0,
      );

      expect(prev, isNull);
    });

    test('prev cue: a current cue absent from the list falls through to the '
        'position search', () {
      // currentCue is set but its fragmentId is not in cues and the tracked
      // index is stale (-1): the faithful fallthrough must use the position
      // search (→ index 1 at pos 1700), not a boundary/first-cue shortcut.
      final List<AudioCue> cues = [_cue(0), _cue(1000), _cue(2000)];
      final AudioCue orphan = _cue(9999); // fragmentId 'cue-9999' not in cues

      final int? prev = AudiobookCueIndex.prevCueIndex(
        cues: cues,
        currentCueIndex: -1,
        currentCue: orphan,
        positionMs: 1700,
      );

      expect(prev, 1);
    });

    // BUG-3791：「上一句」恒跳前一条，不因已播进当前句多久而改成回本句开头。
    test('prev cue: deep into a long current cue still goes back one', () {
      final List<AudioCue> cues = [_cue(0), _cue(10000), _cue(20000)];

      final int? prev = AudiobookCueIndex.prevCueIndex(
        cues: cues,
        currentCueIndex: 1,
        currentCue: cues[1],
        positionMs: 18000,
      );

      expect(prev, 0);
    });

    test('prev cue: in the silence after the current cue goes back one', () {
      // cue 1 spans [10000, 10500]; the highlight stays on it during the gap.
      final List<AudioCue> cues = [_cue(0), _cue(10000), _cue(20000)];

      final int? prev = AudiobookCueIndex.prevCueIndex(
        cues: cues,
        currentCueIndex: 1,
        currentCue: cues[1],
        positionMs: 15000,
      );

      expect(prev, 0);
    });

    test('prev cue: deep into the first cue is a chapter boundary', () {
      final List<AudioCue> cues = [_cue(0), _cue(10000)];

      final int? prev = AudiobookCueIndex.prevCueIndex(
        cues: cues,
        currentCueIndex: 0,
        currentCue: cues[0],
        positionMs: 5000,
      );

      expect(prev, isNull);
    });

    test('all-book cue lookup does not collapse duplicate selectors', () {
      final List<AudioCue> cues = [
        _cue(0, id: 1, fragmentId: ''),
        _cue(1000, id: 2, fragmentId: ''),
        _cue(2000, id: 3, fragmentId: ''),
      ];
      final AudioCue current = _cue(1000, id: 2, fragmentId: '');

      final int index = AudiobookCueIndex.allBookCueIndex(
        allBookCues: cues,
        currentCue: current,
      );

      expect(index, 1);
    });

    test('load does not wait for platform preload to finish', () async {
      final _HangingJustAudioPlatform platform = _installHangingAudioPlatform();

      final AudiobookPlayerController controller = AudiobookPlayerController();
      addTearDown(controller.dispose);
      final File audioFile = File(
        '${Directory.systemTemp.path}/fushi-audiobook-load-test.mp3',
      );
      if (!audioFile.existsSync()) {
        audioFile.writeAsBytesSync(const <int>[0]);
      }
      addTearDown(() {
        if (audioFile.existsSync()) audioFile.deleteSync();
      });

      await controller
          .load(audiobook: _audiobook(), audioFiles: <File>[audioFile])
          .timeout(const Duration(milliseconds: 200));

      expect(platform.player?.loadCalls ?? 0, 0);
    });

    test('multi-file load does not wait for duration probes', () async {
      final _HangingJustAudioPlatform platform = _installHangingAudioPlatform();

      final AudiobookPlayerController controller = AudiobookPlayerController();
      addTearDown(controller.dispose);
      final List<File> audioFiles = <File>[
        File('${Directory.systemTemp.path}/fushi-audiobook-load-test-1.mp3'),
        File('${Directory.systemTemp.path}/fushi-audiobook-load-test-2.mp3'),
      ];
      for (final File audioFile in audioFiles) {
        if (!audioFile.existsSync()) {
          audioFile.writeAsBytesSync(const <int>[0]);
        }
      }
      addTearDown(() {
        for (final File audioFile in audioFiles) {
          if (audioFile.existsSync()) audioFile.deleteSync();
        }
      });

      await controller
          .load(audiobook: _audiobook(), audioFiles: audioFiles)
          .timeout(const Duration(milliseconds: 200));

      expect(platform.player?.loadCalls ?? 0, 0);
    });

    test('冷载入有全书刻度时，手动输入时间可定位尚未解码的当前音轨', () async {
      _installHangingAudioPlatform();
      final AudiobookPlayerController controller = AudiobookPlayerController();
      addTearDown(controller.dispose);
      controller.setAllBookCues(<AudioCue>[_cue(11500)]);
      await controller.load(
        audiobook: _audiobook(),
        audioFiles: <File>[File('${Directory.systemTemp.path}/jump-cold.mp3')],
      );
      expect(controller.duration, Duration.zero);
      await controller.seekGlobalMs(6500);
      expect(bestKnownMs(controller.currentFilePosition), 6500);
    });

    // BUG-4966：开书后没按过播放，平台还没载入（preload:false），解码时长未知。拖进度
    // / 快进快退 / 系统媒体控件的 seek 不能被时长守卫丢掉，要记成激活落点，第一次
    // play 时作为 initialPosition 交给平台。
    group('平台载入前的 seek 保留到首次播放（BUG-4966）', () {
      Future<AudiobookPlayerController> coldLoad({
        bool withCues = false,
        int initialPositionMs = 0,
      }) async {
        final AudiobookPlayerController controller =
            AudiobookPlayerController();
        addTearDown(controller.dispose);
        if (withCues) {
          controller.setAllBookCues(<AudioCue>[_cue(0), _cue(60000)]);
        }
        await controller.load(
          audiobook: _audiobook(),
          audioFiles: <File>[
            File('${Directory.systemTemp.path}/bug-4966-cold.mp3'),
          ],
          initialPositionMs: initialPositionMs,
        );
        expect(controller.duration, Duration.zero);
        return controller;
      }

      Future<void> expectActivationAt(
        _HangingJustAudioPlatform platform,
        AudiobookPlayerController controller,
        int ms,
      ) async {
        expect(platform.player?.loadCalls ?? 0, 0);
        await controller.play();
        expect(
          platform.player!.loads.single.initialPosition,
          Duration(milliseconds: ms),
        );
      }

      test('无字幕整书拖进度条：落点留到首次播放', () async {
        final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
          ready: true,
        );
        final AudiobookPlayerController controller = await coldLoad();
        await controller.seekGlobalMs(1500);
        expect(bestKnownMs(controller.currentFilePosition), 1500);
        await expectActivationAt(platform, controller, 1500);
      });

      test('系统媒体控件 seekMs：落点留到首次播放', () async {
        final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
          ready: true,
        );
        final AudiobookPlayerController controller = await coldLoad(
          withCues: true,
        );
        await controller.seekMs(1200);
        expect(bestKnownMs(controller.currentFilePosition), 1200);
        await expectActivationAt(platform, controller, 1200);
      });

      for (final bool withCues in <bool>[false, true]) {
        test('快进快退从恢复点起算、不被夹成 0（${withCues ? "有" : "无"}字幕）', () async {
          final _HangingJustAudioPlatform platform =
              _installHangingAudioPlatform(ready: true);
          final AudiobookPlayerController controller = await coldLoad(
            withCues: withCues,
            initialPositionMs: 20000,
          );
          await controller.seekRelative(10);
          expect(bestKnownMs(controller.currentFilePosition), 30000);
          await controller.seekRelative(-5);
          expect(bestKnownMs(controller.currentFilePosition), 25000);
          await controller.seekRelative(-60);
          expect(bestKnownMs(controller.currentFilePosition), 0);
          await controller.seekRelative(1);
          expect(bestKnownMs(controller.currentFilePosition), 1000);
          await expectActivationAt(platform, controller, 1000);
        });
      }
    });

    test('skipToCue works before audio duration is known', () async {
      _installHangingAudioPlatform();

      final AudiobookPlayerController controller = AudiobookPlayerController();
      addTearDown(controller.dispose);
      final File audioFile = File(
        '${Directory.systemTemp.path}/fushi-audiobook-skip-test.mp3',
      );
      if (!audioFile.existsSync()) {
        audioFile.writeAsBytesSync(const <int>[0]);
      }
      addTearDown(() {
        if (audioFile.existsSync()) audioFile.deleteSync();
      });
      final AudioCue cue = _cue(1250);

      await controller.load(
        audiobook: _audiobook(),
        audioFiles: <File>[audioFile],
      );
      controller.setChapterCues(<AudioCue>[cue]);
      await controller.skipToCue(cue);

      expect(controller.currentCue, same(cue));
      expect(controller.currentCueIdx, 0);
    });

    for (final bool preview in <bool>[false, true]) {
      test('跨轨${preview ? "试听" : "跳句"}使用目标文件的时长，未解码时也不套用旧轨时长', () async {
        final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
          ready: true,
        );
        final AudiobookPlayerController controller =
            AudiobookPlayerController();
        addTearDown(controller.dispose);
        await controller.load(
          audiobook: _audiobook(),
          audioFiles: <File>[
            File('${Directory.systemTemp.path}/source-short.mp3'),
            File('${Directory.systemTemp.path}/source-long.mp3'),
          ],
        );
        await controller.play();
        await controller.pause();
        final AudioCue cue = _cue(45000)..audioFileIndex = 1;
        for (final bool known in <bool>[false, true]) {
          if (known) {
            await controller.restoreToFileOffset(fileIndex: 0, positionMs: 0);
          }
          expect(controller.duration, const Duration(seconds: 2));
          if (preview) {
            await controller.playCueOnce(cue);
            await controller.pause();
          } else {
            await controller.skipToCue(cue);
          }
          final SeekRequest request = platform.player!.seeks.last;
          expect(request.index, 1);
          expect(request.position, const Duration(seconds: 45));
        }
      });
    }

    test('末句试听越过轨尾时退出同步事件分发再暂停并回位一次', () async {
      final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
        ready: true,
      );
      final AudiobookPlayerController controller = AudiobookPlayerController();
      addTearDown(controller.dispose);
      await controller.load(
        audiobook: _audiobook(),
        audioFiles: <File>[
          File('${Directory.systemTemp.path}/source-short.mp3'),
          File('${Directory.systemTemp.path}/source-long.mp3'),
        ],
      );
      await controller.play();
      await controller.pause();
      await controller.restoreToFileOffset(fileIndex: 0, positionMs: 400);
      await controller.playCueOnce(_cue(1000)..endMs = 2300);
      await Future<void>.delayed(Duration.zero);
      expect(controller.isPlaying, isTrue);
      final _HangingAudioPlayer player = platform.player!;
      final int before = player.seeks.length;
      player.emitPosition(1, Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(controller.isPlaying, isFalse);
      expect(controller.coordinator.cueOncePreview, isNull);
      final SeekRequest back = player.seeks.skip(before).single;
      expect(back.index, 0);
      expect(back.position, const Duration(milliseconds: 400));
    });

    test(
      'source restoration uses the target file and original offset without delay or old-file clamp',
      () async {
        final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
          ready: true,
        );
        final AudiobookPlayerController controller =
            AudiobookPlayerController();
        addTearDown(controller.dispose);
        await controller.load(
          audiobook: _audiobook(),
          audioFiles: <File>[
            File('${Directory.systemTemp.path}/source-short.mp3'),
            File('${Directory.systemTemp.path}/source-long.mp3'),
          ],
          initialDelayMs: 900,
        );
        await controller.play();
        await controller.pause();
        expect(controller.duration, const Duration(seconds: 2));
        await controller.restoreToFileOffset(fileIndex: 1, positionMs: 45000);
        final SeekRequest seek = platform.player!.seeks.last;
        expect(seek.index, 1);
        expect(seek.position, const Duration(seconds: 45));
        // 平台的 seek 已返回 = 已落地：没有在途记录。
        expect(controller.pendingSeekKindForTesting, isNull);
        final int calls = platform.player!.seeks.length;
        await expectLater(
          controller.restoreToFileOffset(fileIndex: 0, positionMs: 3000),
          throwsA(isA<AudiobookLocatorOutOfRange>()),
        );
        expect(platform.player!.seeks.length, calls);
      },
    );

    test(
      'source restoration rejects invalid file indices and negative offsets',
      () async {
        _installHangingAudioPlatform();
        final AudiobookPlayerController controller =
            AudiobookPlayerController();
        addTearDown(controller.dispose);
        await controller.load(
          audiobook: _audiobook(),
          audioFiles: <File>[
            File('${Directory.systemTemp.path}/source-only.mp3'),
          ],
        );
        await expectLater(
          controller.restoreToFileOffset(fileIndex: -1, positionMs: 0),
          throwsA(isA<AudiobookLocatorOutOfRange>()),
        );
        await expectLater(
          controller.restoreToFileOffset(fileIndex: 1, positionMs: 0),
          throwsA(isA<AudiobookLocatorOutOfRange>()),
        );
        await expectLater(
          controller.restoreToFileOffset(fileIndex: 0, positionMs: -1),
          throwsA(isA<AudiobookLocatorOutOfRange>()),
        );
        expect(controller.pendingSeekKindForTesting, isNull);
        await controller.restoreToFileOffset(fileIndex: 0, positionMs: 55000);
        expect(
          bestKnownMs(controller.currentFilePosition)!,
          55000,
          reason:
              'unknown duration must not clamp an original file offset to zero',
        );
        // 平台的 seek 已返回 = 已落地：没有在途记录。
        expect(controller.pendingSeekKindForTesting, isNull);
      },
    );
  });

  // BUG-4259（反馈 G5xYgLcp4p）：音画同步偏移 delayMs 定义 cue 在音频里真实出现于
  // `startMs + delayMs`（tick 侧 `effectiveMs = pos - delayMs` 的逆变换）。点句跳转、
  // 单句试听的起止点、按位置查上/下一句都必须在同一时基里换算，否则设了偏移后
  // 高亮对得上、点句却落在偏移前的位置。
  group('cue navigation honours the A/V sync offset (BUG-4259)', () {
    test('cue -> audio position mapping adds the offset and clamps at 0', () {
      expect(
        AudiobookCueIndex.positionMsForCue(
          audioFileIndex: 0,
          startMs: 1250,
          audioFileCount: 1,
          delayMs: 800,
        ),
        2050,
      );
      expect(
        AudiobookCueIndex.positionMsForCue(
          audioFileIndex: 0,
          startMs: 1250,
          audioFileCount: 1,
          delayMs: -2000,
        ),
        0,
      );
    });

    test('skipToCue seeks to startMs + positive delay', () async {
      final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
        ready: true,
      );
      final AudiobookPlayerController controller = await _loadWithDelay(800);
      final AudioCue cue = _cue(500);
      controller.setChapterCues(<AudioCue>[cue]);

      await controller.skipToCue(cue);

      expect(
        platform.player!.seeks.last.position,
        const Duration(milliseconds: 1300),
      );
      expect(controller.currentCue, same(cue));
    });

    test('skipToCue seeks to startMs + negative delay', () async {
      final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
        ready: true,
      );
      final AudiobookPlayerController controller = await _loadWithDelay(-400);
      final AudioCue cue = _cue(1000);
      controller.setChapterCues(<AudioCue>[cue]);

      await controller.skipToCue(cue);

      expect(
        platform.player!.seeks.last.position,
        const Duration(milliseconds: 600),
      );
    });

    test('playCueOnce starts and stops in the shifted audio window', () async {
      final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
        ready: true,
      );
      final AudiobookPlayerController controller = await _loadWithDelay(800);
      final AudioCue cue = _cue(500); // cue time [500, 1000]
      controller.setChapterCues(<AudioCue>[cue]);

      await controller.playCueOnce(cue);

      expect(
        platform.player!.seeks.last.position,
        const Duration(milliseconds: 1300),
      );
      expect(controller.coordinator.cueOncePreview?.stopAtMs, 1800);
    });

    test('skipToPrevCue in a gap resolves the position in cue time', () async {
      final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
        ready: true,
      );
      final AudiobookPlayerController controller = await _loadWithDelay(800);
      // cue time: [0,500] gap [1000,1500]. Audio 1500 - delay 800 = cue time 700,
      // i.e. the gap after cue 0 — "previous" is cue 0 (audio 800), not cue 1.
      final List<AudioCue> cues = <AudioCue>[_cue(0), _cue(1000)];
      controller.setChapterCues(cues);
      await controller.restoreToFileOffset(fileIndex: 0, positionMs: 1500);
      expect(controller.currentCue, isNull);

      await controller.skipToPrevCue();

      expect(
        platform.player!.seeks.last.position,
        const Duration(milliseconds: 800),
      );
      expect(controller.currentCue, same(cues[0]));
    });

    test(
      'skipToNextCue with no current cue resolves the position in cue time',
      () async {
        final _HangingJustAudioPlatform platform = _installHangingAudioPlatform(
          ready: true,
        );
        final AudiobookPlayerController controller = await _loadWithDelay(800);
        // cue time: [0,500] [1000,1500]. Audio 1100 - delay 800 = cue time 300,
        // inside cue 0 — "next" is cue 1 (audio 1800). Raw 1100 would sit inside
        // cue 1 and jump past it to the chapter boundary.
        final List<AudioCue> cues = <AudioCue>[_cue(0), _cue(1000)];
        controller.setChapterCues(cues);
        await controller.restoreToFileOffset(fileIndex: 0, positionMs: 1100);
        expect(controller.currentCue, isNull);

        await controller.skipToNextCue();

        expect(
          platform.player!.seeks.last.position,
          const Duration(milliseconds: 1800),
        );
        expect(controller.currentCue, same(cues[1]));
      },
    );
  });
}

Future<AudiobookPlayerController> _loadWithDelay(int delayMs) async {
  final AudiobookPlayerController controller = AudiobookPlayerController();
  addTearDown(controller.dispose);
  await controller.load(
    audiobook: _audiobook(),
    audioFiles: <File>[
      File('${Directory.systemTemp.path}/fushi-delay-seek-test.mp3'),
    ],
    initialDelayMs: delayMs,
  );
  await controller.play();
  await controller.pause();
  return controller;
}

AudioCue _cue(int startMs, {int? id, String? fragmentId}) {
  return AudioCue()
    ..id = id
    ..bookKey = 'book'
    ..chapterHref = 'chapter'
    ..sentenceIndex = startMs ~/ 1000
    ..textFragmentId = fragmentId ?? 'cue-$startMs'
    ..text = 'cue $startMs'
    ..startMs = startMs
    ..endMs = startMs + 500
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

_HangingJustAudioPlatform _installHangingAudioPlatform({bool ready = false}) {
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
  final _HangingJustAudioPlatform platform = _HangingJustAudioPlatform(
    ready: ready,
  );
  JustAudioPlatform.instance = platform;
  addTearDown(() {
    JustAudioPlatform.instance = previousPlatform;
  });
  return platform;
}

class _HangingJustAudioPlatform extends JustAudioPlatform {
  _HangingJustAudioPlatform({this.ready = false});
  final bool ready;
  _HangingAudioPlayer? player;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    player = _HangingAudioPlayer(request.id, ready: ready);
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

class _HangingAudioPlayer extends AudioPlayerPlatform {
  _HangingAudioPlayer(super.id, {this.ready = false});
  final bool ready;
  final List<SeekRequest> seeks = <SeekRequest>[];

  void emitPosition(int index, Duration position) {
    _events.add(
      PlaybackEventMessage(
        processingState: ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: position,
        bufferedPosition: position,
        duration: Duration(seconds: index == 0 ? 2 : 120),
        icyMetadata: null,
        currentIndex: index,
        androidAudioSessionId: null,
      ),
    );
  }

  final StreamController<PlaybackEventMessage> _events =
      StreamController<PlaybackEventMessage>.broadcast();
  int loadCalls = 0;
  final List<LoadRequest> loads = <LoadRequest>[];

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) {
    loadCalls++;
    loads.add(request);
    if (ready) {
      emitPosition(
        request.initialIndex ?? 0,
        request.initialPosition ?? Duration.zero,
      );
      return Future<LoadResponse>.value(
        LoadResponse(duration: const Duration(seconds: 2)),
      );
    }
    return Completer<LoadResponse>().future;
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    return PauseResponse();
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    return PlayResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    seeks.add(request);
    if (ready) {
      emitPosition(request.index ?? 0, request.position ?? Duration.zero);
    }
    return SeekResponse();
  }

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
    SetAndroidAudioAttributesRequest request,
  ) async {
    return SetAndroidAudioAttributesResponse();
  }

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
  setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async {
    return SetAutomaticallyWaitsToMinimizeStallingResponse();
  }

  @override
  Future<SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse>
  setCanUseNetworkResourcesForLiveStreamingWhilePaused(
    SetCanUseNetworkResourcesForLiveStreamingWhilePausedRequest request,
  ) async {
    return SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse();
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    return SetLoopModeResponse();
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async {
    return SetPitchResponse();
  }

  @override
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(
    SetPreferredPeakBitRateRequest request,
  ) async {
    return SetPreferredPeakBitRateResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async {
    return SetShuffleModeResponse();
  }

  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async {
    return SetShuffleOrderResponse();
  }

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async {
    return SetSkipSilenceResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async {
    return SetSpeedResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    return SetVolumeResponse();
  }

  @override
  Future<SetWebCrossOriginResponse> setWebCrossOrigin(
    SetWebCrossOriginRequest request,
  ) async {
    return SetWebCrossOriginResponse();
  }

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    await _events.close();
    return DisposeResponse();
  }
}
