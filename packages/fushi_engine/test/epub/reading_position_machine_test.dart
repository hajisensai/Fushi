import 'package:fushi_engine/epub/reading_position_machine.dart';
import 'package:test/test.dart';

/// [ReadingPositionMachine] 的真值表（架构重构 G1）。阅读位置的全部判据在这一个
/// reducer 里，这里直接测它，不再读页面源码文本。
void main() {
  final DateTime t0 = DateTime.utc(2026, 12, 1, 10);

  ReadingPositionMachine opened({
    int section = 3,
    double progress = 0.4,
    int charOffset = 1200,
  }) {
    final ReadingPositionMachine m = ReadingPositionMachine();
    m.dispatch(
      ResumePointChosen(
        section: section,
        progress: progress,
        charOffset: charOffset,
      ),
    );
    m.dispatch(EngineAttached(now: t0));
    m.dispatch(RestoreCompleted(reportedGeneration: m.state.generation));
    return m;
  }

  ViewportSampled sample(
    ReadingPositionMachine m, {
    double progress = 0.6,
    int charOffset = 1800,
    bool cueOwns = false,
    ExitProbe? exitProbe,
  }) => ViewportSampled(
    token: m.state.sampleToken,
    progress: progress,
    charOffset: charOffset,
    cueOwnsPosition: cueOwns,
    exitProbe: exitProbe,
  );

  group('开书与恢复', () {
    test('起点一次写齐恢复目标与可信位置，但引擎没挂上前不进恢复态', () {
      final ReadingPositionMachine m = ReadingPositionMachine();
      m.dispatch(
        const ResumePointChosen(
          section: 5,
          progress: 0.25,
          charOffset: 610,
          charOffsetEnd: 640,
        ),
      );
      expect(m.state.section, 5);
      expect(
        m.state.target,
        const ReaderRestoreAnchor(
          progress: 0.25,
          charOffset: 610,
          charOffsetEnd: 640,
        ),
      );
      expect(
        m.state.committed,
        const ReadingAnchor(section: 5, progress: 0.25, charOffset: 610),
      );
      expect(m.state.restoreInFlight, isFalse);
      expect(m.state.contentReady, isFalse);
      // 内容从没就绪过：退出不落库（书根本没打开成，不能拿起点刷新时间戳）。
      expect(m.state.flushAnchor, isNull);
    });

    test('引擎挂上进入恢复态并武装看门狗，回执落定后撤遮罩', () {
      final ReadingPositionMachine m = ReadingPositionMachine();
      final List<ReadingPositionEffect> attach = m.dispatch(
        EngineAttached(now: t0),
      );
      expect(m.state.restoreInFlight, isTrue);
      expect(
        attach.whereType<WatchdogArmed>().single.deadline,
        t0.add(ReadingPositionMachine.restoreWatchdog),
      );
      final List<ReadingPositionEffect> done = m.dispatch(
        const RestoreCompleted(reportedGeneration: 0),
      );
      expect(m.state.restoreInFlight, isFalse);
      expect(m.state.contentReady, isTrue);
      expect(m.state.everReady, isTrue);
      expect(done, contains(isA<WatchdogDisarmed>()));
      expect(done, contains(isA<ContentReadyChanged>()));
      expect(done.whereType<RestoreSucceeded>().single.revealed, isTrue);
    });

    test('旧代的回执被忽略，不完成当前导航', () {
      final ReadingPositionMachine m = opened();
      m.dispatch(
        NavigationStarted(
          section: 4,
          target: ReaderRestoreAnchor.chapterStart,
          now: t0,
        ),
      );
      final int current = m.state.generation;
      final List<ReadingPositionEffect> stale = m.dispatch(
        RestoreCompleted(reportedGeneration: current - 1),
      );
      expect(stale.single, isA<RestoreReceiptIgnored>());
      expect(m.state.restoreInFlight, isTrue);
      expect(m.state.contentReady, isFalse);
    });

    test('同章重恢复（内容已就绪）落定时不算撤遮罩', () {
      final ReadingPositionMachine m = opened();
      m.dispatch(EngineAttached(now: t0));
      final List<ReadingPositionEffect> done = m.dispatch(
        RestoreCompleted(reportedGeneration: m.state.generation),
      );
      expect(done.whereType<RestoreSucceeded>().single.revealed, isFalse);
      expect(done.whereType<ContentReadyChanged>(), isEmpty);
    });

    test('回执随带的数据原样交回', () {
      final ReadingPositionMachine m = ReadingPositionMachine();
      m.dispatch(EngineAttached(now: t0));
      final List<ReadingPositionEffect> done = m.dispatch(
        const RestoreCompleted(reportedGeneration: 0, receipt: 'perf'),
      );
      expect(done.whereType<RestoreSucceeded>().single.receipt, 'perf');
    });

    test('图片双页的就绪回执同样落定恢复，并清掉装载在飞', () {
      final ReadingPositionMachine m = opened();
      m.dispatch(
        NavigationStarted(
          section: 8,
          target: ReaderRestoreAnchor.chapterStart,
          now: t0,
        ),
      );
      m.dispatch(const DocumentRequested());
      expect(m.state.awaitingDocument, isTrue);
      final List<ReadingPositionEffect> done = m.dispatch(
        RestoreCompleted(
          reportedGeneration: m.state.generation,
          surface: RestoreSurface.spread,
        ),
      );
      expect(
        done.whereType<RestoreSucceeded>().single.surface,
        RestoreSurface.spread,
      );
      expect(m.state.awaitingDocument, isFalse);
      expect(m.state.contentReady, isTrue);
      expect(m.state.everReady, isTrue, reason: 'spread 冷开底栏不能等看门狗');
      // everReady 只置一次：之后再导航（遮罩重挂）也不复位，切章底栏不闪。
      m.dispatch(
        NavigationStarted(
          section: 9,
          target: ReaderRestoreAnchor.chapterStart,
          now: t0,
        ),
      );
      expect(m.state.contentReady, isFalse);
      expect(m.state.everReady, isTrue);
    });
  });

  group('导航', () {
    test('导航换文档、代际 +1、可信位置换成目标、挂遮罩', () {
      final ReadingPositionMachine m = opened();
      final int before = m.state.generation;
      final List<ReadingPositionEffect> effects = m.dispatch(
        NavigationStarted(
          section: 7,
          target: const ReaderRestoreAnchor(
            progress: 0.5,
            charOffset: 900,
            charOffsetEnd: 930,
          ),
          now: t0,
        ),
      );
      expect(m.state.generation, before + 1);
      expect(m.state.section, 7);
      expect(
        m.state.committed,
        const ReadingAnchor(section: 7, progress: 0.5, charOffset: 900),
      );
      expect(m.state.contentReady, isFalse);
      expect(m.state.restoreInFlight, isTrue);
      expect(effects.whereType<ContentReadyChanged>().single.ready, isFalse);
      expect(
        effects.whereType<RestoreBegan>().single.generation,
        m.state.generation,
      );
    });

    test('BUG-2580：带 fragment 的跳转不让上一章的精确偏移串到新章', () {
      final ReadingPositionMachine m = opened(section: 2, charOffset: 4000);
      m.dispatch(
        NavigationStarted(
          section: 6,
          target: const ReaderRestoreAnchor(
            progress: 0,
            charOffset: -1,
            fragment: 'note1',
          ),
          now: t0,
        ),
      );
      expect(m.state.committed?.charOffset, -1);
      expect(m.state.target.fragment, 'note1');
      m.dispatch(const RestoreFragmentConsumed());
      expect(m.state.target.fragment, isNull);
    });

    test('TODO-1308 ②：句尾锚只属于显式带它的那次导航', () {
      final ReadingPositionMachine m = ReadingPositionMachine();
      m.dispatch(
        const ResumePointChosen(
          section: 1,
          progress: 0.1,
          charOffset: 50,
          charOffsetEnd: 80,
        ),
      );
      m.dispatch(
        NavigationStarted(
          section: 1,
          target: const ReaderRestoreAnchor(progress: 0.3, charOffset: 300),
          now: t0,
        ),
      );
      expect(m.state.target.charOffsetEnd, -1);
    });

    test('BUG-438：抖动重复导航保留仍在未来的看门狗截止时刻，不往后推', () {
      final ReadingPositionMachine m = opened();
      final List<ReadingPositionEffect> first = m.dispatch(
        NavigationStarted(
          section: 3,
          target: ReaderRestoreAnchor.chapterStart,
          now: t0,
        ),
      );
      final DateTime deadline = first
          .whereType<WatchdogArmed>()
          .single
          .deadline;
      final List<ReadingPositionEffect> again = m.dispatch(
        NavigationStarted(
          section: 3,
          target: ReaderRestoreAnchor.chapterStart,
          now: t0.add(const Duration(seconds: 5)),
        ),
      );
      expect(again.whereType<WatchdogArmed>().single.deadline, deadline);
    });

    test('无缝衔接换章：代际 +1、位置落在新章章首、不进恢复态', () {
      final ReadingPositionMachine m = opened(section: 3);
      final int before = m.state.generation;
      m.dispatch(const SeamlessSectionEntered(section: 4));
      expect(m.state.generation, before + 1);
      expect(m.state.section, 4);
      expect(m.state.committed, const ReadingAnchor.chapterStart(4));
      expect(m.state.target, ReaderRestoreAnchor.chapterStart);
      expect(m.state.restoreInFlight, isFalse);
      expect(m.state.contentReady, isTrue);
    });

    test('TODO-1128：重定向到宿主章时恢复目标与可信位置一起归到宿主章首', () {
      final ReadingPositionMachine m = ReadingPositionMachine();
      m.dispatch(
        const ResumePointChosen(
          section: 0,
          progress: 0.99,
          charOffset: 40,
          charOffsetEnd: 70,
        ),
      );
      m.dispatch(const SectionRedirected(section: 1));
      expect(m.state.section, 1);
      expect(m.state.target, ReaderRestoreAnchor.chapterStart);
      expect(m.state.committed, const ReadingAnchor.chapterStart(1));
    });
  });

  group('失败收尾', () {
    test('看门狗到点前不动，到点按失败收尾并撤遮罩', () {
      final ReadingPositionMachine m = ReadingPositionMachine();
      m.dispatch(EngineAttached(now: t0));
      m.dispatch(const DocumentRequested());
      expect(
        m.dispatch(
          RestoreWatchdogExpired(now: t0.add(const Duration(seconds: 7))),
        ),
        isEmpty,
      );
      expect(m.state.restoreInFlight, isTrue);
      final List<ReadingPositionEffect> fired = m.dispatch(
        RestoreWatchdogExpired(
          now: t0.add(ReadingPositionMachine.restoreWatchdog),
        ),
      );
      final RestoreFailed failed = fired.whereType<RestoreFailed>().single;
      expect(failed.cause, RestoreAbandonCause.watchdogExpired);
      expect(failed.revealed, isTrue);
      // BUG-868：三样在飞态（恢复、遮罩、文档装载）一起解开，否则翻页闸恒关、
      // 翻页永久失效、位置不再保存。
      expect(m.state.restoreInFlight, isFalse);
      expect(m.state.contentReady, isTrue);
      expect(m.state.awaitingDocument, isFalse);
    });

    test('有明确信号的失败立刻收尾，不等看门狗', () {
      for (final RestoreAbandonCause cause in <RestoreAbandonCause>[
        RestoreAbandonCause.documentLoadFailed,
        RestoreAbandonCause.engineInstallFailed,
        RestoreAbandonCause.waitTimedOut,
      ]) {
        final ReadingPositionMachine m = opened();
        m.dispatch(
          NavigationStarted(
            section: 9,
            target: ReaderRestoreAnchor.chapterStart,
            now: t0,
          ),
        );
        final List<ReadingPositionEffect> effects = m.dispatch(
          RestoreAbandoned(cause: cause),
        );
        expect(effects.whereType<RestoreFailed>().single.cause, cause);
        expect(effects, contains(isA<WatchdogDisarmed>()));
        expect(m.state.restoreInFlight, isFalse, reason: '$cause');
        expect(m.state.contentReady, isTrue, reason: '$cause');
      }
    });

    test('JS 回报失败只认这一代', () {
      final ReadingPositionMachine m = opened();
      m.dispatch(
        NavigationStarted(
          section: 9,
          target: ReaderRestoreAnchor.chapterStart,
          now: t0,
        ),
      );
      final int gen = m.state.generation;
      expect(
        m
            .dispatch(
              RestoreAbandoned(
                cause: RestoreAbandonCause.jsReportedFailure,
                reportedGeneration: gen - 1,
              ),
            )
            .single,
        isA<RestoreReceiptIgnored>(),
      );
      expect(m.state.restoreInFlight, isTrue);
      m.dispatch(
        RestoreAbandoned(
          cause: RestoreAbandonCause.jsReportedFailure,
          reportedGeneration: gen,
        ),
      );
      expect(m.state.restoreInFlight, isFalse);
    });

    test('恢复已经落定之后才到的失败不是这次导航的结局', () {
      final ReadingPositionMachine m = opened();
      final List<ReadingPositionEffect> late = m.dispatch(
        RestoreAbandoned(
          cause: RestoreAbandonCause.engineInstallFailed,
          reportedGeneration: m.state.generation,
        ),
      );
      expect(late.single, isA<RestoreReceiptIgnored>());
    });

    test('引擎丢失：在飞的恢复立刻失败，之后取自旧引擎的样本作废', () {
      final ReadingPositionMachine m = opened();
      final PositionSampleToken before = m.state.sampleToken;
      m.dispatch(
        NavigationStarted(
          section: 3,
          target: ReaderRestoreAnchor.chapterStart,
          now: t0,
        ),
      );
      final List<ReadingPositionEffect> lost = m.dispatch(const EngineLost());
      expect(
        lost.whereType<RestoreFailed>().single.cause,
        RestoreAbandonCause.engineLost,
      );
      expect(m.state.trustsSample(before), isFalse);
    });

    test('引擎在空闲时丢失只换引擎代次', () {
      final ReadingPositionMachine m = opened();
      final List<ReadingPositionEffect> lost = m.dispatch(const EngineLost());
      expect(lost, isEmpty);
      expect(m.state.contentReady, isTrue);
    });

    test('页面销毁：解开导航但不撤遮罩、不算就绪过', () {
      final ReadingPositionMachine m = ReadingPositionMachine();
      m.dispatch(EngineAttached(now: t0));
      final List<ReadingPositionEffect> gone = m.dispatch(
        const RestoreAbandoned(cause: RestoreAbandonCause.disposed),
      );
      final RestoreFailed failed = gone.whereType<RestoreFailed>().single;
      expect(failed.revealed, isFalse);
      expect(gone.whereType<ContentReadyChanged>(), isEmpty);
      expect(m.state.everReady, isFalse);
      expect(m.state.flushAnchor, isNull);
    });
  });

  group('视口样本', () {
    test('可信样本写可信位置、跟随恢复目标、排防抖落库', () {
      final ReadingPositionMachine m = opened();
      final List<ReadingPositionEffect> effects = m.dispatch(sample(m));
      const ReadingAnchor expected = ReadingAnchor(
        section: 3,
        progress: 0.6,
        charOffset: 1800,
      );
      expect(m.state.committed, expected);
      expect(
        m.state.target,
        const ReaderRestoreAnchor(progress: 0.6, charOffset: 1800),
      );
      expect(effects.whereType<PersistScheduled>().single.anchor, expected);
    });

    test('BUG-2399：JS 往返期间换了文档的样本什么都不写', () {
      final ReadingPositionMachine m = opened();
      final ViewportSampled stale = sample(m);
      m.dispatch(
        NavigationStarted(
          section: 4,
          target: ReaderRestoreAnchor.chapterStart,
          now: t0,
        ),
      );
      m.dispatch(RestoreCompleted(reportedGeneration: m.state.generation));
      final ReadingAnchor? before = m.state.committed;
      final List<ReadingPositionEffect> effects = m.dispatch(stale);
      expect(effects.single, isA<ViewportSampleRejected>());
      expect(m.state.committed, before);
      expect(m.state.target, ReaderRestoreAnchor.chapterStart);
    });

    test('恢复在飞时的样本被拒', () {
      final ReadingPositionMachine m = opened();
      m.dispatch(EngineAttached(now: t0));
      expect(m.dispatch(sample(m)).single, isA<ViewportSampleRejected>());
    });

    test('BUG-3431：位置归当前句时视口样本只跟随恢复目标，不写位置不落库', () {
      final ReadingPositionMachine m = opened();
      final ReadingAnchor? before = m.state.committed;
      final List<ReadingPositionEffect> effects = m.dispatch(
        sample(m, cueOwns: true),
      );
      expect(m.state.committed, before);
      expect(m.state.target.progress, 0.6);
      expect(effects.whereType<PersistScheduled>(), isEmpty);
      expect(
        effects.whereType<ViewportSampleAccepted>().single.committed,
        isFalse,
      );
    });

    test('同章分数差小于阈值不重复落库', () {
      final ReadingPositionMachine m = opened();
      m.dispatch(sample(m, progress: 0.6));
      m.dispatch(
        const PersistIssued(
          anchor: ReadingAnchor(section: 3, progress: 0.6, charOffset: 1800),
        ),
      );
      expect(
        m.dispatch(sample(m, progress: 0.6005)).whereType<PersistScheduled>(),
        isEmpty,
      );
      expect(
        m.dispatch(sample(m, progress: 0.62)).whereType<PersistScheduled>(),
        hasLength(1),
      );
    });

    test('TODO-718：退出读撞上连续模式重排瞬时归零时保留已知位置', () {
      final ReadingPositionMachine m = opened(progress: 0.4);
      final List<ReadingPositionEffect> effects = m.dispatch(
        sample(
          m,
          progress: 0,
          charOffset: 0,
          exitProbe: const ExitProbe(continuousMode: true, audioPlaying: false),
        ),
      );
      expect(
        effects.whereType<ViewportSampleRejected>().single.transientZero,
        isTrue,
      );
      expect(m.state.committed?.progress, 0.4);
    });

    test('退出读：分页模式 / 播放中 / 真在章首时如实写入且不排防抖', () {
      for (final ExitProbe probe in <ExitProbe>[
        const ExitProbe(continuousMode: false, audioPlaying: false),
        const ExitProbe(continuousMode: true, audioPlaying: true),
      ]) {
        final ReadingPositionMachine m = opened(progress: 0.4);
        final List<ReadingPositionEffect> effects = m.dispatch(
          sample(m, progress: 0, charOffset: 0, exitProbe: probe),
        );
        expect(m.state.committed?.progress, 0);
        expect(effects.whereType<PersistScheduled>(), isEmpty);
      }
    });
  });

  group('当前句位置', () {
    test('当前句写可信位置并排落库；恢复在飞时不落库', () {
      final ReadingPositionMachine m = opened();
      const ReadingAnchor cue = ReadingAnchor(
        section: 5,
        progress: 0.3,
        charOffset: 222,
      );
      expect(
        m
            .dispatch(const CueSampled(anchor: cue))
            .whereType<PersistScheduled>()
            .single
            .anchor,
        cue,
      );
      expect(m.state.committed, cue);
      m.dispatch(EngineAttached(now: t0));
      expect(
        m
            .dispatch(
              const CueSampled(
                anchor: ReadingAnchor(section: 5, progress: 0.5),
              ),
            )
            .whereType<PersistScheduled>(),
        isEmpty,
      );
    });
  });

  group('滚动采样', () {
    ScrollReported scroll(DateTime now) =>
        ScrollReported(now: now, lyricsMode: false, controllerAvailable: true);

    test('settle 窗内的滚动丢掉，窗关后补采', () {
      final ReadingPositionMachine m = opened();
      m.dispatch(ProgrammaticScrollIssued(now: t0));
      final List<ReadingPositionEffect> inside = m.dispatch(
        scroll(t0.add(const Duration(milliseconds: 100))),
      );
      expect(
        inside.whereType<ScrollSampleDeferredPastSettle>().single.until,
        t0.add(ReadingPositionMachine.settleWindow),
      );
      expect(
        m.dispatch(scroll(t0.add(ReadingPositionMachine.settleWindow))),
        contains(isA<ScrollSampleNow>()),
      );
    });

    test('恢复在飞 / 歌词 / 未就绪 / 控制器释放都不采', () {
      final ReadingPositionMachine restoring = opened();
      restoring.dispatch(EngineAttached(now: t0));
      expect(restoring.dispatch(scroll(t0)).single, isA<ScrollIgnored>());

      final ReadingPositionMachine m = opened();
      expect(
        m
            .dispatch(
              ScrollReported(
                now: t0,
                lyricsMode: true,
                controllerAvailable: true,
              ),
            )
            .single,
        isA<ScrollIgnored>(),
      );
      expect(
        m
            .dispatch(
              ScrollReported(
                now: t0,
                lyricsMode: false,
                controllerAvailable: false,
              ),
            )
            .single,
        isA<ScrollIgnored>(),
      );
      expect(
        ReadingPositionMachine().dispatch(scroll(t0)).single,
        isA<ScrollIgnored>(),
      );
    });

    test('在飞合并：飞完补采一次', () {
      final ReadingPositionMachine m = opened();
      expect(m.dispatch(scroll(t0)), contains(isA<ScrollSampleNow>()));
      expect(
        m.dispatch(scroll(t0.add(const Duration(milliseconds: 10)))).single,
        isA<ScrollSampleCoalesced>(),
      );
      expect(
        m.dispatch(
          ScrollSampleFinished(now: t0.add(const Duration(milliseconds: 80))),
        ),
        contains(isA<ScrollSampleNow>()),
      );
      expect(
        m.dispatch(
          ScrollSampleFinished(now: t0.add(const Duration(milliseconds: 90))),
        ),
        isEmpty,
      );
    });

    test('节流：不足 50ms 排一个尾沿（只排一次），到点补采', () {
      final ReadingPositionMachine m = opened();
      m.dispatch(scroll(t0));
      m.dispatch(ScrollSampleFinished(now: t0));
      final DateTime soon = t0.add(const Duration(milliseconds: 20));
      expect(
        m.dispatch(scroll(soon)).whereType<ScrollSampleThrottled>().single.at,
        t0.add(ReadingPositionMachine.scrollSampleThrottle),
      );
      expect(m.dispatch(scroll(soon)), isEmpty);
      expect(
        m.dispatch(
          ScrollThrottleElapsed(now: t0.add(const Duration(milliseconds: 50))),
        ),
        contains(isA<ScrollSampleNow>()),
      );
    });
  });

  group('重锚门控', () {
    test('三种重锚的真值表', () {
      final ReadingPositionMachine m = opened();
      bool may(
        ReanchorKind k, {
        bool controller = true,
        bool continuous = true,
      }) => m.state.mayReanchor(
        k,
        controllerAvailable: controller,
        continuousMode: continuous,
      );
      expect(may(ReanchorKind.uiScale), isTrue);
      expect(may(ReanchorKind.uiScale, continuous: false), isFalse);
      expect(may(ReanchorKind.restore, continuous: false), isFalse);
      expect(may(ReanchorKind.style, continuous: false), isTrue);
      expect(may(ReanchorKind.style, controller: false), isFalse);

      // 恢复在飞（内容仍可见的同章重恢复）：缩放重锚让路，恢复 / 样式重锚不看在飞。
      m.dispatch(EngineAttached(now: t0));
      expect(may(ReanchorKind.uiScale), isFalse);
      expect(may(ReanchorKind.restore), isTrue);
      expect(may(ReanchorKind.style), isTrue);

      // 内容未就绪：一律不重锚。
      final ReadingPositionMachine loading = ReadingPositionMachine();
      for (final ReanchorKind k in ReanchorKind.values) {
        expect(
          loading.state.mayReanchor(
            k,
            controllerAvailable: true,
            continuousMode: true,
          ),
          isFalse,
        );
      }
    });
  });

  group('读视图', () {
    test('committedIn：别的章退到章首', () {
      final ReadingPositionMachine m = opened(section: 3);
      expect(m.state.committedIn(3).charOffset, 1200);
      expect(m.state.committedIn(4), const ReadingAnchor.chapterStart(4));
    });

    test('flushAnchor 只在内容就绪过之后给出', () {
      final ReadingPositionMachine m = opened();
      expect(m.state.flushAnchor, m.state.committed);
    });
  });
}
