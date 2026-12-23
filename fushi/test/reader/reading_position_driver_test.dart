import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_chapter_install.dart';
import 'package:fushi/src/reader/reader_injection_batch.dart';
import 'package:fushi/src/reader/reading_position_driver.dart';
import 'package:fushi_engine/epub/reading_position_machine.dart';

import 'reading_position_test_host.dart';

/// [ReadingPositionDriver]（阅读器页面 `_dispatchPosition` 的效果执行器）与
/// [runReaderChapterInstall]（`onLoadStop` 之后的注入流水线）的行为测。页面跑的就是
/// 这两份生产代码；页面侧只剩「WebView 回调 → 调它们」与宿主转发，那一层由
/// `reading_position_single_owner_guard_test.dart` 钉。
/// 装章那一批提交的恢复链段：文档已经自带引擎脚本 / 要随批补发引擎源码。
const List<ReaderInjectionSegment> withoutEngine = <ReaderInjectionSegment>[
  ReaderInjectionSegment.bridge,
  ReaderInjectionSegment.boot,
];
const List<ReaderInjectionSegment> withEngine = <ReaderInjectionSegment>[
  ReaderInjectionSegment.bridge,
  ReaderInjectionSegment.engine,
  ReaderInjectionSegment.boot,
];

void main() {
  final DateTime t0 = DateTime.utc(2026, 12, 1, 10);

  ({ReadingPositionDriver driver, RecordingPositionHost host}) build(
    FakeAsync async,
  ) {
    final RecordingPositionHost host = RecordingPositionHost();
    final ReadingPositionDriver driver = ReadingPositionDriver(
      host,
      clock: () => t0.add(async.elapsed),
    );
    host.driver = driver;
    return (driver: driver, host: host);
  }

  DateTime now(FakeAsync async) => t0.add(async.elapsed);

  /// 开书：选起点、引擎挂上（恢复在飞）、文档装完。
  void openBook(ReadingPositionDriver driver, FakeAsync async) {
    driver.dispatch(
      const ResumePointChosen(section: 3, progress: 0.4, charOffset: 1200),
    );
    driver.dispatch(EngineAttached(now: now(async)));
    driver.dispatch(const DocumentLoadEnded());
  }

  void restoreLands(ReadingPositionDriver driver) => driver.dispatch(
    RestoreCompleted(reportedGeneration: driver.state.generation),
  );

  ViewportSampled sample(
    ReadingPositionDriver driver, {
    required double progress,
    required int charOffset,
  }) => ViewportSampled(
    token: driver.state.sampleToken,
    progress: progress,
    charOffset: charOffset,
    cueOwnsPosition: false,
  );

  group('效果执行', () {
    test('恢复开始换等待句柄，回执落定撤遮罩并交宿主收尾', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        expect(host.restoresBegan, 1);
        expect(driver.state.restoreInFlight, isTrue);

        restoreLands(driver);
        expect(host.contentReadyChanges, 1, reason: '遮罩撤下要重建');
        expect(host.succeeded.single.revealed, isTrue);
        expect(host.failed, isEmpty);

        // 旧代回执只记日志。
        driver.dispatch(const RestoreCompleted(reportedGeneration: -1));
        expect(host.staleReceipts, 1);
      });
    });

    test('看门狗按位置机的绝对截止时刻到点，抖动重导航不外推（BUG-438）', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        async.elapse(const Duration(seconds: 5));
        // 窗口内反复重导航（手柄连断引发 inset 抖动）。
        driver.dispatch(
          NavigationStarted(
            section: 3,
            target: ReaderRestoreAnchor.chapterStart,
            now: now(async),
          ),
        );
        async.elapse(const Duration(milliseconds: 2900));
        expect(host.failed, isEmpty);
        async.elapse(const Duration(milliseconds: 200));
        expect(host.failed.single.cause, RestoreAbandonCause.watchdogExpired);
        expect(host.failed.single.revealed, isTrue);
        expect(driver.state.restoreInFlight, isFalse);
        expect(driver.state.contentReady, isTrue);
      });
    });

    test('恢复落定后看门狗解除，到点什么都不做', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        restoreLands(driver);
        async.elapse(const Duration(seconds: 20));
        expect(host.failed, isEmpty);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('宿主已卸载时看门狗到点不发事件；dispose 停掉全部计时器', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        host.active = false;
        async.elapse(ReadingPositionMachine.restoreWatchdog);
        expect(host.failed, isEmpty);
        expect(driver.state.restoreInFlight, isTrue);

        host.active = true;
        driver.dispatch(
          NavigationStarted(
            section: 4,
            target: ReaderRestoreAnchor.chapterStart,
            now: now(async),
          ),
        );
        driver.dispose();
        expect(async.pendingTimers, isEmpty);
        async.elapse(const Duration(seconds: 20));
        expect(host.failed, isEmpty);
      });
    });

    test('落库防抖：只写最后一次，先告诉位置机再写', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        restoreLands(driver);
        driver.dispatch(sample(driver, progress: 0.5, charOffset: 1500));
        async.elapse(const Duration(milliseconds: 300));
        driver.dispatch(sample(driver, progress: 0.6, charOffset: 1800));
        async.elapse(const Duration(milliseconds: 499));
        expect(host.written, isEmpty);
        async.elapse(const Duration(milliseconds: 1));
        const ReadingAnchor last = ReadingAnchor(
          section: 3,
          progress: 0.6,
          charOffset: 1800,
        );
        expect(host.written, <ReadingAnchor>[last]);
        expect(host.lastPersistedAtWrite, <ReadingAnchor?>[last]);
        // 同一位置再采到不再写。
        driver.dispatch(sample(driver, progress: 0.6004, charOffset: 1801));
        async.elapse(const Duration(seconds: 1));
        expect(host.written, hasLength(1));
      });
    });

    test('宿主不收写入（临时浏览跳转）时不写、也不记成已落库', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        host.writable = false;
        openBook(driver, async);
        restoreLands(driver);
        driver.dispatch(sample(driver, progress: 0.5, charOffset: 1500));
        async.elapse(const Duration(seconds: 1));
        driver.flush();
        async.flushMicrotasks();
        expect(host.written, isEmpty);
        expect(driver.state.lastPersisted, isNull);
      });
    });

    test('flush 丢掉防抖、直接写可信位置；从没就绪过的书不写', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        driver.flush();
        async.flushMicrotasks();
        expect(host.written, isEmpty, reason: '书根本没打开成，不把开书起点落库');

        restoreLands(driver);
        driver.dispatch(sample(driver, progress: 0.7, charOffset: 2100));
        driver.flush();
        async.flushMicrotasks();
        expect(host.written, const <ReadingAnchor>[
          ReadingAnchor(section: 3, progress: 0.7, charOffset: 2100),
        ]);
        async.elapse(const Duration(seconds: 1));
        expect(host.written, hasLength(1), reason: '防抖已被 flush 取消');

        // 销毁之后退出汇合点仍能 flush。
        driver.dispatch(sample(driver, progress: 0.8, charOffset: 2400));
        driver.dispose();
        driver.flush();
        async.flushMicrotasks();
        expect(host.written.last.progress, 0.8);
      });
    });

    test('滚动采样：在飞合并、50ms 节流尾沿叫醒宿主后再采', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        restoreLands(driver);
        ScrollReported scroll() => ScrollReported(
          now: now(async),
          lyricsMode: false,
          controllerAvailable: true,
        );
        driver.dispatch(scroll());
        expect(host.viewportSamples, 1);
        driver.dispatch(ScrollSampleFinished(now: now(async)));
        async.elapse(const Duration(milliseconds: 10));
        driver.dispatch(scroll());
        expect(host.viewportSamples, 1, reason: '节流窗内只排尾沿');
        async.elapse(const Duration(milliseconds: 40));
        expect(host.throttleWakeups, 1);
        expect(host.viewportSamples, 2, reason: '尾沿到点补采，停住后的位置一定被采到');
      });
    });

    test('settle 窗内的滚动回传交宿主窗关后补采', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        restoreLands(driver);
        driver.dispatch(ProgrammaticScrollIssued(now: now(async)));
        driver.dispatch(
          ScrollReported(
            now: now(async),
            lyricsMode: false,
            controllerAvailable: true,
          ),
        );
        expect(host.settleDeferrals, 1);
        expect(host.viewportSamples, 0);
      });
    });
  });

  group('章节装载流水线（_onChapterLoadComplete）', () {
    Future<void> install(
      ReadingPositionDriver driver, {
      required int generation,
      Future<ReaderEngineInstallOutcome> Function()? engine,
      List<ReaderChapterSideStep> steps = const <ReaderChapterSideStep>[],
      bool Function()? isCurrent,
      List<String>? logged,
      Future<void> Function()? reveal,
    }) => runReaderChapterInstall(
      position: driver,
      generation: generation,
      isCurrent: isCurrent ?? () => driver.state.generation == generation,
      installEngine: engine ?? () async => ReaderEngineInstallOutcome.installed,
      revealDocument: reveal ?? () async {},
      sideSteps: steps,
      logFailure: (String step, Object e, StackTrace s) => logged?.add(step),
    );

    test('引擎没装上就揭开文档遮罩：抛错、失败都揭，看门狗已先收尾也揭；顶掉的旧代不揭', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        final int generation = driver.state.generation;
        int revealed = 0;
        final List<String> logged = <String>[];
        void run(
          Future<ReaderEngineInstallOutcome> Function() engine, {
          bool current = true,
          Future<void> Function()? reveal,
        }) {
          install(
            driver,
            generation: generation,
            engine: engine,
            isCurrent: () => current,
            logged: logged,
            reveal: reveal ?? () async => revealed++,
          );
          async.flushMicrotasks();
        }

        run(() async => ReaderEngineInstallOutcome.installed);
        run(() async => ReaderEngineInstallOutcome.superseded);
        run(() async => ReaderEngineInstallOutcome.failed, current: false);
        expect(revealed, 0);
        // 上一步已按失败收尾，位置机不在恢复态了：之后的失败不再有 RestoreFailed，遮罩照揭。
        expect(driver.state.restoreInFlight, isFalse);
        final int failures = host.failed.length;
        run(() async => ReaderEngineInstallOutcome.failed);
        expect(revealed, 1);
        run(() async => throw Exception('evaluateJavascript failed'));
        expect(revealed, 2);
        expect(host.failed, hasLength(failures));
        expect(logged, <String>['installEngine']);
        run(
          () async => ReaderEngineInstallOutcome.failed,
          reveal: () async => throw Exception('channel gone'),
        );
        expect(logged, <String>['installEngine', 'revealDocument']);
      });
    });

    test('引擎装好后旁路注入抛错：只记日志，恢复仍在飞，随后的回执照常落定', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        final List<String> ran = <String>[];
        final List<String> logged = <String>[];
        install(
          driver,
          generation: driver.state.generation,
          logged: logged,
          steps: <ReaderChapterSideStep>[
            ReaderChapterSideStep('caretReanchor', () => ran.add('caret')),
            ReaderChapterSideStep('highlights', () async {
              ran.add('highlights');
              throw Exception('HighlightBridge.inject failed');
            }),
            ReaderChapterSideStep('prefetch', () => ran.add('prefetch')),
          ],
        );
        async.flushMicrotasks();
        expect(logged, <String>['highlights']);
        expect(ran, <String>[
          'caret',
          'highlights',
          'prefetch',
        ], reason: '一步失败不拦后面');
        expect(host.failed, isEmpty, reason: '旁路注入不在恢复链上');
        expect(driver.state.restoreInFlight, isTrue);
        expect(driver.state.contentReady, isFalse, reason: 'JS 还在滚向锚点，遮罩不撤');
        // 恢复在飞期间的视口样本不可信、不落库。
        driver.dispatch(sample(driver, progress: 0.0, charOffset: 0));
        async.elapse(const Duration(seconds: 1));
        expect(host.written, isEmpty);

        restoreLands(driver);
        expect(host.succeeded.single.revealed, isTrue);
        expect(driver.state.committed!.charOffset, 1200);
      });
    });

    test('引擎注入抛错：这一代立刻按 engineInstallFailed 收尾，旁路不再跑', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        bool sideRan = false;
        final List<String> logged = <String>[];
        install(
          driver,
          generation: driver.state.generation,
          logged: logged,
          engine: () async => throw Exception('evaluateJavascript failed'),
          steps: <ReaderChapterSideStep>[
            ReaderChapterSideStep('highlights', () => sideRan = true),
          ],
        );
        async.flushMicrotasks();
        expect(logged, <String>['installEngine']);
        expect(
          host.failed.single.cause,
          RestoreAbandonCause.engineInstallFailed,
        );
        expect(host.failed.single.revealed, isTrue);
        expect(sideRan, isFalse);
        expect(driver.state.restoreInFlight, isFalse);
      });
    });

    test('整批注入里恢复链的段（发送口 / 引擎 / boot）报失败：按 engineInstallFailed 收尾', () {
      for (final ReaderInjectionSegment segment in <ReaderInjectionSegment>[
        ReaderInjectionSegment.bridge,
        ReaderInjectionSegment.engine,
        ReaderInjectionSegment.boot,
      ]) {
        fakeAsync((FakeAsync async) {
          final (:driver, :host) = build(async);
          openBook(driver, async);
          bool sideRan = false;
          final Map<String, bool> table = <String, bool>{
            for (final ReaderInjectionSegment s
                in ReaderInjectionSegment.values)
              s.wireName: s != segment,
          };
          install(
            driver,
            generation: driver.state.generation,
            engine: () async => readerEngineInstallOutcomeOf(
              ReaderInjectionResult.parse(table),
              submitted: ReaderInjectionSegment.values,
            ),
            steps: <ReaderChapterSideStep>[
              ReaderChapterSideStep('prefetch', () => sideRan = true),
            ],
          );
          async.flushMicrotasks();
          expect(
            host.failed.single.cause,
            RestoreAbandonCause.engineInstallFailed,
            reason: '${segment.wireName} 不在 = 回执不会来',
          );
          expect(sideRan, isFalse);
          expect(driver.state.restoreInFlight, isFalse);
        });
      }
    });

    test('整批注入里只有旁路段报失败：不归恢复失败，恢复仍在飞', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        final List<String> ran = <String>[];
        install(
          driver,
          generation: driver.state.generation,
          engine: () async => readerEngineInstallOutcomeOf(
            ReaderInjectionResult.parse(
              '{"bridge":true,"engine":true,"boot":true,'
              '"caretReanchor":false,"audiobookBridge":false,'
              '"highlightBridge":false,"chapterHighlights":false}',
            ),
            submitted: ReaderInjectionSegment.values,
          ),
          steps: <ReaderChapterSideStep>[
            ReaderChapterSideStep('prefetch', () => ran.add('prefetch')),
          ],
        );
        async.flushMicrotasks();
        expect(host.failed, isEmpty);
        expect(ran, <String>['prefetch']);
        expect(driver.state.restoreInFlight, isTrue);
      });
    });

    test('成败表读不出来 / 恢复链段缺席：整批没执行 = 引擎没装上', () {
      // 段只隔离运行时异常：任一段（含旁路段）语法错误时整份脚本不执行，
      // evaluateJavascript 返回 null 而不抛。
      expect(
        readerEngineInstallOutcomeOf(
          ReaderInjectionResult.parse(null),
          submitted: withoutEngine,
        ),
        ReaderEngineInstallOutcome.failed,
      );
      expect(
        readerEngineInstallOutcomeOf(
          ReaderInjectionResult.parse('not json'),
          submitted: withoutEngine,
        ),
        ReaderEngineInstallOutcome.failed,
      );
      expect(
        readerEngineInstallOutcomeOf(
          ReaderInjectionResult.parse('{"bridge":true,"engine":true}'),
          submitted: withEngine,
        ),
        ReaderEngineInstallOutcome.failed,
      );
      expect(
        readerEngineInstallOutcomeOf(
          ReaderInjectionResult.parse(
            '{"bridge":true,"engine":true,"boot":true}',
          ),
          submitted: withEngine,
        ),
        ReaderEngineInstallOutcome.installed,
      );
      // 文档自己经 <script src> 装了引擎：这一批没有引擎段，发送口 + boot 成功就是装上；
      // 提交了引擎段却没成功，仍是没装上。
      final ReaderInjectionResult bridgeAndBoot = ReaderInjectionResult.parse(
        '{"bridge":true,"boot":true}',
      );
      expect(
        readerEngineInstallOutcomeOf(bridgeAndBoot, submitted: withoutEngine),
        ReaderEngineInstallOutcome.installed,
      );
      expect(
        readerEngineInstallOutcomeOf(bridgeAndBoot, submitted: withEngine),
        ReaderEngineInstallOutcome.failed,
      );
    });

    test('整批没执行（evaluate 返回 null）：立刻按引擎没装上收尾，不等看门狗', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        bool sideRan = false;
        install(
          driver,
          generation: driver.state.generation,
          engine: () async => readerEngineInstallOutcomeOf(
            ReaderInjectionResult.parse(null),
            submitted: withoutEngine,
          ),
          steps: <ReaderChapterSideStep>[
            ReaderChapterSideStep('prefetch', () => sideRan = true),
          ],
        );
        async.flushMicrotasks();
        expect(
          host.failed.single.cause,
          RestoreAbandonCause.engineInstallFailed,
        );
        expect(sideRan, isFalse);
        expect(driver.state.restoreInFlight, isFalse);
      });
    });

    test('旧一代的引擎注入失败不中止新导航', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        final int stale = driver.state.generation;
        driver.dispatch(
          NavigationStarted(
            section: 5,
            target: ReaderRestoreAnchor.chapterStart,
            now: now(async),
          ),
        );
        install(
          driver,
          generation: stale,
          engine: () async => throw Exception('old document'),
        );
        async.flushMicrotasks();
        expect(host.failed, isEmpty);
        expect(host.staleReceipts, 1);
        expect(driver.state.restoreInFlight, isTrue);
        expect(driver.state.section, 5);
      });
    });

    test('宿主已卸载时引擎注入失败不发事件', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        host.active = false;
        install(
          driver,
          generation: driver.state.generation,
          engine: () async => throw Exception('torn down'),
        );
        async.flushMicrotasks();
        expect(host.failed, isEmpty);
      });
    });

    test('引擎没装（装之前被顶掉）或中途不再是当前代：后面的步骤不跑', () {
      fakeAsync((FakeAsync async) {
        final (:driver, :host) = build(async);
        openBook(driver, async);
        final List<String> ran = <String>[];
        install(
          driver,
          generation: driver.state.generation,
          engine: () async => ReaderEngineInstallOutcome.superseded,
          steps: <ReaderChapterSideStep>[
            ReaderChapterSideStep('caretReanchor', () => ran.add('caret')),
          ],
        );
        async.flushMicrotasks();
        expect(ran, isEmpty);

        bool current = true;
        install(
          driver,
          generation: driver.state.generation,
          isCurrent: () => current,
          steps: <ReaderChapterSideStep>[
            ReaderChapterSideStep('caretReanchor', () {
              ran.add('caret');
              current = false;
            }),
            ReaderChapterSideStep('highlights', () => ran.add('highlights')),
          ],
        );
        async.flushMicrotasks();
        expect(ran, <String>['caret']);
        expect(host.failed, isEmpty);
      });
    });
  });
}
