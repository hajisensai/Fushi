import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// 阅读位置只有一个所有者：`ReadingPositionMachine`（fushi_engine
/// `lib/epub/reading_position_machine.dart`）。
///
/// 以前位置散在页面的十几个可写字段里（开书起点、恢复锚、实时进度、上次落库值、
/// 导航代际、恢复在飞旗、内容就绪旗、settle 时间戳、滚动采样在飞 / 节流……），由
/// 恢复、导航、重锚、跟读、滚动、退出 flush 各自去写，漏一处就是一类 bug（恢复锚
/// 停在章首被重建写回、旧代回执清掉新代的恢复旗、某条重锚漏开 settle 窗……）。
///
/// 现在页面只持有一个位置驱动器（`ReadingPositionDriver`，位置机的效果执行器），位置
/// 相关的状态只有只读视图；任何改变位置、恢复态、内容就绪的动作都是经
/// `_dispatchPosition` 发事件，效果里要页面做的事经 `_ReaderPositionHost` 转回来。
///
/// 按解析出的元素能判的不变式在 analyzer 规则 `fushi_reader_position_single_writer`
/// （`packages/fushi_lints`）：`reader_positions` 的写入 API 引用、表对象 / companion、
/// 位置所有者的新建、位置值类型的可写字段，页面层每一处都要登记在它的账本里（小说阅读器
/// 只有 `navigation.part.dart` 一处写、`reader_fushi_page.dart` 一个所有者）。本守卫钉
/// 规则按文件计数管不到的那几件：
/// 1. 旧的镜像字段 / 旁路 helper 不得回来（`int` / `double` 的镜像规则看不见）；
/// 2. 驱动器只经 `_dispatchPosition` 驱动，字段 final；
/// 3. 位置视图是只读 getter（编译器保证没有别处能写）；
/// 4. 那一处写库在 `_persistPosition` 里，`_persistPosition` 只由宿主的 `writePosition`
///    调用（驱动器保证它只在防抖到点与 flush 时、PersistIssued 之后调用，见
///    `reading_position_driver_test.dart`）；
/// 5. 宿主只转发：每个回调都落到页面上对应的那一个方法；
/// 6. `onLoadStop` 之后的注入走 `runReaderChapterInstall`，恢复失败的归因不在页面里另写。
void main() {
  final String corpus = readReaderPageSource();
  final String code = maskComments(corpus);

  test('旧的位置镜像字段与旁路 helper 不得回来', () {
    for (final String stale in <String>[
      // 开书起点 / 恢复锚 / 实时进度 / 上次落库的镜像。
      '_initialProgress',
      '_initialCharOffset',
      '_initialCharOffsetEnd',
      '_initialFragment',
      '_lastProgressSection',
      '_lastProgressValue',
      '_lastProgressCharOffset',
      '_lastSavedSection',
      '_lastSavedProgress',
      // 恢复态 / 代际 / 就绪的可写旗。
      '_isNavigatingToChapter',
      '_restoreExpectedGeneration',
      '_contentReadyTimer',
      '_contentReadyDeadline',
      // settle 窗与滚动采样的散落状态。
      '_reanchorClearedAt',
      '_scrollProgressInFlight',
      '_scrollProgressPending',
      '_scrollProgressThrottleTimer',
      '_lastScrollProgressAt',
      // 位置机效果的计时器（都在驱动器里）。
      '_saveDebounce',
      '_restoreWatchdogTimer',
      '_scrollSampleThrottleTimer',
      '_armRestoreWatchdog',
      '_schedulePositionPersist',
      // 旁路写入 / 收尾 helper。
      '_advanceNavigationGeneration',
      '_adoptLiveProgressAsRestoreAnchor',
      '_debouncedSavePosition',
      '_startContentReadyTimeout',
      '_clearContentReadyTimeout',
      '_abortStalledRestore',
      '_failNavigation',
      '_refreshProgressFromScroll',
      // 搬进位置机的判据函数。
      'readerScrollProgressRefreshAllowed',
      'readerUiScaleReanchorAllowed',
      'readerRestoreReanchorAllowed',
      'readerStyleReanchorAllowed',
      'readerScrollWithinReanchorSettle',
      'kReaderReanchorSettleMs',
      'contentReadyTimeoutDeadline',
      'isCurrentReaderRestoreCompletion',
    ]) {
      expect(containsIdentifier(code, stale), isFalse, reason: stale);
    }
  });

  test('页面只有一个位置驱动器，只经 _dispatchPosition 驱动', () {
    expect(
      compactCode(code),
      contains(
        compactCode(
          'late final ReadingPositionDriver _position = ReadingPositionDriver( '
          '_ReaderPositionHost(this), );',
        ),
      ),
      reason: '驱动器字段 final：不得整台换掉绕开状态转移',
    );
    expect(
      '_position.dispatch('.allMatches(code),
      hasLength(1),
      reason: '只有 _dispatchPosition 能发事件',
    );
    expect(
      compactCode(code),
      contains(
        compactCode(
          'List<ReadingPositionEffect> _dispatchPosition(ReadingPositionEvent '
          'event) => _position.dispatch(event);',
        ),
      ),
    );
    expect(
      'RestoreAbandonCause.engineInstallFailed'.allMatches(code),
      isEmpty,
      reason: '引擎注入失败的归因只在 runReaderChapterInstall 里',
    );
  });

  test('onLoadStop 之后的注入走 runReaderChapterInstall，页面不自己兜恢复失败', () {
    final String install = methodBody(
      code,
      'Future<void> _onChapterLoadComplete(InAppWebViewController controller)',
    );
    expect(containsIdentifierCall(install, 'runReaderChapterInstall'), isTrue);
    expect(
      RegExp(r'\bcatch\b').hasMatch(install),
      isFalse,
      reason: '失败归因在流水线里：引擎没装上才算恢复失败，旁路注入只记日志',
    );
    expect(RegExp(r'\bRestoreAbandoned\(').hasMatch(install), isFalse);
    expect(
      compactCode(install),
      contains(
        compactCode(
          'return readerEngineInstallOutcomeOf(injected, '
          'submitted: segments.keys); }, '
          'sideSteps: <ReaderChapterSideStep>[',
        ),
      ),
      reason:
          '整批注入（setup 脚本）是 installEngine 的最后一步，恢复链成败由成败表交给'
          '流水线归因；之后的都是旁路',
    );
    expect(
      compactCode(install),
      contains(
        compactCode(
          'final ReaderInjectionResult injected = ReaderInjectionResult.parse( '
          'await controller.evaluateJavascript(source: setupScript), );',
        ),
      ),
      reason: '装章只有这一次 evaluate，成败表即归因依据',
    );
  });

  test('宿主只转发：每个回调落到页面上对应的那一个方法', () {
    final String host = compactCode(
      code.substring(
        code.indexOf(
          'final class _ReaderPositionHost implements ReadingPositionHost',
        ),
      ),
    );
    for (final String line in <String>[
      'bool get positionHostActive => _page.mounted;',
      'void onContentReadyChanged() => _page._rebuild(() {});',
      'void onRestoreBegan() => _page._onRestoreBegan();',
      'void onRestoreSucceeded(RestoreSucceeded success) => '
          '_page._onRestoreSucceeded(success);',
      'void onRestoreFailed(RestoreFailed failure) => '
          '_page._onRestoreFailed(failure);',
      'void onSampleDeferredPastSettle() => '
          '_page._scheduleReanchorSettleProgressRefresh();',
      'void onScrollThrottleElapsed() => _page._studyClock.touch();',
      'void sampleViewportNow() => _page._runScrollSample();',
      'bool get acceptsPositionWrites => _page._acceptsPositionWrites;',
      'Future<void> writePosition(ReadingAnchor anchor) => '
          '_page._persistPosition(anchor);',
    ]) {
      expect(host, contains(compactCode(line)), reason: line);
    }
  });

  test('位置视图是位置机状态的只读 getter', () {
    for (final String view in <String>[
      'int get _currentChapter => _position.state.section;',
      'int get _navigateGeneration => _position.state.generation;',
      'bool get _restoreInFlight => _position.state.restoreInFlight;',
      'bool get _readerContentReady => _position.state.contentReady;',
      'bool get _hasEverLoaded => _position.state.everReady;',
    ]) {
      expect(containsCodeLine(code, view), isTrue, reason: view);
    }
    for (final String name in <String>[
      '_currentChapter',
      '_navigateGeneration',
      '_restoreInFlight',
      '_readerContentReady',
      '_hasEverLoaded',
    ]) {
      expect(
        RegExp(
          '${RegExp.escape(name)}\\s*(\\+\\+|--|[-+*/]?=(?![=>]))',
        ).hasMatch(code),
        isFalse,
        reason: '$name 不得被赋值',
      );
      expect(
        RegExp('(\\+\\+|--)${RegExp.escape(name)}').hasMatch(code),
        isFalse,
        reason: '$name 不得被自增 / 自减',
      );
    }
  });

  test('reader_positions 的那一处写在 _persistPosition，它只由宿主调用', () {
    final String persist = methodBody(
      code,
      'Future<void> _persistPosition(ReadingAnchor anchor) async',
    );
    // 写库只经进度会话（单一进度仓，BUG-5655）。
    expect(
      containsCodeLine(
        persist,
        'final ReaderProgressOutcome outcome = await session.commit(',
      ),
      isTrue,
    );
    expect(
      RegExp(r'_persistPosition\(').allMatches(code),
      hasLength(2),
      reason: '定义 + 宿主的 writePosition 一处',
    );
    expect(
      compactCode(methodBody(code, 'bool get _acceptsPositionWrites =>')),
      contains(
        compactCode('!_suppressPositionPersist && _session.uid != null;'),
      ),
      reason: 'BUG-459 临时浏览不落盘、缺 uid 不写：驱动器在发 PersistIssued 前问它',
    );
    expect(
      compactCode(code),
      contains(
        compactCode('Future<void> _flushPosition() => _position.flush();'),
      ),
    );
  });
}
