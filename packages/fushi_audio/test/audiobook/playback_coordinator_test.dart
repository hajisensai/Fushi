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
          h.coord.beginExplicitSeek(0, 1000, targetCue: h.cues[1]);
          h.coord.platformSeekReturned(h.coord.platformSeekIssued());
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
        '待停（已排计时器）× 显式 seek：撤计时器，回到跟随',
        arrange: (_H h) => h.armPageStopTimer(),
        act: (_H h) => h.coord.beginExplicitSeek(0, 0),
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
        '同 DOM 插图：暂停、排计时器、通知',
        arrange: (_H h) {
          h.playing = true;
          h.coord.tick(h.globalMs(file: 0, ms: 1000));
        },
        act: (_H h) => h.coord.onInlineImageReached(dwellSeconds: 5),
        commands: const <PlaybackCommand>[
          PauseMainPlayer(),
          ArmImageDwellTimer(Duration(seconds: 5), 1),
          NotifyCueListeners(),
        ],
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
        '同 DOM 插图到点：恢复播放并把正文拉回当前句',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) => h.coord.onImageDwellTimerFired(1),
        commands: const <PlaybackCommand>[
          ResumeMainPlayer(),
          NotifyCueListeners(ForceReveal()),
        ],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        'BUG-890 窗口内手动翻走：到点只恢复播放，不拽回正文',
        arrange: (_H h) {
          h.inlineDwellPausedOnCue1();
          h.coord.noteManualReaderNavigation();
        },
        act: (_H h) => h.coord.onImageDwellTimerFired(1),
        commands: const <PlaybackCommand>[ResumeMainPlayer()],
        ownership: isA<UserHoldsReaderOnCue>(),
      ),
      _Case(
        'BUG-3777 D 停留中变不可见：立即结束并恢复播放',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) => h.coord.onReaderVisibilityChanged(false),
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          ResumeMainPlayer(),
          NotifyCueListeners(),
        ],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        '停留中按播放：停留作废，正文拉回当前句',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) => h.coord.onPlayRequested(),
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          NotifyCueListeners(ForceReveal()),
        ],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        'TODO-1037 整章插图：暂停、排计时器；到点放行等待方并恢复播放',
        arrange: (_H h) {
          h.playing = true;
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
          h.playing = false;
        },
        act: (_H h) => h.coord.onImageDwellTimerFired(1),
        commands: const <PlaybackCommand>[
          ReleaseImageChapterDwell(),
          ResumeMainPlayer(),
          NotifyCueListeners(),
        ],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
    ]) {
      test(c.name, () => c.run());
    }

    // TODO-2389：整章停留的每个作废点都必须放行等待方（否则 reader 的跨章序列永久
    // 挂起），且作废后的旧计时器到点绝不恢复播放。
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
    for (final (String name, void Function(_H h) cancel, bool resumes)
        in cancelPoints) {
      test('TODO-2389 整章停留作废点「$name」：放行等待方，旧计时器到点不恢复', () {
        final _H h = _H();
        h.playing = true;
        expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        h.playing = false;
        h.commands.clear();
        cancel(h);
        expect(h.commands, contains(const ReleaseImageChapterDwell()));
        expect(
          h.commands.contains(const ResumeMainPlayer()),
          resumes,
          reason: '只有「变不可见」提前结束停留时恢复播放',
        );
        h.commands.clear();
        h.coord.onImageDwellTimerFired(1);
        expect(h.commands, isEmpty, reason: '作废的停留绝不恢复播放');
      });
    }
  });

  group('片段试听 × 主播放器恢复', () {
    for (final _Case c in <_Case>[
      _Case(
        '主播放器在播时起片段：暂停主播放器，记成片段后恢复',
        arrange: (_H h) => h.playing = true,
        act: (_H h) => expect(h.coord.beginClipPreview(), 1),
        commands: const <PlaybackCommand>[PauseMainPlayer()],
        check: (_H h) => expect(h.coord.clipPreview, _clip(resumeAfter: true)),
      ),
      _Case(
        '片段结束：按 resumeMainAfter 恢复主播放器',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
          h.playing = false;
        },
        act: (_H h) => h.coord.endClipPreview(1, resumeMain: true),
        commands: const <PlaybackCommand>[ResumeMainPlayer()],
        check: (_H h) => expect(h.coord.clipPreview, isA<NoClipPreview>()),
      ),
      _Case(
        '主播放器停着时起的片段结束：不恢复',
        arrange: (_H h) => h.coord.beginClipPreview(),
        act: (_H h) => h.coord.endClipPreview(1, resumeMain: true),
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.clipPreview, isA<NoClipPreview>()),
      ),
      _Case(
        '制卡对话框里停试听（resumeMain: false）：只结束不恢复',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
          h.playing = false;
        },
        act: (_H h) => h.coord.endClipPreview(1, resumeMain: false),
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.clipPreview, isA<NoClipPreview>()),
      ),
      _Case(
        '片段换片段：恢复意图沿用；旧编号收尾不结束新片段',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
          h.playing = false;
        },
        act: (_H h) {
          expect(h.coord.beginClipPreview(), 2);
          h.coord.endClipPreview(1, resumeMain: true);
          expect(h.coord.clipPreview, _clip(resumeAfter: true));
          h.coord.endClipPreview(2, resumeMain: true);
        },
        commands: const <PlaybackCommand>[ResumeMainPlayer()],
      ),
      _Case(
        '片段期间用户暂停：片段结束不再恢复',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
          h.playing = false;
        },
        act: (_H h) {
          h.coord.onUserPause();
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[],
      ),
      _Case(
        '片段期间停播：片段收尾什么都不做',
        arrange: (_H h) {
          h.playing = true;
          h.coord.beginClipPreview();
          h.playing = false;
        },
        act: (_H h) {
          h.coord.onStopped();
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(h.coord.clipPreview, isA<NoClipPreview>()),
      ),
      _Case(
        '同 DOM 插图停留 × 片段试听 × 计时器到点：不恢复主播放器',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) {
          h.coord.beginClipPreview();
          h.coord.onImageDwellTimerFired(1);
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[CancelImageDwellTimer()],
        check: (_H h) => expect(h.coord.imageDwell, isA<NoImageDwell>()),
      ),
      _Case(
        '同 DOM 插图停留 × 片段试听 × 变不可见：不恢复主播放器',
        arrange: (_H h) => h.inlineDwellPausedOnCue1(),
        act: (_H h) {
          h.coord.beginClipPreview();
          h.coord.onReaderVisibilityChanged(false);
        },
        commands: const <PlaybackCommand>[CancelImageDwellTimer()],
        check: (_H h) => expect(h.coord.clipPreview, _clip(resumeAfter: false)),
      ),
      _Case(
        '整章插图停留 × 片段试听：放行等待方，旧计时器到点不恢复',
        arrange: (_H h) {
          h.playing = true;
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
          h.playing = false;
        },
        act: (_H h) {
          h.coord.beginClipPreview();
          h.coord.onImageDwellTimerFired(1);
        },
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          ReleaseImageChapterDwell(),
        ],
        check: (_H h) => expect(h.coord.clipPreview, _clip(resumeAfter: false)),
      ),
      _Case(
        '片段期间整章插图停留到点：不压着片段起播，片段结束再恢复',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        },
        act: (_H h) {
          h.coord.onImageDwellTimerFired(1);
          expect(h.coord.clipPreview, _clip(resumeAfter: true));
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[
          ReleaseImageChapterDwell(),
          NotifyCueListeners(),
          ResumeMainPlayer(),
        ],
      ),
      _Case(
        '片段期间整章插图停留中变不可见：片段结束再恢复',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          expect(h.coord.beginImageChapterDwell(dwellSeconds: 3), 1);
        },
        act: (_H h) {
          h.coord.onReaderVisibilityChanged(false);
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[
          CancelImageDwellTimer(),
          ReleaseImageChapterDwell(),
          NotifyCueListeners(),
          ResumeMainPlayer(),
        ],
      ),
      _Case(
        '片段期间同 DOM 插图停留到点：恢复与拉回正文一起推迟到片段结束',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          h.inlineDwellPausedOnCue1();
        },
        act: (_H h) {
          h.coord.onImageDwellTimerFired(1);
          expect(
            h.coord.clipPreview,
            _clip(resumeAfter: true, snapAfter: true),
            reason: '主播放器没续播，正文不能先被拉回当前句',
          );
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[
          ResumeMainPlayer(),
          NotifyCueListeners(ForceReveal()),
        ],
        check: (_H h) => expect(h.coord.clipPreview, isA<NoClipPreview>()),
      ),
      _Case(
        '片段期间推迟的拉回让位给用户手翻：片段结束只恢复、不拉回（BUG-890 同语义）',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          h.inlineDwellPausedOnCue1();
          h.coord.onImageDwellTimerFired(1);
        },
        act: (_H h) {
          h.coord.noteManualReaderNavigation();
          expect(
            h.coord.clipPreview,
            _clip(resumeAfter: true, snapAfter: false),
          );
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[ResumeMainPlayer()],
      ),
      _Case(
        '片段换片段：推迟的拉回沿用到新片段',
        arrange: (_H h) {
          h.coord.beginClipPreview();
          h.inlineDwellPausedOnCue1();
          h.coord.onImageDwellTimerFired(1);
        },
        act: (_H h) => expect(h.coord.beginClipPreview(), 2),
        commands: const <PlaybackCommand>[],
        check: (_H h) => expect(
          h.coord.clipPreview,
          _clip(resumeAfter: true, snapAfter: true),
        ),
      ),
      _Case(
        '片段期间用户暂停：推迟的恢复与拉回一起作废',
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
        '停在屏末 × 片段在播 × 翻到音频所在的下一屏：不压着片段续播，片段结束再恢复',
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
          expect(h.coord.clipPreview, _clip(resumeAfter: true));
          h.coord.endClipPreview(1, resumeMain: true);
        },
        commands: const <PlaybackCommand>[ResumeMainPlayer()],
        check: (_H h) =>
            expect(h.coord.textLeadsPhase, isA<TextLeadsFollowing>()),
      ),
      _Case(
        '停在屏末 × 片段在播 × 翻到音频不在的屏：照挪到屏首，起播记成片段后恢复',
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
          expect(h.coord.clipPreview, _clip(resumeAfter: true));
        },
        commands: const <PlaybackCommand>[],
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
    this.commandsOf,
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

  /// 期望命令里要引用夹具对象（按身份比较的 cue / 屏范围）时用它代替 [commands]。
  final List<PlaybackCommand> Function(_H h)? commandsOf;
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
    expect(h.commands, commandsOf?.call(h) ?? commands, reason: '命令序列');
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

  /// 播到第 2 句时遇到同 DOM 插图（5 秒），平台已暂停。
  void inlineDwellPausedOnCue1() {
    playing = true;
    coord.tick(globalMs(file: 0, ms: 1000));
    coord.onInlineImageReached(dwellSeconds: 5);
    playing = false;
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

Matcher _clip({required bool resumeAfter, bool snapAfter = false}) =>
    isA<ClipPreview>()
        .having(
          (ClipPreview p) => p.resumeMainAfter,
          'resumeMainAfter',
          resumeAfter,
        )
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
