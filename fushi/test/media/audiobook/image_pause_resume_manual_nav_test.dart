import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// BUG-890：开着「跟随音频」+「图片等待」阅读有声书，朗读跨过插图时图片等待自动
/// 暂停几秒。用户在这几秒窗口内手动向前翻页（想预读 / 跨过あとがき的插图章），
/// 图片等待到点自动恢复播放时，旧逻辑无条件 `snapReaderToAudio()`——清掉手动导航
/// 护栏并带 bypass 跨章，把 reader 强行拽回音频所在章，吃掉用户手动翻到的位置。
///
/// 修复：「窗口内用户是否手动翻走」是插图停留阶段的一部分
/// （[InlineImageDwell.readerMovedAway]），到点恢复时据此决定拽不拽回；跟随只在播放
/// 推进到下一句时经手动导航护栏自然接管。阶段转移的完整表在
/// `packages/fushi_audio/test/audiobook/playback_coordinator_test.dart`「插图停留」组。
void main() {
  group('BUG-890 图片等待自动恢复的对齐决策（状态机）', () {
    test('窗口内未手动翻页 → 恢复时仍把正文拉回音频句', () {
      final _Rig rig = _Rig();
      rig.coord.onImageDwellTimerFired(1);
      expect(rig.holds.resumes, 1);
      expect(rig.commands, const <PlaybackCommand>[
        NotifyCueListeners(ForceReveal()),
      ]);
    });

    test('窗口内手动翻页离开插图那句 → 恢复时只恢复播放，不拽回', () {
      final _Rig rig = _Rig();
      rig.coord.noteManualReaderNavigation();
      rig.coord.onImageDwellTimerFired(1);
      expect(rig.holds.resumes, 1);
      expect(rig.commands, isEmpty);
      expect(rig.coord.ownership, isA<UserHoldsReaderOnCue>());
    });

    test('新一轮停留不继承上一轮「手动翻走」', () {
      final _Rig rig = _Rig();
      rig.coord.noteManualReaderNavigation();
      rig.facts.playing = true;
      rig.coord.onInlineImageReached(dwellSeconds: 5);
      expect(
        rig.coord.imageDwell,
        isA<InlineImageDwell>().having(
          (InlineImageDwell d) => d.readerMovedAway,
          'readerMovedAway',
          isFalse,
        ),
      );
    });
  });

  test('控制器把手动导航原样交给状态机（窗口内翻页只记在停留阶段里）', () {
    final String source = File(
      'lib/src/media/audiobook/audiobook_controller.dart',
    ).readAsStringSync();
    expect(
      source,
      contains(
        'void noteManualReaderNavigation() => _coord.noteManualReaderNavigation();',
      ),
    );
    expect(source, isNot(contains('_readerMovedDuringImagePause')));
  });
}

/// 播到第 2 句时遇到同 DOM 插图（5 秒），按住账已暂停主播放器。
class _Rig {
  _Rig() {
    coord = AudiobookPlaybackCoordinator(
      facts: facts,
      holds: holds,
      execute: commands.add,
    );
    final List<AudioCue> cues = <AudioCue>[_cue(0), _cue(1000), _cue(2000)];
    coord.setAllBookCues(cues);
    coord.setChapterCues(cues);
    facts.playing = true;
    facts.positionMs = 1000;
    coord.tick(1000);
    coord.onInlineImageReached(dwellSeconds: 5);
    commands.clear();
  }

  final _Facts facts = _Facts();
  late final _Holds holds = _Holds(facts);
  final List<PlaybackCommand> commands = <PlaybackCommand>[];
  late final AudiobookPlaybackCoordinator coord;
}

class _Facts implements AudiobookPlayerFacts {
  @override
  bool playing = false;
  @override
  int fileIndex = 0;
  @override
  int positionMs = 0;
  @override
  AudioSeekInFlight? seekInFlight;
  @override
  double speed = 1.0;
  @override
  int delayMs = 0;
  @override
  bool followAudio = true;
  @override
  int readerSection = 5;
}

/// 只有插图停留一个来源的按住账替身（结账规则同 app 的 `PlaybackHoldSet`）。
class _Holds implements AudiobookMainPlayerHolds {
  _Holds(this._facts);

  final _Facts _facts;
  final Set<AudiobookHoldReason> _held = <AudiobookHoldReason>{};
  bool _owed = false;
  int resumes = 0;

  @override
  bool acquire(AudiobookHoldReason reason) {
    _held.add(reason);
    if (!_facts.playing) return false;
    _owed = true;
    _facts.playing = false;
    return true;
  }

  @override
  bool release(AudiobookHoldReason reason, {bool resume = true}) {
    _held.remove(reason);
    if (_held.isNotEmpty) return false;
    final bool owed = _owed;
    _owed = false;
    if (!owed || !resume) return false;
    _facts.playing = true;
    resumes++;
    return true;
  }

  @override
  bool deferResumeWhileHeld() {
    if (_held.isEmpty) return false;
    _owed = true;
    return true;
  }

  @override
  void surrender() => _owed = false;

  @override
  void clear() {
    _held.clear();
    _owed = false;
  }
}

AudioCue _cue(int startMs) {
  return AudioCue()
    ..id = null
    ..bookKey = 'book'
    ..chapterHref = 'chapter-5'
    ..sentenceIndex = startMs ~/ 1000
    ..textFragmentId = SubtitleRematchCodec.encodeHit(
      sectionIndex: 5,
      normCharStart: startMs ~/ 100,
      normCharEnd: startMs ~/ 100 + 5,
    )
    ..text = 'cue $startMs'
    ..startMs = startMs
    ..endMs = startMs + 1000
    ..audioFileIndex = 0;
}
