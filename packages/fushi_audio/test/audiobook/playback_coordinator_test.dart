import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart'
    show BestKnownPositionMs, SeekTargetMs;
import 'package:test/test.dart';

/// 有声书播放协调状态机（[AudiobookPlaybackCoordinator]）的表驱动测试。
///
/// 每一行 = 一个起始局面（arrange）+ 一个事件（act）+ 期望的命令序列与阶段。行里的
/// 局面与事件来自控制器原先散在旗标上的判定和它们各自的回归用例（BUG 号写在行名里），
/// 现在都收敛成阶段转移；漏掉的转移会在这里红，而不是在真机上「三段跳 / 回弹 / 卡死」。
void main() {
  group('seek 在途 × 位置 tick', () {
    for (final _Case c in <_Case>[
      _Case(
        'BUG-061 seek 在途：播放器仍在旧文件 → 不推进不落库',
        arrange: (_H h) {
          h.playing = true;
          h.facts.seekInFlight = AudioSeekInFlight(
            target: SeekTargetMs(1000, fileIndex: 1),
            reportsTarget: false,
            targetCue: h.cues[3],
          );
          h.facts.fileIndex = 0;
        },
        act: (_H h) => h.coord.tick(2500),
        commands: const <PlaybackCommand>[],
        currentCue: 0,
      ),
      _Case(
        'BUG-112 暂停中 seek 在途：位置已在目标附近也不当落定（不比距离）',
        arrange: (_H h) {
          h.facts.seekInFlight = const AudioSeekInFlight(
            target: SeekTargetMs(1000, fileIndex: 0),
            reportsTarget: true,
          );
          h.facts.positionMs = 1000;
        },
        act: (_H h) => h.coord.tick(1000),
        commands: const <PlaybackCommand>[],
        currentCue: 0,
      ),
      _Case(
        'BUG-061 平台报落地（在途清空）后的 tick：按新位置推进',
        arrange: (_H h) {
          h.playing = true;
          h.facts.seekInFlight = const AudioSeekInFlight(
            target: SeekTargetMs(1000, fileIndex: 1),
            reportsTarget: true,
          );
          h.facts
            ..seekInFlight = null
            ..fileIndex = 1;
        },
        act: (_H h) => h.coord.tick(1000),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        currentCue: 4,
      ),
      _Case(
        'BUG-3496 首次激活的恢复点在途：平台从 0 起播的瞬态不落库，对外位置报恢复点',
        arrange: (_H h) {
          h.facts
            ..seekInFlight = const AudioSeekInFlight(
              target: SeekTargetMs(5000, fileIndex: 0),
              reportsTarget: true,
            )
            ..positionMs = 0;
        },
        act: (_H h) => h.coord.tick(0),
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(_reported(h.coord.effectivePosition), (
          fileIndex: 0,
          positionMs: 5000,
        )),
      ),
      _Case(
        '跳句在途：对外位置原样报播放器的值（当前句由落地后写入）',
        arrange: (_H h) {
          h.facts
            ..seekInFlight = AudioSeekInFlight(
              target: SeekTargetMs(0, fileIndex: 1),
              reportsTarget: false,
              targetCue: h.cues[3],
            )
            ..positionMs = 700;
        },
        act: (_H h) {},
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(_reported(h.coord.effectivePosition), (
          fileIndex: 0,
          positionMs: 700,
        )),
      ),
      _Case(
        '单句试听：未到延迟后的句尾就已换轨，立即停播且不重复回位',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginCueOnce(
            fileIndex: 0,
            stopAtMs: 10300,
            returnTo: (fileIndex: 0, positionMs: 700),
          );
          h.coord.tick(9900);
          expect(h.coord.cueOncePreview, isNotNull);
          h.commands.clear();
        },
        act: (_H h) {
          h.facts.fileIndex = 1;
          h.coord.tick(0);
          h.coord.finishCueOnceIfReached(fileIndex: 1, completed: true);
        },
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          PauseMainPlayer(),
          SeekMainPlayer(fileIndex: 0, positionMs: 700),
          NotifyCueListeners(),
        ],
        check: (_H h) => expect(h.coord.cueOncePreview, isNull),
      ),
      _Case(
        '单句试听：播到停止点 → 暂停、回原位、通知（回原位的跳转由控制器下发时登记）',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginCueOnce(
            fileIndex: 0,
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
        check: (_H h) {
          expect(h.coord.cueOncePreview, isNull);
          expect(h.coord.playbackJumpSerial, 0);
        },
      ),
    ]) {
      test(c.name, () => c.run());
    }
  });

  group('seek 在途 × 其它事件', () {
    for (final _Case c in <_Case>[
      _Case(
        'BUG-903 手动拖进度：登记跳转，屏末停播作废',
        arrange: (_H h) {},
        act: (_H h) => h.coord.onManualSeek(),
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.playbackJumpSerial, 1),
      ),
      _Case(
        '控制器下发 seek（onSeekIssued）：登记跳转',
        arrange: (_H h) {},
        act: (_H h) => h.coord.onSeekIssued(),
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.playbackJumpSerial, 1),
      ),
      _Case(
        'BUG-3798 seek 在途时换 cue 列表：保住当前句，不按 seek 前的位置重算',
        arrange: (_H h) {
          h.facts
            ..seekInFlight = AudioSeekInFlight(
              target: SeekTargetMs(0, fileIndex: 1),
              reportsTarget: false,
              targetCue: h.cues[3],
            )
            ..positionMs = 2000;
        },
        act: (_H h) => h.coord.setChapterCues(h.cues.reversed.toList()),
        commands: const <PlaybackCommand>[],
        currentCue: 0,
      ),
      _Case(
        'BUG-3798 seek 在途时跨章回执：只按 seek 的目标句判跨章，不按旧位置重算',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.coord.holdChapterTransition();
          h.facts
            ..seekInFlight = AudioSeekInFlight(
              target: SeekTargetMs(0, fileIndex: 1),
              reportsTarget: false,
              targetCue: h.cues[3],
            )
            ..positionMs = 2000;
        },
        act: (_H h) => h.coord.notifySectionRestoreCompleted(success: true),
        commands: const <PlaybackCommand>[
          RequestCrossChapter(9),
          NotifyCueListeners(PassiveReveal()),
        ],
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
          NotifyCueListeners(PassiveReveal()),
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
          NotifyCueListeners(PassiveReveal()),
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
          NotifyCueListeners(PassiveReveal()),
        ],
        section: isA<ReaderSectionSettled>(),
      ),
      _Case(
        'TODO-1037 图片章停留序列在途：中间章回执 / 单章中止 / 取消 / 手动导航都不放守卫',
        arrange: (_H h) {
          h.coord.holdChapterTransition();
          h.coord.beginImageChapterSequence();
        },
        act: (_H h) {
          h.coord.notifySectionRestoreCompleted(success: true);
          h.coord.abortChapterTransition();
          h.coord.cancelChapterTransition();
          h.coord.noteManualReaderNavigation();
        },
        commands: const <PlaybackCommand>[],
        section: _imageSequence(isTrue),
      ),
      _Case(
        '歌词脱开 × 图片章停留序列在途：不放序列的守卫',
        arrange: (_H h) {
          h.coord.holdChapterTransition();
          h.coord.beginImageChapterSequence();
        },
        act: (_H h) => h.coord.setReaderDetached(true),
        commands: const <PlaybackCommand>[],
        section: _imageSequence(isTrue),
      ),
      _Case(
        'TODO-1037 序列收尾：守卫交还普通跨章守卫，目标章落地回执放掉',
        arrange: (_H h) {
          h.coord.holdChapterTransition();
          h.coord.beginImageChapterSequence();
          h.coord.endImageChapterSequence();
          h.coord.holdChapterTransition();
        },
        act: (_H h) => h.coord.notifySectionRestoreCompleted(success: true),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        section: isA<ReaderSectionSettled>(),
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
          NotifyCueListeners(PassiveReveal()),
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
            NotifyCueListeners(PassiveReveal()),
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
        '打开跟随（snap）跨章：没按过播放也跨章；落地后的通知不残留强制 reveal',
        arrange: (_H h) {
          h.facts.fileIndex = 1;
          h.coord.tick(0);
          h.commands.clear();
        },
        act: (_H h) => h.coord.snapReaderToAudio(),
        commands: const <PlaybackCommand>[RequestCrossChapter(9)],
        section: isA<CrossChapterPending>(),
        check: (_H h) {
          h.commands.clear();
          h.readerSection = 9;
          h.coord.notifySectionRestoreCompleted(success: true);
          expect(h.commands, const <PlaybackCommand>[
            SavePlaybackPosition(),
            NotifyCueListeners(),
          ]);
        },
      ),
      _Case(
        'BUG-2781 换 cue 表保住当前句身份：不当成换句，不清手动导航护栏、不跨章',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.coord.tick(h.globalMs(file: 0, ms: 1000));
          h.readerSection = 9;
          h.coord.noteManualReaderNavigation();
        },
        act: (_H h) => h.coord.setChapterCues(List<AudioCue>.of(h.cues)),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(PassiveReveal()),
        ],
        ownership: isA<UserHoldsReaderOnCue>(),
        section: isA<ReaderSectionSettled>(),
        currentCue: 1,
      ),
      _Case(
        'BUG-4202 跨章过渡中重灌整书表：播放所在句按身份映射进新表，不退回正文句',
        arrange: (_H h) {
          h.playing = true;
          h.coord.tick(h.globalMs(file: 0, ms: 500));
          h.coord.holdChapterTransition();
          h.coord.tick(h.globalMs(file: 0, ms: 1500));
          expect(h.coord.lyricsCueAllBookIdx, 1, reason: '前提：歌词跟着播放句');
        },
        act: (_H h) => h.coord.setAllBookCues(<AudioCue>[
          _cue(file: 0, startMs: 0, section: 4),
          ...h.cues,
        ]),
        commands: const <PlaybackCommand>[],
        currentCue: 0,
        check: (_H h) => expect(h.coord.lyricsCueAllBookIdx, 2),
      ),
      _Case(
        '文字领读：音频还在显示的这一屏时，被动播放不替用户翻章',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.coord.setTextLeadsRequested(true);
          h.coord.onReaderPageBounds(
            TextLeadsPageBounds(first: h.cues[2], last: h.cues[3]),
            adoptOnly: true,
          );
          h.coord.tick(h.globalMs(file: 0, ms: 2500));
        },
        act: (_H h) => h.coord.tick(h.globalMs(file: 1, ms: 0)),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        section: isA<ReaderSectionSettled>(),
        currentCue: 3,
        check: (_H h) =>
            expect(h.coord.textLeadsPhase, isA<TextLeadsArmedForPageEnd>()),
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
        },
        act: (_H h) => h.coord.landSkipToCue(
          h.cues[1],
          revealReader: true,
          callerPositionsReader: false,
        ),
        commands: const <PlaybackCommand>[],
        commandsOf: (_H h) => <PlaybackCommand>[
          NotifyCueListeners(NavigationReveal(h.cues[1])),
        ],
        currentCue: 1,
        check: (_H h) {
          expect(h.coord.shouldRevealCurrentCue, isFalse);
          // 只随落定的那一次通知生效：下一次通知回到被动判据（暂停 → 不动）。
          h.commands.clear();
          h.coord.notifySectionRestoreCompleted(success: true);
          expect(h.commands.whereType<NotifyCueListeners>(), <PlaybackCommand>[
            const NotifyCueListeners(),
          ]);
        },
      ),
      _Case(
        '强制对齐同章：通知带 ForceReveal，下一次通知不残留',
        arrange: (_H h) => h.coord.tick(h.globalMs(file: 0, ms: 1000)),
        act: (_H h) => h.coord.snapReaderToAudio(),
        commands: const <PlaybackCommand>[NotifyCueListeners(ForceReveal())],
        currentCue: 1,
        check: (_H h) {
          h.commands.clear();
          h.coord.tick(h.globalMs(file: 0, ms: 2000));
          expect(h.commands, const <PlaybackCommand>[
            SavePlaybackPosition(),
            NotifyCueListeners(),
          ]);
        },
      ),
      _Case(
        '歌词模式吞掉显式跳句的一次性 reveal（正文脱开不跟随）',
        arrange: (_H h) {
          h.coord.setReaderDetached(true);
          h.coord.beginSkipToCue(h.cues[1], callerPositionsReader: false);
        },
        act: (_H h) => h.coord.landSkipToCue(
          h.cues[1],
          revealReader: true,
          callerPositionsReader: false,
        ),
        commands: const <PlaybackCommand>[NotifyCueListeners()],
        currentCue: 1,
      ),
      _Case(
        'BUG-757 歌词模式下强制对齐仍发 ForceReveal（歌词层把当前行滚回居中）',
        arrange: (_H h) {
          h.coord.tick(h.globalMs(file: 0, ms: 1000));
          h.coord.setReaderDetached(true);
        },
        act: (_H h) => h.coord.snapReaderToAudio(),
        commands: const <PlaybackCommand>[NotifyCueListeners(ForceReveal())],
      ),
      _Case(
        '单句试听期间被动跟随不拽视口',
        arrange: (_H h) {
          h.playing = true;
          h.coord.onPlayRequested();
          h.coord.beginCueOnce(
            fileIndex: 0,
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
          h.coord.onSeekIssued();
          h.commands.clear();
        },
        act: (_H h) => h.coord.tick(2000),
        commands: const <PlaybackCommand>[
          SavePlaybackPosition(),
          NotifyCueListeners(),
        ],
        currentCue: 2,
      ),
    ]) {
      test(c.name, () => c.run());
    }
  });

  group('文字领读阶段 × 事件', () {
    for (final _Case c in <_Case>[
      _Case(
        '未请求 → 请求（跟随开）：生效，请 reader 补报屏范围',
        arrange: (_H h) {},
        act: (_H h) => h.coord.setTextLeadsRequested(true),
        commands: const <PlaybackCommand>[
          AnnounceTextLeadsActivated(),
          NotifyCueListeners(),
        ],
        check: (_H h) =>
            expect(h.coord.textLeadsPhase, isA<TextLeadsFollowing>()),
      ),
      _Case(
        '生效 → 关跟随：暂不生效，屏范围不保留',
        arrange: (_H h) {
          h.coord.setTextLeadsRequested(true);
          h.coord.onReaderPageBounds(h.page01, adoptOnly: true);
        },
        act: (_H h) {
          h.facts.followAudio = false;
          h.coord.onFollowAudioChanged(false);
        },
        commands: const <PlaybackCommand>[NotifyCueListeners()],
        check: (_H h) {
          expect(h.coord.textLeadsPhase, isA<TextLeadsSuspended>());
          expect(h.coord.pageBounds, isNull);
        },
      ),
      _Case(
        '屏内临近屏末：进入待停并排精确停播计时器',
        arrange: (_H h) => h.textLeadsOnPage01(),
        act: (_H h) => h.coord.tick(h.globalMs(file: 0, ms: 1800)),
        commands: <PlaybackCommand>[],
        commandsOf: (_H h) => <PlaybackCommand>[
          const SavePlaybackPosition(),
          ArmPageStopTimer(const Duration(milliseconds: 200), h.page01),
          const NotifyCueListeners(),
        ],
        check: (_H h) => expect(
          h.coord.textLeadsPhase,
          isA<TextLeadsArmedForPageEnd>().having(
            (TextLeadsArmedForPageEnd p) => p.timerArmed,
            'timerArmed',
            isTrue,
          ),
        ),
      ),
      _Case(
        '待停（已排计时器）× 用户暂停：撤计时器，越界判定保留',
        arrange: (_H h) => h.armPageStopTimer(),
        act: (_H h) => h.coord.onUserPause(),
        commands: const <PlaybackCommand>[CancelPageStopTimer()],
        check: (_H h) => expect(
          h.coord.textLeadsPhase,
          isA<TextLeadsArmedForPageEnd>().having(
            (TextLeadsArmedForPageEnd p) => p.timerArmed,
            'timerArmed',
            isFalse,
          ),
        ),
      ),
      _Case(
        '待停（已排计时器）× 下发 seek：撤计时器，回到跟随',
        arrange: (_H h) => h.armPageStopTimer(),
        act: (_H h) => h.coord.onSeekIssued(),
        commands: const <PlaybackCommand>[CancelPageStopTimer()],
        check: (_H h) =>
            expect(h.coord.textLeadsPhase, isA<TextLeadsFollowing>()),
      ),
      _Case(
        '待停（已排计时器）× 新屏范围：撤计时器，回到跟随（新屏）',
        arrange: (_H h) => h.armPageStopTimer(),
        act: (_H h) => h.coord.onReaderPageBounds(
          TextLeadsPageBounds(first: h.cues[2], last: h.cues[2]),
          adoptOnly: true,
        ),
        commands: const <PlaybackCommand>[
          CancelPageStopTimer(),
          NotifyCueListeners(),
        ],
        check: (_H h) {
          expect(h.coord.textLeadsPhase, isA<TextLeadsFollowing>());
          expect(h.coord.pageBounds?.first, same(h.cues[2]));
        },
      ),
      _Case(
        '计时器到点且仍在播：停在屏末',
        arrange: (_H h) => h.armPageStopTimer(),
        act: (_H h) => h.coord.onPageStopTimerFired(h.page01),
        commands: const <PlaybackCommand>[
          PauseMainPlayer(),
          SavePlaybackPosition(force: true),
          NotifyCueListeners(),
        ],
        check: (_H h) => expect(h.coord.pausedAtPageEnd, isTrue),
      ),
      _Case(
        '过期计时器（屏范围已换）到点：什么都不做',
        arrange: (_H h) {
          h.armPageStopTimer();
          h.coord.onReaderPageBounds(
            TextLeadsPageBounds(first: h.cues[2], last: h.cues[2]),
            adoptOnly: true,
          );
        },
        act: (_H h) => h.coord.onPageStopTimerFired(h.page01),
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.pausedAtPageEnd, isFalse),
      ),
      _Case(
        '停在屏末 × 翻到音频所在的下一屏：原地续播',
        arrange: (_H h) {
          h.armPageStopTimer();
          h.coord.onPageStopTimerFired(h.page01);
          h.facts.positionMs = 2000;
          h.playing = false;
        },
        act: (_H h) => expect(
          h.coord.onReaderPageBounds(
            TextLeadsPageBounds(first: h.cues[2], last: h.cues[2]),
          ),
          const TextLeadsPageDecision(
            TextLeadsPageAction.resumeHere,
            play: true,
          ),
        ),
        commands: const <PlaybackCommand>[],
        check: (_H h) =>
            expect(h.coord.textLeadsPhase, isA<TextLeadsFollowing>()),
      ),
      _Case(
        '停在屏末 × 拖进度：不再算停在屏末',
        arrange: (_H h) {
          h.armPageStopTimer();
          h.coord.onPageStopTimerFired(h.page01);
        },
        act: (_H h) => h.coord.onManualSeek(),
        commands: const <PlaybackCommand>[],
        check: (_H h) =>
            expect(h.coord.textLeadsPhase, isA<TextLeadsFollowing>()),
      ),
      _Case(
        '待停中拖进度出屏：撤计时器；音频已离开本屏，正文跟过去',
        arrange: (_H h) {
          h.armPageStopTimer();
          h.coord.onPlayRequested();
        },
        act: (_H h) {
          h.coord.onManualSeek();
          h.coord.tick(h.globalMs(file: 1, ms: 0));
        },
        commands: const <PlaybackCommand>[
          CancelPageStopTimer(),
          SavePlaybackPosition(),
          RequestCrossChapter(9),
          NotifyCueListeners(PassiveReveal()),
        ],
        check: (_H h) =>
            expect(h.coord.textLeadsPhase, isA<TextLeadsFollowing>()),
      ),
    ]) {
      test(c.name, () => c.run());
    }
  });

  group('插图停留', () {
    for (final _Case c in <_Case>[
      _Case(
        '同 DOM 插图：按住主播放器（暂停）、排计时器、通知',
        arrange: (_H h) {
          h.playing = true;
          h.coord.tick(h.globalMs(file: 0, ms: 1000));
        },
        act: (_H h) => h.coord.onInlineImageReached(dwellSeconds: 5),
        commands: const <PlaybackCommand>[
          ArmImageDwellTimer(Duration(seconds: 5), 1),
          NotifyCueListeners(),
        ],
        holdLog: const <String>['pause'],
        check: (_H h) => expect(h.coord.imageDwell, isA<InlineImageDwell>()),
      ),
      _Case(
        '停留关 / 没在播 / 看不见：不停留',
        arrange: (_H h) {},
        act: (_H h) {
          h.coord.onInlineImageReached(dwellSeconds: 5);
          h.playing = true;
          h.coord.onInlineImageReached(dwellSeconds: 0);
          h.coord.onReaderVisibilityChanged(false);
          h.coord.onInlineImageReached(dwellSeconds: 5);
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 5), isNull);
        },
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        '同 DOM 插图到点：放手续播并把正文拉回当前句',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) => h.coord.onImageDwellTimerFired(1),
        commands: const <PlaybackCommand>[NotifyCueListeners(ForceReveal())],
        holdLog: const <String>['resume'],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        'BUG-890 窗口内手动翻走：到点只续播，不拽回正文',
        arrange: (_H h) {
          h.inlineDwellPausedOnCue1();
          h.coord.noteManualReaderNavigation();
        },
        act: (_H h) => h.coord.onImageDwellTimerFired(1),
        commands: const <PlaybackCommand>[],
        holdLog: const <String>['resume'],
        ownership: isA<UserHoldsReaderOnCue>(),
      ),
      _Case(
        'BUG-3777 D 停留中变不可见：立即结束并续播',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) => h.coord.onReaderVisibilityChanged(false),
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          NotifyCueListeners(),
        ],
        holdLog: const <String>['resume'],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        '停留中按播放：停留作废（不另行续播），正文拉回当前句',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) => h.coord.onPlayRequested(),
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          NotifyCueListeners(ForceReveal()),
        ],
        check: (_H h) {
          expect(h.coord.imageDwell, isA<NoImageDwell>());
          expect(h.holds.held, isEmpty);
        },
      ),
      _Case(
        '停留被下一轮顶掉：按住与欠的续播交给新一轮，新一轮到点才续',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) {
          h.playing = true;
          h.coord.onInlineImageReached(dwellSeconds: 5);
          h.coord.onImageDwellTimerFired(1);
          expect(h.holds.log, <String>['pause'], reason: '旧一轮的计时器到点不续播');
          h.coord.onImageDwellTimerFired(2);
        },
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          ArmImageDwellTimer(Duration(seconds: 5), 2),
          NotifyCueListeners(),
          NotifyCueListeners(ForceReveal()),
        ],
        holdLog: const <String>['pause', 'resume'],
      ),
      _Case(
        'TODO-1037 整章插图：按住、排计时器；到点放行等待方并续播',
        arrange: (_H h) {
          h.playing = true;
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        },
        act: (_H h) => h.coord.onImageDwellTimerFired(1),
        commands: const <PlaybackCommand>[
          ReleaseImageChapterDwell(),
          NotifyCueListeners(),
        ],
        holdLog: const <String>['resume'],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        '整章插图：计时从暂停落地算起——进入阶段不排计时器，arm 才排且只排一次',
        arrange: (_H h) => h.playing = true,
        act: (_H h) {
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
          h.coord.armImageChapterDwell(1);
          h.coord.armImageChapterDwell(1);
          h.coord.armImageChapterDwell(2);
        },
        commands: const <PlaybackCommand>[
          NotifyCueListeners(),
          ArmImageDwellTimer(Duration(seconds: 3), 1),
        ],
        holdLog: const <String>['pause'],
        check: (_H h) => expect(
          h.coord.imageDwell,
          isA<ImageChapterDwell>().having(
            (ImageChapterDwell d) => d.timerArmed,
            'timerArmed',
            isTrue,
          ),
        ),
      ),
      _Case(
        '整章插图停留开始时本来停着：按住不记欠账，到点不续播',
        arrange: (_H h) =>
            expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1),
        act: (_H h) => h.coord.onImageDwellTimerFired(1),
        commands: const <PlaybackCommand>[
          ReleaseImageChapterDwell(),
          NotifyCueListeners(),
        ],
      ),
    ]) {
      test(c.name, () => c.run());
    }

    // TODO-2389：整章停留的每个作废点都必须放行等待方（否则 reader 的跨章序列永久
    // 挂起），且作废后的旧计时器到点绝不续播。
    final List<(String, void Function(_H h), bool)> cancelPoints =
        <(String, void Function(_H h), bool)>[
          ('用户暂停', (_H h) => h.coord.onUserPause(), false),
          ('按播放', (_H h) => h.coord.onPlayRequested(), false),
          ('换书', (_H h) => h.coord.resetForLoad(), false),
          ('退出阅读器', (_H h) => h.coord.onStopped(), false),
          ('销毁', (_H h) => h.coord.onDisposed(), false),
          (
            '下一轮整章停留',
            (_H h) => h.coord.beginImageChapterDwell(dwellSeconds: 3),
            false,
          ),
          ('变不可见', (_H h) => h.coord.onReaderVisibilityChanged(false), true),
        ];
    test('整章插图在暂停落地前被作废：放行等待方，之后的 arm 是空操作', () {
      final _H h = _H();
      h.playing = true;
      expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
      h.commands.clear();
      h.coord.onUserPause();
      h.coord.armImageChapterDwell(1);
      expect(h.coord.imageDwell, isA<NoImageDwell>());
      expect(h.commands, contains(const ReleaseImageChapterDwell()));
      expect(
        h.commands.whereType<ArmImageDwellTimer>(),
        isEmpty,
        reason: '作废的停留不再计时',
      );
    });

    for (final (String name, void Function(_H h) cancel, bool resumes)
        in cancelPoints) {
      test('TODO-2389 整章停留作废点「$name」：放行等待方，旧计时器到点不续播', () {
        final _H h = _H();
        h.playing = true;
        expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        h.commands.clear();
        h.holds.log.clear();
        cancel(h);
        expect(h.commands, contains(const ReleaseImageChapterDwell()));
        expect(
          h.holds.log.contains('resume'),
          resumes,
          reason: '只有「变不可见」提前结束停留时续播',
        );
        h.commands.clear();
        h.holds.log.clear();
        h.coord.onImageDwellTimerFired(1);
        expect(h.commands, isEmpty, reason: '作废的停留绝不续播');
        expect(h.holds.log, isEmpty, reason: '作废的停留绝不续播');
      });
    }
  });

  group('片段试听 × 主播放器按住', () {
    for (final _Case c in <_Case>[
      _Case(
        '主播放器在播时起片段：按住（暂停）主播放器',
        arrange: (_H h) => h.playing = true,
        act: (_H h) =>
            expect(h.coord.beginClipPreview(), (token: 1, pausedMain: true)),
        commands: const <PlaybackCommand>[],
        holdLog: const <String>['pause'],
        check: (_H h) => expect(h.coord.clipPreview, _clip(token: 1)),
      ),
      _Case(
        '片段结束：放手续播',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
        },
        act: (_H h) => h.coord.endClipPreview(1, resumeMain: true),
        commands: const <PlaybackCommand>[],
        holdLog: const <String>['resume'],
        check: (_H h) => expect(h.coord.clipPreview, isA<NoClipPreview>()),
      ),
      _Case(
        '主播放器停着时起的片段结束：不续播',
        arrange: (_H h) =>
            expect(h.coord.beginClipPreview(), (token: 1, pausedMain: false)),
        act: (_H h) => h.coord.endClipPreview(1, resumeMain: true),
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.clipPreview, isA<NoClipPreview>()),
      ),
      _Case(
        '制卡对话框里停试听（resumeMain: false）：只放手不续播',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
        },
        act: (_H h) => h.coord.endClipPreview(1, resumeMain: false),
        commands: const <PlaybackCommand>[],
        check: (_H h) {
          expect(h.coord.clipPreview, isA<NoClipPreview>());
          expect(h.holds.held, isEmpty);
          expect(h.holds.owed, isFalse);
        },
      ),
      _Case(
        '片段换片段：欠的续播沿用；旧编号收尾不结束新片段',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
        },
        act: (_H h) {
          expect(h.coord.beginClipPreview(), (token: 2, pausedMain: false));
          h.coord.endClipPreview(1, resumeMain: true);
          expect(h.coord.clipPreview, _clip(token: 2));
          expect(h.holds.log, isEmpty);
          h.coord.endClipPreview(2, resumeMain: true);
        },
        commands: const <PlaybackCommand>[],
        holdLog: const <String>['resume'],
      ),
      _Case(
        '片段期间用户暂停：片段结束不再续播',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
        },
        act: (_H h) {
          h.coord.onUserPause();
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[],
      ),
      _Case(
        '片段期间停播：按住账作废，片段收尾什么都不做',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
        },
        act: (_H h) {
          h.coord.onStopped();
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[],
        check: (_H h) {
          expect(h.coord.clipPreview, isA<NoClipPreview>());
          expect(h.holds.held, isEmpty);
        },
      ),
      _Case(
        '同 DOM 插图停留中起片段 × 计时器到点：片段还按着不续播，片段结束才续并拉回正文',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) {
          expect(h.coord.beginClipPreview(), (token: 1, pausedMain: false));
          h.coord.onImageDwellTimerFired(1);
          expect(h.holds.log, isEmpty, reason: '片段还在出声，主播放器不能续上');
          expect(h.coord.clipPreview, _clip(token: 1, snapAfter: true));
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[NotifyCueListeners(ForceReveal())],
        holdLog: const <String>['resume'],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        '同 DOM 插图停留中起片段 × 变不可见：停留结束不续播，片段结束再续',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) {
          h.coord.beginClipPreview();
          h.coord.onReaderVisibilityChanged(false);
          expect(h.holds.log, isEmpty);
          expect(h.coord.clipPreview, _clip(token: 1));
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          NotifyCueListeners(),
        ],
        holdLog: const <String>['resume'],
      ),
      _Case(
        '整章插图停留中起片段 × 到点：放行等待方，片段还按着不续播',
        arrange: (_H h) {
          h.playing = true;
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        },
        act: (_H h) {
          h.coord.beginClipPreview();
          h.coord.onImageDwellTimerFired(1);
          expect(h.holds.log, isEmpty);
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[
          ReleaseImageChapterDwell(),
          NotifyCueListeners(),
        ],
        holdLog: const <String>['resume'],
      ),
      _Case(
        '片段期间整章插图停留到点：不压着片段起播，片段结束再续',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        },
        act: (_H h) {
          h.coord.onImageDwellTimerFired(1);
          expect(h.holds.log, isEmpty);
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[
          ReleaseImageChapterDwell(),
          NotifyCueListeners(),
        ],
        holdLog: const <String>['resume'],
      ),
      _Case(
        '片段期间整章插图停留中变不可见：片段结束再续',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        },
        act: (_H h) {
          h.coord.onReaderVisibilityChanged(false);
          expect(h.holds.log, isEmpty);
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          ReleaseImageChapterDwell(),
          NotifyCueListeners(),
        ],
        holdLog: const <String>['resume'],
      ),
      _Case(
        '片段期间同 DOM 插图停留到点：续播与拉回正文一起推迟到片段结束',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          h.inlineDwellPausedOnCue1();
        },
        act: (_H h) {
          h.coord.onImageDwellTimerFired(1);
          expect(
            h.coord.clipPreview,
            _clip(token: 1, snapAfter: true),
            reason: '主播放器没续播，正文不能先被拉回当前句',
          );
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[NotifyCueListeners(ForceReveal())],
        holdLog: const <String>['resume'],
        check: (_H h) => expect(h.coord.clipPreview, isA<NoClipPreview>()),
      ),
      _Case(
        '片段期间推迟的拉回让位给用户手翻：片段结束只续播、不拉回（BUG-890 同语义）',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          h.inlineDwellPausedOnCue1();
          h.coord.onImageDwellTimerFired(1);
        },
        act: (_H h) {
          h.coord.noteManualReaderNavigation();
          expect(h.coord.clipPreview, _clip(token: 1));
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[],
        holdLog: const <String>['resume'],
      ),
      _Case(
        '片段换片段：推迟的拉回沿用到新片段',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          h.inlineDwellPausedOnCue1();
          h.coord.onImageDwellTimerFired(1);
        },
        act: (_H h) =>
            expect(h.coord.beginClipPreview(), (token: 2, pausedMain: false)),
        commands: const <PlaybackCommand>[],
        check: (_H h) =>
            expect(h.coord.clipPreview, _clip(token: 2, snapAfter: true)),
      ),
      _Case(
        '片段期间用户暂停：推迟的续播与拉回一起作废',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          h.inlineDwellPausedOnCue1();
          h.coord.onImageDwellTimerFired(1);
        },
        act: (_H h) {
          h.coord.onUserPause();
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[],
      ),
      _Case(
        '停在屏末 × 片段在播 × 翻到音频所在的下一屏：不压着片段续播，片段结束再续',
        arrange: (_H h) {
          h.armPageStopTimer();
          h.coord.onPageStopTimerFired(h.page01);
          h.facts.positionMs = 2000;
          h.playing = false;
          h.coord.beginClipPreview();
        },
        act: (_H h) {
          expect(
            h.coord.onReaderPageBounds(
              TextLeadsPageBounds(first: h.cues[2], last: h.cues[2]),
            ),
            isNull,
            reason: '控制器不得当场起播',
          );
          expect(h.holds.owed, isTrue);
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[],
        holdLog: const <String>['resume'],
        check: (_H h) =>
            expect(h.coord.textLeadsPhase, isA<TextLeadsFollowing>()),
      ),
      _Case(
        '停在屏末 × 片段在播 × 翻到音频不在的屏：照挪到屏首，起播记成放手后续播',
        arrange: (_H h) {
          h.armPageStopTimer();
          h.coord.onPageStopTimerFired(h.page01);
          h.playing = false;
          h.coord.beginClipPreview();
        },
        act: (_H h) {
          expect(
            h.coord.onReaderPageBounds(
              TextLeadsPageBounds(first: h.cues[3], last: h.cues[4]),
            ),
            const TextLeadsPageDecision(TextLeadsPageAction.seekToPageStart),
          );
          expect(h.holds.owed, isTrue);
        },
        commands: const <PlaybackCommand>[],
      ),
      _Case(
        '停在屏末 × 插图停留按着 × 翻到音频所在的下一屏：同样记成欠的续播，停留到点再续',
        arrange: (_H h) {
          h.armPageStopTimer();
          h.coord.onPageStopTimerFired(h.page01);
          h.facts.positionMs = 2000;
          h.playing = false;
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        },
        act: (_H h) {
          expect(
            h.coord.onReaderPageBounds(
              TextLeadsPageBounds(first: h.cues[2], last: h.cues[2]),
            ),
            isNull,
          );
          h.coord.onImageDwellTimerFired(1);
        },
        // 续播那次通知不 reveal：当前句还是上一屏末句（cues[1]），但位置已在新屏
        // 开头——reveal 会把正文拽回上一屏、撤销这次翻屏（BUG-6362）。
        commands: const <PlaybackCommand>[
          ReleaseImageChapterDwell(),
          NotifyCueListeners(NoReveal()),
        ],
        holdLog: const <String>['resume'],
      ),
    ]) {
      test(c.name, () => c.run());
    }
  });

  group('纯判据', () {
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
    this.commandsOf,
    this.holdLog = const <String>[],
    this.section,
    this.ownership,
    this.currentCue,
    this.check,
  });

  final String name;
  final void Function(_H h) arrange;
  final void Function(_H h) act;
  final List<PlaybackCommand> commands;

  /// 期望命令里要引用夹具对象（按身份比较的 cue / 屏范围）时用它代替 [commands]。
  final List<PlaybackCommand> Function(_H h)? commandsOf;

  /// 本事件里主播放器按住账的副作用（`pause` / `resume`），默认一个都没有。
  final List<String> holdLog;
  final Matcher? section;
  final Matcher? ownership;

  /// 期望的当前句在 [_H.cues] 里的下标。
  final int? currentCue;
  final void Function(_H h)? check;

  void run() {
    final _H h = _H();
    arrange(h);
    h.commands.clear();
    h.holds.log.clear();
    act(h);
    expect(h.commands, commandsOf?.call(h) ?? commands, reason: '命令序列');
    expect(h.holds.log, holdLog, reason: '按住账的暂停 / 续播');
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
    coord = AudiobookPlaybackCoordinator(
      facts: facts,
      holds: holds,
      execute: commands.add,
    );
    coord.setAllBookCues(cues);
    coord.setChapterCues(cues);
    readerSection = 5;
    commands.clear();
  }

  final _FakeFacts facts = _FakeFacts();
  late final _FakeHolds holds = _FakeHolds(facts);
  final List<PlaybackCommand> commands = <PlaybackCommand>[];
  late final AudiobookPlaybackCoordinator coord;

  final List<AudioCue> cues = <AudioCue>[
    _cue(file: 0, startMs: 0, section: 5),
    _cue(file: 0, startMs: 1000, section: 5),
    _cue(file: 0, startMs: 2000, section: 5),
    _cue(file: 1, startMs: 0, section: 9),
    _cue(file: 1, startMs: 1000, section: 9),
  ];

  /// 第 5 章前两句组成的一屏（文字领读）。
  late final TextLeadsPageBounds page01 = TextLeadsPageBounds(
    first: cues[0],
    last: cues[1],
  );

  /// 文字领读生效、登记 [page01]、音频在屏内播着（待停，未排计时器）。
  void textLeadsOnPage01() {
    playing = true;
    coord.setTextLeadsRequested(true);
    coord.onReaderPageBounds(page01, adoptOnly: true);
    coord.tick(globalMs(file: 0, ms: 500));
  }

  /// 在 [textLeadsOnPage01] 之上播到屏末前 200 ms：已排精确停播计时器。
  void armPageStopTimer() {
    textLeadsOnPage01();
    coord.tick(globalMs(file: 0, ms: 1800));
  }

  /// 播到第 2 句时遇到同 DOM 插图（5 秒），按住账已暂停主播放器。
  void inlineDwellPausedOnCue1() {
    playing = true;
    coord.tick(globalMs(file: 0, ms: 1000));
    coord.onInlineImageReached(dwellSeconds: 5);
  }

  set playing(bool value) => facts.playing = value;
  set readerSection(int value) => facts.readerSection = value;

  /// 把播放器移到（文件, 毫秒）并返回该文件内位置，作为 tick 的入参。
  int globalMs({required int file, required int ms}) {
    facts.fileIndex = file;
    facts.positionMs = ms;
    return ms;
  }
}

Matcher _clip({required int token, bool snapAfter = false}) =>
    isA<ClipPreview>()
        .having((ClipPreview p) => p.token, 'token', token)
        .having(
          (ClipPreview p) => p.snapReaderAfter,
          'snapReaderAfter',
          snapAfter,
        );

Matcher _imageSequence(Matcher matcher) => isA<CrossChapterPending>().having(
  (CrossChapterPending p) => p.imageSequence,
  'imageSequence',
  matcher,
);

class _FakeFacts implements AudiobookPlayerFacts {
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
  int readerSection = -1;
}

/// 主播放器按住账的替身：与 app 的 `PlaybackHoldSet` 同一结账规则（按住前在播才欠
/// 续播、最后一个放手才续、用户接管销账），暂停 / 续播直接改 [_FakeFacts.playing]
/// 并记进 [log]。
class _FakeHolds implements AudiobookMainPlayerHolds {
  _FakeHolds(this._facts);

  final _FakeFacts _facts;
  final Set<AudiobookHoldReason> held = <AudiobookHoldReason>{};
  final List<String> log = <String>[];
  bool owed = false;

  @override
  bool acquire(AudiobookHoldReason reason) {
    held.add(reason);
    if (!_facts.playing) return false;
    owed = true;
    _facts.playing = false;
    log.add('pause');
    return true;
  }

  @override
  bool release(AudiobookHoldReason reason, {bool resume = true}) {
    held.remove(reason);
    if (held.isNotEmpty) return false;
    final bool wasOwed = owed;
    owed = false;
    if (!wasOwed || !resume) return false;
    _facts.playing = true;
    log.add('resume');
    return true;
  }

  @override
  bool deferResumeWhileHeld() {
    if (held.isEmpty) return false;
    owed = true;
    return true;
  }

  @override
  void surrender() => owed = false;

  @override
  void clear() {
    held.clear();
    owed = false;
  }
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

/// 断言用：最佳已知位置报出的文件下标与毫秒（测试是这个出口的汇点）。
({int fileIndex, int positionMs}) _reported(BestKnownPositionMs p) =>
    (fileIndex: p.fileIndex, positionMs: p.sinkMs);
