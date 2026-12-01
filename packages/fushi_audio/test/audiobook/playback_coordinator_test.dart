import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:test/test.dart';

/// 有声书播放协调状态机（[AudiobookPlaybackCoordinator]）的表驱动测试。
///
/// 每一行 = 一个起始局面（arrange）+ 一个事件（act）+ 期望的命令序列与阶段。行里的
/// 局面与事件来自控制器原先散在旗标上的判定和它们各自的回归用例（BUG 号写在行名里），
/// 现在都收敛成阶段转移；漏掉的转移会在这里红，而不是在真机上「三段跳 / 回弹 / 卡死」。
void main() {
  group('位置阶段 × 位置 tick', () {
    for (final _Case c in <_Case>[
      _Case(
        'BUG-061 显式 seek 在途：播放器仍在旧文件 → 抑制，不推进不落库',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginExplicitSeek(1, 1000, targetCue: h.cues[3]);
          h.facts.fileIndex = 0;
        },
        act: (_H h) => h.coord.tick(2500),
        commands: const <PlaybackCommand>[],
        position: isA<ExplicitSeekPending>(),
      ),
      _Case(
        'BUG-061 显式 seek 落定：切到目标文件且位置到达 → 平稳，按新位置推进',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginExplicitSeek(1, 1000);
          h.facts.fileIndex = 1;
        },
        act: (_H h) => h.coord.tick(1000),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        position: isA<PositionSettled>(),
        currentCue: 4,
      ),
      _Case(
        'BUG-112 暂停中显式 seek：位置已在目标附近也不落定（瞬态旧位置）',
        arrange: (_H h) {
          h.playing = false;
          h.coord.beginExplicitSeek(0, 1000);
        },
        act: (_H h) => h.coord.tick(1900),
        commands: const <PlaybackCommand>[],
        position: isA<ExplicitSeekPending>(),
      ),
      _Case(
        'BUG-3798 平台 seek 未返回：位置已到目标也不算落定',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginExplicitSeek(0, 1000);
          h.coord.platformSeekIssued();
        },
        act: (_H h) => h.coord.tick(1000),
        commands: const <PlaybackCommand>[],
        position: isA<ExplicitSeekPending>(),
      ),
      _Case(
        'BUG-3496 激活落点：平台仍在 loading → 瞬态，对外位置报落点',
        arrange: (_H h) {
          h.facts.positionMs = 5000;
          h.coord.armActivationRestore(platformIdleWithSource: true);
          h.facts
            ..positionMs = 0
            ..platformLoading = true;
        },
        act: (_H h) => h.coord.tick(0),
        commands: const <PlaybackCommand>[],
        position: isA<ActivationRestorePending>(),
        check: (_H h) => expect(h.coord.effectivePosition.positionMs, 5000),
      ),
      _Case(
        'BUG-3496 激活落点到达但还没真播出去 → 照常处理、挡板保留',
        arrange: (_H h) {
          h.facts.positionMs = 1000;
          h.coord.armActivationRestore(platformIdleWithSource: true);
          h.facts.durationMs = 60000;
        },
        act: (_H h) => h.coord.tick(1200),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        position: isA<ActivationRestorePending>(),
        currentCue: 1,
      ),
      _Case(
        'BUG-3496 激活落点后真播出 1 秒 → 解除挡板',
        arrange: (_H h) {
          h.facts.positionMs = 1000;
          h.coord.armActivationRestore(platformIdleWithSource: true);
          h.facts.durationMs = 60000;
        },
        act: (_H h) => h.coord.tick(2100),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        position: isA<PositionSettled>(),
        currentCue: 2,
      ),
      _Case(
        'HBK-AUDIT-036 激活落点超出文件真实时长 → 不可达，解除',
        arrange: (_H h) {
          h.facts.positionMs = 90000;
          h.coord.armActivationRestore(platformIdleWithSource: true);
          h.facts.durationMs = 60000;
        },
        act: (_H h) => h.coord.tick(60000),
        // 越过末句：正文高亮保持，显示句换到末句。
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          FireDisplayCueChanged(),
        ],
        position: isA<PositionSettled>(),
      ),
      _Case(
        '单句试听：播到停止点 → 暂停、回原位、通知',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginCueOnce(
            stopAtMs: 2000,
            returnTo: (fileIndex: 0, positionMs: 700),
          );
        },
        act: (_H h) => h.coord.tick(2000),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          PauseMainPlayer(),
          SeekMainPlayer(fileIndex: 0, positionMs: 700),
          NotifyCueListeners(),
        ],
        position: isA<PositionSettled>(),
        check: (_H h) {
          expect(h.coord.cueOncePreview, isNull);
          expect(h.coord.playbackJumpSerial, 1);
        },
      ),
    ]) {
      test(c.name, () => c.run());
    }
  });

  group('平台 seek 窗口', () {
    for (final _Case c in <_Case>[
      _Case(
        '旧操作的回执不关新操作的窗口',
        arrange: (_H h) {
          h.coord.beginExplicitSeek(0, 1000);
          h.stash = h.coord.platformSeekIssued();
          h.coord.beginExplicitSeek(0, 2000);
          h.coord.platformSeekIssued();
        },
        act: (_H h) => h.coord.platformSeekReturned(h.stash),
        commands: const <PlaybackCommand>[],
        position: isA<ExplicitSeekPending>(),
        check: (_H h) => expect(h.coord.platformSeekPending, isTrue),
      ),
      _Case(
        'BUG-903 手动导航取代显式 seek：tick 放行，但平台窗口保留到回执',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginExplicitSeek(1, 1000);
          h.stash = h.coord.platformSeekIssued();
        },
        act: (_H h) => h.coord.noteManualReaderNavigation(),
        commands: const <PlaybackCommand>[],
        position: isA<SupersededSeekAwaitingPlatform>(),
        check: (_H h) {
          h.coord.platformSeekReturned(h.stash);
          expect(h.coord.positionPhase, isA<PositionSettled>());
        },
      ),
      _Case(
        'BUG-903 手动拖进度：显式 seek 连平台窗口一起作废，登记跳转',
        arrange: (_H h) {
          h.coord.beginExplicitSeek(1, 1000);
          h.coord.platformSeekIssued();
        },
        act: (_H h) => h.coord.onManualSeek(),
        commands: const <PlaybackCommand>[],
        position: isA<PositionSettled>(),
        check: (_H h) => expect(h.coord.playbackJumpSerial, 2),
      ),
      _Case(
        '播完 / 出错 / 停止：放弃无回执的 seek，激活落点不受影响',
        arrange: (_H h) {
          h.facts.positionMs = 4000;
          h.coord.armActivationRestore(platformIdleWithSource: true);
        },
        act: (_H h) => h.coord.abandonUnansweredSeek(),
        commands: const <PlaybackCommand>[],
        position: isA<ActivationRestorePending>(),
      ),
      _Case(
        '空闲播放器上的显式 seek 在首次激活时由激活落点接管同一落点',
        arrange: (_H h) {
          h.coord.beginExplicitSeek(1, 1500);
          h.facts.fileIndex = 0;
        },
        act: (_H h) =>
            h.coord.armActivationRestore(platformIdleWithSource: true),
        commands: const <PlaybackCommand>[],
        position: isA<ActivationRestorePending>(),
        check: (_H h) =>
            expect(h.coord.effectivePosition, (fileIndex: 1, positionMs: 1500)),
      ),
      _Case(
        'BUG-3798 平台 seek 在途时换 cue 列表：保住当前句、只重映射下标',
        arrange: (_H h) {
          h.coord.beginExplicitSeek(1, 0, targetCue: h.cues[3]);
          h.coord.platformSeekIssued();
          h.stash = h.coord.currentCueIndex;
        },
        act: (_H h) => h.coord.setChapterCues(h.cues.reversed.toList()),
        commands: const <PlaybackCommand>[],
        position: isA<ExplicitSeekPending>(),
        currentCue: 0,
      ),
    ]) {
      test(c.name, () => c.run());
    }
  });

  group('正文跨章', () {
    for (final _Case c in <_Case>[
      _Case(
        '跟随播放换到别章的句 → 请求跨章，进入跨章在飞',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
        },
        act: (_H h) => h.coord.tick(h.globalMs(file: 1, ms: 0)),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          RequestCrossChapter(9),
          NotifyCueListeners(),
        ],
        section: isA<CrossChapterPending>(),
        currentCue: 3,
      ),
      _Case(
        'BUG-069 没按过播放：换句不跨章',
        arrange: (_H h) => h.playing = true,
        act: (_H h) => h.coord.tick(h.globalMs(file: 1, ms: 0)),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        section: isA<ReaderSectionSettled>(),
        currentCue: 3,
      ),
      _Case(
        '跨章在飞：后续 tick 只推进歌词播放句，不重复请求',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.facts.fileIndex = 1;
          h.coord.tick(0);
          h.commands.clear();
        },
        act: (_H h) => h.coord.tick(1000),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        section: isA<CrossChapterPending>(),
        currentCue: 3,
      ),
      _Case(
        '落地回执：放守卫，按位置重算并强制通知',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.facts.fileIndex = 1;
          h.coord.tick(0);
          h.readerSection = 9;
          h.commands.clear();
        },
        act: (_H h) => h.coord.notifySectionRestoreCompleted(success: true),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        section: isA<ReaderSectionSettled>(),
      ),
      _Case(
        'TODO-1037 图片章停留序列在途：中间章回执不放守卫、不重算',
        arrange: (_H h) {
          h.coord.setImageChapterSequenceActive(true);
          h.coord.holdChapterTransition();
        },
        act: (_H h) {
          h.coord.notifySectionRestoreCompleted(success: true);
          h.coord.abortChapterTransition();
        },
        commands: const <PlaybackCommand>[],
        section: isA<CrossChapterPending>(),
      ),
      _Case(
        'BUG-2529 导航中止：守卫解除，tick 恢复推进',
        arrange: (_H h) => h.coord.holdChapterTransition(),
        act: (_H h) => h.coord.abortChapterTransition(),
        commands: const <PlaybackCommand>[],
        section: isA<ReaderSectionSettled>(),
      ),
      _Case(
        'BUG-3798 跨章在飞时跳句：不并发第二次跨章，落地回执补判一次',
        arrange: (_H h) {
          h.readerSection = 9;
          h.coord.holdChapterTransition();
          h.coord.beginSkipToCue(h.cues[1], callerPositionsReader: false);
          h.coord.beginExplicitSeek(0, 1000, targetCue: h.cues[1]);
          h.stash = h.coord.platformSeekIssued();
          h.coord.platformSeekReturned(h.stash);
          h.coord.landSkipToCue(
            h.cues[1],
            revealReader: false,
            callerPositionsReader: false,
          );
          h.coord.onPlayRequested();
          h.facts.positionMs = 1000;
        },
        act: (_H h) => h.coord.notifySectionRestoreCompleted(success: true),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
          RequestCrossChapter(5),
        ],
        section: isA<CrossChapterPending>(),
      ),
      _Case(
        'BUG-3798 面板组合操作：跳句发出前不按旧位置跨章',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.coord.holdCrossChapterUntilCallerSeek();
        },
        act: (_H h) => h.coord.tick(h.globalMs(file: 1, ms: 0)),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        section: isA<ReaderSectionSettled>(),
        ownership: isA<CallerPositionsReader>(),
      ),
      _Case(
        '手动导航停在同一句：音频没换句前不拽回去；换句交还音频',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.coord.tick(0);
          h.readerSection = 9;
          h.coord.noteManualReaderNavigation();
          h.commands.clear();
        },
        act: (_H h) => h.coord.tick(100),
        commands: const <PlaybackCommand>[SavePlaybackPosition()],
        section: isA<ReaderSectionSettled>(),
        ownership: isA<UserHoldsReaderOnCue>(),
        check: (_H h) {
          h.commands.clear();
          h.coord.tick(1000);
          expect(h.commands, const <PlaybackCommand>[
            SavePlaybackPosition(),
            RequestCrossChapter(5),
            NotifyCueListeners(),
          ]);
          expect(h.coord.ownership, isA<AudioLeadsReader>());
        },
      ),
      _Case(
        '歌词模式脱开正文：不跨章，放掉为正文竖起的守卫',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.coord.holdChapterTransition();
        },
        act: (_H h) {
          h.coord.setReaderDetached(true);
          h.coord.tick(h.globalMs(file: 1, ms: 0));
        },
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        section: isA<ReaderSectionSettled>(),
      ),
      _Case(
        '打开跟随（snap）：没按过播放也跨章，并登记一次强制 reveal',
        arrange: (_H h) {
          h.facts.fileIndex = 1;
          h.coord.tick(0);
          h.commands.clear();
        },
        act: (_H h) => h.coord.snapReaderToAudio(),
        commands: const <PlaybackCommand>[RequestCrossChapter(9)],
        section: isA<CrossChapterPending>(),
        check: (_H h) {
          expect(h.coord.consumeForceReveal(), isTrue);
          expect(h.coord.consumeForceReveal(), isFalse);
        },
      ),
    ]) {
      test(c.name, () => c.run());
    }
  });

  group('reveal 与文字领读', () {
    for (final _Case c in <_Case>[
      _Case(
        'yk2XDOGh-H 暂停中显式跳句：只放行这一句、只放行一次',
        arrange: (_H h) {
          h.coord.beginSkipToCue(h.cues[1], callerPositionsReader: false);
          h.coord.beginExplicitSeek(0, 1000, targetCue: h.cues[1]);
          h.coord.platformSeekReturned(h.coord.platformSeekIssued());
        },
        act: (_H h) => h.coord.landSkipToCue(
          h.cues[1],
          revealReader: true,
          callerPositionsReader: false,
        ),
        commands: const <PlaybackCommand>[NotifyCueListeners()],
        currentCue: 1,
        check: (_H h) {
          expect(h.coord.shouldRevealCurrentCue, isFalse);
          expect(h.coord.consumeExplicitNavigationReveal(), isTrue);
          expect(h.coord.consumeExplicitNavigationReveal(), isFalse);
        },
      ),
      _Case(
        '单句试听期间被动跟随不拽视口',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.coord.beginCueOnce(
            stopAtMs: 9000,
            returnTo: (fileIndex: 0, positionMs: 0),
          );
        },
        act: (_H h) {},
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.shouldRevealCurrentCue, isFalse),
      ),
      _Case(
        '文字领读：从屏内播到屏末 → 停播、强制落库、通知；按播放续播',
        arrange: (_H h) {
          h.playing = true;
          h.coord.setTextLeadsRequested(true);
          h.coord.onReaderPageBounds(
            TextLeadsPageBounds(first: h.cues[0], last: h.cues[1]),
            adoptOnly: true,
          );
          h.coord.tick(500);
          h.commands.clear();
        },
        act: (_H h) => h.coord.tick(2000),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          PauseMainPlayer(),
          SavePlaybackPosition(force: true),
          NotifyCueListeners(),
        ],
        check: (_H h) {
          expect(h.coord.pausedAtPageEnd, isTrue);
          h.coord.onPlayRequested();
          expect(h.coord.pausedAtPageEnd, isFalse);
        },
      ),
      _Case(
        '文字领读：显式跳到下一屏的句、新屏还没报上来 → 不误判越过屏末',
        arrange: (_H h) {
          h.playing = true;
          h.coord.setTextLeadsRequested(true);
          h.coord.onReaderPageBounds(
            TextLeadsPageBounds(first: h.cues[0], last: h.cues[0]),
            adoptOnly: true,
          );
          h.coord.beginExplicitSeek(0, 2000);
          h.commands.clear();
        },
        act: (_H h) => h.coord.tick(2000),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        position: isA<PositionSettled>(),
        currentCue: 2,
      ),
    ]) {
      test(c.name, () => c.run());
    }
  });

  group('纯判据', () {
    test('reachedExplicitSeekTarget：文件对得上且到达目标−容差', () {
      final List<(int, int, int, int, bool)> rows =
          <(int, int, int, int, bool)>[
            (0, 999999, 1, 5000, false),
            (1, 0, 1, 5000, false),
            (1, 4700, 1, 5000, true),
            (1, 5200, 1, 5000, true),
          ];
      for (final (int file, int pos, int tFile, int tMs, bool want) in rows) {
        expect(
          reachedExplicitSeekTarget(
            currentFileIndex: file,
            posMs: pos,
            targetFileIndex: tFile,
            targetMs: tMs,
          ),
          want,
          reason: '($file, $pos) → ($tFile, $tMs)',
        );
      }
    });

    test('classifyActivationTick', () {
      final List<(bool, int?, int, int, int, int, ActivationRestoreTick)> rows =
          <(bool, int?, int, int, int, int, ActivationRestoreTick)>[
            (true, 60000, 0, 5000, 0, 5000, ActivationRestoreTick.transient),
            (false, null, 0, 5000, 0, 5000, ActivationRestoreTick.transient),
            (false, 60000, 0, 0, 0, 5000, ActivationRestoreTick.transient),
            (false, 60000, 0, 4800, 0, 5000, ActivationRestoreTick.landed),
            (false, 60000, 1, 0, 0, 5000, ActivationRestoreTick.landed),
            (false, 60000, 0, 9999, 1, 5000, ActivationRestoreTick.transient),
            (
              false,
              60000,
              0,
              60000,
              0,
              90000,
              ActivationRestoreTick.unreachable,
            ),
          ];
      for (final (
            bool loading,
            int? dur,
            int file,
            int pos,
            int tFile,
            int tMs,
            ActivationRestoreTick want,
          )
          in rows) {
        expect(
          classifyActivationTick(
            platformLoading: loading,
            durationMs: dur,
            currentFileIndex: file,
            posMs: pos,
            targetFileIndex: tFile,
            targetMs: tMs,
          ),
          want,
        );
      }
    });

    test('shouldFollowAudioAcrossChapter', () {
      final List<(int, int, bool, bool, bool, bool)> rows =
          <(int, int, bool, bool, bool, bool)>[
            (2, 1, true, true, false, true),
            (1, 1, true, true, false, false),
            (2, -1, true, true, false, false),
            (2, 1, false, true, true, false),
            (2, 1, true, false, false, false),
            (2, 1, true, false, true, true),
          ];
      for (final (
            int cueSec,
            int currentSec,
            bool follow,
            bool played,
            bool bypass,
            bool want,
          )
          in rows) {
        expect(
          shouldFollowAudioAcrossChapter(
            cueSec: cueSec,
            currentSec: currentSec,
            followAudio: follow,
            hasPlayedOnce: played,
            bypassPlayGuard: bypass,
          ),
          want,
        );
      }
    });
  });
}

/// 一行表：起始局面、事件、期望。
class _Case {
  _Case(
    this.name, {
    required this.arrange,
    required this.act,
    required this.commands,
    this.position,
    this.section,
    this.ownership,
    this.currentCue,
    this.check,
  });

  final String name;
  final void Function(_H h) arrange;
  final void Function(_H h) act;
  final List<PlaybackCommand> commands;
  final Matcher? position;
  final Matcher? section;
  final Matcher? ownership;

  /// 期望的当前句在 [_H.cues] 里的下标。
  final int? currentCue;
  final void Function(_H h)? check;

  void run() {
    final _H h = _H();
    arrange(h);
    h.commands.clear();
    act(h);
    expect(h.commands, commands, reason: '命令序列');
    if (position != null) expect(h.coord.positionPhase, position);
    if (section != null) expect(h.coord.sectionPhase, section);
    if (ownership != null) expect(h.coord.ownership, ownership);
    final int? want = currentCue;
    if (want != null) {
      expect(h.coord.currentCue, same(h.cues[want]), reason: '当前句');
    }
    check?.call(h);
  }
}

/// 测试夹具：两段音频文件。文件 0 = 第 5 章三句（0/1000/2000 ms 起），文件 1 =
/// 第 9 章两句（0/1000 ms 起），每句 1 秒。
class _H {
  _H() {
    coord = AudiobookPlaybackCoordinator(facts: facts, execute: commands.add);
    coord.setAllBookCues(cues);
    coord.setChapterCues(cues);
    readerSection = 5;
    commands.clear();
  }

  final _FakeFacts facts = _FakeFacts();
  final List<PlaybackCommand> commands = <PlaybackCommand>[];
  late final AudiobookPlaybackCoordinator coord;
  int stash = 0;

  final List<AudioCue> cues = <AudioCue>[
    _cue(file: 0, startMs: 0, section: 5),
    _cue(file: 0, startMs: 1000, section: 5),
    _cue(file: 0, startMs: 2000, section: 5),
    _cue(file: 1, startMs: 0, section: 9),
    _cue(file: 1, startMs: 1000, section: 9),
  ];

  set playing(bool value) => facts.playing = value;
  set readerSection(int value) => facts.readerSection = value;

  /// 把播放器移到（文件, 毫秒）并返回该文件内位置，作为 tick 的入参。
  int globalMs({required int file, required int ms}) {
    facts.fileIndex = file;
    facts.positionMs = ms;
    return ms;
  }
}

class _FakeFacts implements AudiobookPlayerFacts {
  @override
  bool playing = false;
  @override
  int fileIndex = 0;
  @override
  int positionMs = 0;
  @override
  bool platformLoading = false;
  @override
  int? durationMs;
  @override
  double speed = 1.0;
  @override
  int delayMs = 0;
  @override
  bool followAudio = true;
  @override
  int readerSection = -1;
}

AudioCue _cue({required int file, required int startMs, required int section}) {
  return AudioCue()
    ..id = null
    ..bookKey = 'book'
    ..chapterHref = 'chapter-$section'
    ..sentenceIndex = file * 100 + startMs ~/ 1000
    ..textFragmentId = SubtitleRematchCodec.encodeHit(
      sectionIndex: section,
      normCharStart: startMs ~/ 100,
      normCharEnd: startMs ~/ 100 + 5,
    )
    ..text = 'cue $file/$startMs'
    ..startMs = startMs
    ..endMs = startMs + 1000
    ..audioFileIndex = file;
}
